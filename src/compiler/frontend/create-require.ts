import type { Node, Program, VariableDeclaration } from 'oxc-parser'
import {
  type Edit,
  IDENT_RE,
  isCreateRequireCall,
  isNode,
  isStaticBundleableSpec,
  type ReqCandidate,
  resolveReqSpec,
  staticStr,
  tryResolveBaseArg,
  unwrap,
  usesRuntimeModuleFeatures,
  walkChildren,
} from './create-require-ast.ts'

function filterStaticCandidates(
  ast: Program,
  cands: Map<string, ReqCandidate>,
  declStmts: ReadonlySet<Node>,
): Map<string, ReqCandidate> {
  const scan = (n: Node, scopes: Set<string>[], pat: boolean): void => {
    if (declStmts.has(n)) {
      return
    }

    if (!pat && n.type === 'CallExpression' && n.callee.type === 'Identifier') {
      const calleeName = n.callee.name
      const cand = cands.get(calleeName)
      if (cand && !scopes.some((s) => s.has(calleeName))) {
        const rawSpec = !n.optional && n.arguments.length === 1 ? staticStr(n.arguments[0]) : null
        if (rawSpec !== null && isStaticBundleableSpec(rawSpec)) {
          cand.staticCalls.push(n)
          return
        }
        cand.pureStatic = false
        for (const a of n.arguments) {
          if (isNode(a)) {
            scan(a, scopes, false)
          }
        }
        return
      }
    }

    if (!pat && n.type === 'Identifier') {
      const cand = cands.get(n.name)
      if (cand && !scopes.some((s) => s.has(n.name))) {
        cand.pureStatic = false
        return
      }
    }

    walkChildren(n, scopes, pat, scan)
  }

  for (const stmt of ast.body) {
    scan(stmt, [], false)
  }

  const out = new Map<string, ReqCandidate>()

  for (const [name, cand] of cands) {
    if (cand.staticCalls.length > 0) {
      out.set(name, cand)
    }
  }

  return out
}

function tryTopReqImport(
  stmt: VariableDeclaration,
  reqVars: ReadonlyMap<string, string>,
  file: string,
): string | null {
  const lines: string[] = []

  for (const d of stmt.declarations) {
    const init = d.init ? unwrap(d.init) : null
    if (init?.type !== 'CallExpression' || init.optional || init.callee.type !== 'Identifier') {
      return null
    }
    const baseFile = reqVars.get(init.callee.name)
    if (!baseFile) {
      return null
    }
    const rawSpec = init.arguments.length === 1 ? staticStr(init.arguments[0]) : null
    if (rawSpec === null) {
      return null
    }
    const q = JSON.stringify(resolveReqSpec(rawSpec, file, baseFile))
    if (d.id.type === 'Identifier') {
      lines.push(`import ${d.id.name} from ${q};`)
    } else if (d.id.type === 'ObjectPattern') {
      const specs: string[] = []
      for (const p of d.id.properties) {
        if (p.type !== 'Property' || p.computed || p.value.type !== 'Identifier') {
          return null
        }
        const k = p.key.type === 'Identifier' ? p.key.name : staticStr(p.key)
        if (k === null) {
          return null
        }
        const exp = IDENT_RE.test(k) ? k : JSON.stringify(k)
        specs.push(exp === p.value.name ? exp : `${exp} as ${p.value.name}`)
      }
      lines.push(specs.length ? `import { ${specs.join(', ')} } from ${q};` : `import ${q};`)
    } else {
      return null
    }
  }

  return lines.length ? lines.join('\n') : null
}

function applyEdits(source: string, edits: Edit[]): string {
  const sorted = edits.map((e, i) => ({ ...e, i }))
  sorted.sort((a, b) => a.start - b.start || a.end - b.end || a.i - b.i)
  let out = ''
  let pos = 0
  for (const e of sorted) {
    if (e.start < pos) {
      continue
    }
    out += source.slice(pos, e.start) + e.text
    pos = e.end
  }
  return out + source.slice(pos)
}

function collectModuleImports(ast: Program): { crFns: Set<string>; modObjs: Set<string> } {
  const crFns = new Set<string>()
  const modObjs = new Set<string>()

  for (const stmt of ast.body) {
    if (stmt.type !== 'ImportDeclaration' || stmt.importKind === 'type') {
      continue
    }
    if (stmt.source.value !== 'node:module' && stmt.source.value !== 'module') {
      continue
    }
    for (const s of stmt.specifiers) {
      if (s.type === 'ImportSpecifier' && s.importKind === 'type') {
        continue
      }
      if (s.type === 'ImportDefaultSpecifier' || s.type === 'ImportNamespaceSpecifier') {
        modObjs.add(s.local.name)
      } else {
        const imp = s.imported.type === 'Literal' ? s.imported.value : s.imported.name
        if (imp === 'createRequire') {
          crFns.add(s.local.name)
        } else if (imp === 'Module') {
          modObjs.add(s.local.name)
        }
      }
    }
  }

  return { crFns, modObjs }
}

export function rewriteCreateRequire(file: string, source: string, ast: Program): string | null {
  const { crFns, modObjs } = collectModuleImports(ast)

  if ((!crFns.size && !modObjs.size) || usesRuntimeModuleFeatures(ast)) {
    return null
  }

  const cands = new Map<string, ReqCandidate>()
  const declStmts = new Set<Node>()

  for (const stmt of ast.body) {
    if (stmt.type !== 'VariableDeclaration' || stmt.declarations.length !== 1) {
      continue
    }
    const d = stmt.declarations[0]
    if (d.id.type !== 'Identifier' || !d.init) {
      continue
    }
    const call = isCreateRequireCall(d.init, crFns, modObjs)
    if (call?.arguments.length !== 1) {
      continue
    }
    const arg0 = call.arguments[0]
    if (arg0.type === 'SpreadElement') {
      continue
    }
    const baseFile = tryResolveBaseArg(arg0, file)
    if (!baseFile) {
      continue
    }
    cands.set(d.id.name, { baseFile, stmt, staticCalls: [], pureStatic: true })
    declStmts.add(stmt)
  }

  if (!cands.size) {
    return null
  }

  const eligible = filterStaticCandidates(ast, cands, declStmts)
  if (!eligible.size) {
    return null
  }

  const reqVars = new Map<string, string>()
  const pureReqVars = new Map<string, string>()
  const skip = new Set<Node>()
  const edits: Edit[] = []

  for (const [name, cand] of eligible) {
    reqVars.set(name, cand.baseFile)
    if (cand.pureStatic) {
      pureReqVars.set(name, cand.baseFile)
      skip.add(cand.stmt)
      edits.push({ start: cand.stmt.start, end: cand.stmt.end, text: '' })
    }
  }

  const hdr: string[] = []
  const reqMap = new Map<string, string>()
  let seq = 0
  const hoist = (spec: string) => {
    let id = reqMap.get(spec)
    if (!id) {
      id = `__jex_cr_${seq++}`
      while (source.includes(id)) {
        id = `__jex_cr_${seq++}`
      }
      reqMap.set(spec, id)
      hdr.push(`import ${id} from ${JSON.stringify(spec)};`)
    }
    return id
  }

  for (const stmt of ast.body) {
    if (skip.has(stmt) || stmt.type !== 'VariableDeclaration') {
      continue
    }
    const text = tryTopReqImport(stmt, pureReqVars, file)
    if (text) {
      edits.push({ start: stmt.start, end: stmt.end, text })
      skip.add(stmt)
    }
  }

  const rewrite = (n: Node, scopes: Set<string>[], pat: boolean): void => {
    if (skip.has(n)) {
      return
    }
    if (!pat && n.type === 'CallExpression' && !n.optional && n.callee.type === 'Identifier') {
      const name = n.callee.name
      if (reqVars.has(name) && !scopes.some((s) => s.has(name))) {
        const rawSpec = n.arguments.length === 1 ? staticStr(n.arguments[0]) : null
        if (rawSpec !== null && isStaticBundleableSpec(rawSpec)) {
          const resolved = resolveReqSpec(rawSpec, file, reqVars.get(name) as string)
          edits.push({ start: n.start, end: n.end, text: hoist(resolved) })
          return
        }
      }
    }
    walkChildren(n, scopes, pat, rewrite)
  }

  for (const stmt of ast.body) {
    rewrite(stmt, [], false)
  }

  if (hdr.length) {
    let pos = ast.hashbang?.end ?? 0
    if (pos && source[pos] === '\r') {
      pos++
    }
    if (pos && source[pos] === '\n') {
      pos++
    }
    edits.push({ start: pos, end: pos, text: `${hdr.join('\n')}\n` })
  }

  return applyEdits(source, edits)
}
