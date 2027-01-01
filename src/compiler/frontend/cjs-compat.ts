import { readFileSync } from 'node:fs'
import { dirname, extname, resolve, sep } from 'node:path'
import type { Expression, Node, Program, VariableDeclaration } from 'oxc-parser'
import { hoistTopArrowFunctions } from './cjs-arrow-hoist.ts'
import { analyzeCjsExports, type CjsExportAnalysis } from './cjs-devirt.ts'
import {
  applyEdits,
  canBind,
  collectDecls,
  collectMutatedTopVars,
  collectObjKeys,
  type Edit,
  expProp,
  IDENT_RE,
  isModExp,
  isObj,
  isReqCall,
  isShadowed,
  keyLit,
  litStr,
  propKey,
  reqSpec,
  reqSpecOrFail,
  unwrap,
  walk,
} from './cjs-helpers.ts'
import { findUpwardFile } from './compat-config.ts'

export { detectCommonJs } from './cjs-helpers.ts'

export {
  type CompatConfig,
  type CompatOverrideMap,
  type CompatOverrideRule,
  type CompatResolution,
  loadCompatOverrides,
  resolveCompatOverride,
  resolveCompatRule,
  satisfiesVersionRange,
} from './compat-config.ts'

export type PackageType = 'module' | 'commonjs'
export type CjsTransformResult = { code: string; hasNamedExports: string[] }

type TxCtx = ReturnType<typeof makeCtx>

export const findNearestPackageJson = (startDir: string) => findUpwardFile(startDir, 'package.json')

export const isExplicitCjsExt = (filePath: string) => /\.(?:cjs|cts)$/i.test(filePath)

export function readNearestPackageType(filePath: string): PackageType | null {
  const pkgPath = findNearestPackageJson(dirname(resolve(filePath)))
  if (!pkgPath) {
    return null
  }
  try {
    const p: unknown = JSON.parse(readFileSync(pkgPath, 'utf8'))
    if (isObj(p) && (p.type === 'module' || p.type === 'commonjs')) {
      return p.type
    }
  } catch {
    /* ignore */
  }
  return null
}

export function readPackageType(filePath: string): PackageType {
  if (/\.(?:mjs|mts)$/i.test(filePath)) {
    return 'module'
  }
  if (isExplicitCjsExt(filePath)) {
    return 'commonjs'
  }
  const nearest = readNearestPackageType(filePath)
  if (nearest) {
    return nearest
  }
  const inNm = resolve(filePath).split(sep).includes('node_modules')
  return extname(filePath).toLowerCase() === '.js' && inNm ? 'commonjs' : 'module'
}

function tryReqImport(stmt: VariableDeclaration, st: TxCtx, mutated: Set<string>): string | null {
  const lines: string[] = []

  for (const d of stmt.declarations) {
    const init = d.init ? unwrap(d.init) : null
    if (init?.type !== 'CallExpression' || !isReqCall(init)) {
      return null
    }
    const q = JSON.stringify(reqSpecOrFail(init, st.file, st.source))
    if (d.id.type === 'Identifier') {
      if (mutated.has(d.id.name)) {
        return null
      }
      lines.push(`import ${d.id.name} from ${q};`)
    } else if (d.id.type === 'ObjectPattern') {
      const specs: string[] = []
      for (const p of d.id.properties) {
        if (p.type !== 'Property' || p.computed || p.value.type !== 'Identifier') {
          return null
        }
        if (mutated.has(p.value.name)) {
          return null
        }
        const k = propKey(p.key, false)
        if (k === null) {
          return null
        }
        const exp = keyLit(k)
        specs.push(exp === p.value.name ? exp : `${exp} as ${p.value.name}`)
      }
      lines.push(specs.length ? `import { ${specs.join(', ')} } from ${q};` : `import ${q};`)
    } else {
      return null
    }
  }

  return lines.length ? lines.join('\n') : null
}

function makeCtx(
  file: string,
  source: string,
  ast: Program,
  canResolve?: (spec: string) => boolean,
) {
  const topNames = new Set<string>()
  collectDecls(ast.body, topNames)
  const topObjs = new Map<string, Expression>()

  for (const s of ast.body) {
    if (s.type === 'VariableDeclaration') {
      for (const d of s.declarations) {
        if (d.id.type === 'Identifier' && d.init && unwrap(d.init).type === 'ObjectExpression') {
          topObjs.set(d.id.name, unwrap(d.init))
        }
      }
    }
  }

  const used = new Set(topNames)
  const hdr: string[] = []
  const reqMap = new Map<string, string>()
  let seq = 0
  const fresh = (base: string) => {
    let name = base
    while (used.has(name) || source.includes(name)) {
      name = `${base}_${seq++}`
    }
    used.add(name)
    return name
  }
  const hoistReq = (spec: string) => {
    let id = reqMap.get(spec)
    if (!id) {
      id = fresh('__jex_req')
      reqMap.set(spec, id)
      hdr.push(`import ${id} from ${JSON.stringify(spec)};`)
    }
    return id
  }

  return {
    file,
    source,
    topNames,
    topObjs,
    canResolve,
    hdr,
    hoistReq,
    fresh,
    skip: new Set<Node>(),
    edits: [] as Edit[],
    post: [] as string[],
  }
}

function classifyTop(ast: Program, st: TxCtx) {
  const modExps: { stmt: Node; rhs: Expression }[] = []
  const propExps: { stmt: Node; prop: string; rhs: Expression }[] = []
  const noReq = !st.topNames.has('require')
  const mutated = collectMutatedTopVars(ast)

  for (const stmt of ast.body) {
    if (stmt.type === 'VariableDeclaration' && noReq) {
      const text = tryReqImport(stmt, st, mutated)
      if (text) {
        st.edits.push({ start: stmt.start, end: stmt.end, text })
        st.skip.add(stmt)
      }
      continue
    }
    if (stmt.type !== 'ExpressionStatement') {
      continue
    }
    const e = unwrap(stmt.expression)
    if (noReq && e.type === 'CallExpression' && isReqCall(e)) {
      const q = JSON.stringify(reqSpecOrFail(e, st.file, st.source))
      st.edits.push({ start: stmt.start, end: stmt.end, text: `import ${q};` })
      st.skip.add(stmt)
    } else if (e.type === 'AssignmentExpression' && e.operator === '=') {
      const isMod = !st.topNames.has('module') && isModExp(e.left)
      const hit = isMod ? null : expProp(e.left)
      if (isMod) {
        modExps.push({ stmt, rhs: e.right })
        st.skip.add(e.left)
      } else if (hit && !st.topNames.has(hit.base)) {
        propExps.push({ stmt, prop: hit.prop, rhs: e.right })
        st.skip.add(e.left)
      }
    }
  }

  return { modExps, propExps }
}

function emitReexport(obj: string, key: string, st: TxCtx): string {
  const acc = IDENT_RE.test(key) ? `${obj}.${key}` : `${obj}[${JSON.stringify(key)}]`
  if (canBind(key, st.topNames)) {
    st.topNames.add(key)
    return `export const ${key} = ${acc};`
  }
  const tmp = st.fresh('__jex_exp')
  return `const ${tmp} = ${acc};\nexport { ${tmp} as ${keyLit(key)} };`
}

function emitStaticOrReexport(
  obj: string,
  key: string,
  st: TxCtx,
  analysis: CjsExportAnalysis,
): string {
  const se = analysis.safe ? analysis.staticExports.get(key) : undefined
  if (se) {
    const exp = keyLit(key)
    return se.localName === exp ? `export { ${exp} };` : `export { ${se.localName} as ${exp} };`
  }
  return emitReexport(obj, key, st)
}

function emitExports(
  st: TxCtx,
  { modExps, propExps }: ReturnType<typeof classifyTop>,
  body: ReturnType<typeof rewriteBody>,
  analysis: CjsExportAnalysis,
): string[] {
  const wrap = (stmt: Node, rhs: Node, a: string, b: string) =>
    st.edits.push(
      { start: stmt.start, end: rhs.start, text: a },
      { start: rhs.end, end: stmt.end, text: b },
    )

  if (!modExps.length && !propExps.length && !body.otherRefs) {
    return []
  }

  if (modExps.length === 1 && !propExps.length && !body.otherRefs) {
    const { stmt, rhs } = modExps[0]
    const u = unwrap(rhs)
    if (u.type === 'FunctionExpression' && u.id && !st.topNames.has(u.id.name)) {
      wrap(stmt, u, 'export default ', '')
      return []
    }
    const v = st.fresh('__jex_cjs_exports')
    const keys: string[] = []
    collectObjKeys(u, keys, st.topObjs)
    const tail = [`export default ${v};`, ...keys.map((k) => emitReexport(v, k, st))].join('\n')
    wrap(stmt, rhs, `const ${v} = `, `;\n${tail}`)
    return keys
  }

  const uniq = new Set(propExps.map((e) => e.prop)).size === propExps.length

  if (!modExps.length && propExps.length && !body.otherRefs && uniq) {
    const defs: string[] = []
    const named: string[] = []
    for (const { stmt, prop, rhs } of propExps) {
      const isDef = prop === 'default'
      if (!isDef) {
        named.push(prop)
      }
      const se = !isDef && analysis.safe ? analysis.staticExports.get(prop) : undefined
      if (se && unwrap(rhs).type === 'Identifier') {
        const exp = keyLit(prop)
        const decl =
          se.localName === exp ? `export { ${exp} };` : `export { ${se.localName} as ${exp} };`
        st.edits.push({ start: stmt.start, end: stmt.end, text: decl })
        defs.push(se.localName === exp ? exp : `${exp}: ${se.localName}`)
      } else if (!isDef && canBind(prop, st.topNames)) {
        st.topNames.add(prop)
        const u = unwrap(rhs)
        if (u.type === 'FunctionExpression' && u.id?.name === prop) {
          wrap(stmt, u, 'export ', '')
        } else {
          wrap(stmt, rhs, `export const ${prop} = `, ';')
        }
        defs.push(prop)
      } else {
        const tmp = st.fresh('__jex_exp')
        const exp = keyLit(prop)
        wrap(stmt, rhs, `const ${tmp} = `, isDef ? ';' : `;\nexport { ${tmp} as ${exp} };`)
        defs.push(`${exp}: ${tmp}`)
      }
    }
    const dv = st.fresh('__jex_cjs_default')
    st.post.push(`const ${dv} = { ${defs.join(', ')} };`, `export default ${dv};`)
    return named
  }

  if (!body.usedModule && !modExps.length) {
    st.hdr.push('let exports = {};')
    st.topNames.add('exports')
    st.post.push(
      'export default exports;',
      ...body.staticKeys.map((k) => emitStaticOrReexport('exports', k, st, analysis)),
    )
    return body.staticKeys
  }

  st.hdr.push('let exports = {};', 'const module = { exports };')
  st.topNames.add('exports')
  st.topNames.add('module')
  st.post.push(
    'export default module.exports;',
    ...body.staticKeys.map((k) => emitStaticOrReexport('module.exports', k, st, analysis)),
  )

  return body.staticKeys
}

function rewriteBody(ast: Program, st: TxCtx) {
  const staticKeys: string[] = []
  let otherRefs = false
  let usedModule = false
  const inNodeModules = /[\\/]node_modules[\\/]/.test(st.file)

  for (const stmt of ast.body) {
    walk(stmt, [st.topNames], (n, sc, sh, inTry, inDead) => {
      if (st.skip.has(n)) {
        return true
      }

      if (n.type === 'ThisExpression' && sc.length === 1 && !isShadowed(sc, 'exports')) {
        otherRefs = true
        st.edits.push({ start: n.start, end: n.end, text: 'exports' })
        return true
      }

      if (n.type === 'CallExpression' && isReqCall(n) && !isShadowed(sc, 'require')) {
        if (inDead) {
          st.edits.push({ start: n.start, end: n.end, text: 'undefined' })
          return true
        }
        const maybeSpec = reqSpec(n)
        if (maybeSpec === null && inNodeModules && sc.length > 1) {
          st.edits.push({
            start: n.start,
            end: n.end,
            text: '(() => { throw new Error("Dynamic require() is not supported in Jex AOT"); })()',
          })
          return true
        }
        const spec = maybeSpec ?? reqSpecOrFail(n, st.file, st.source)
        if (inTry && st.canResolve && !st.canResolve(spec)) {
          const msg = JSON.stringify(`Cannot find module '${spec}'`)
          st.edits.push({
            start: n.start,
            end: n.end,
            text: `(() => { const __e = new Error(${msg}); __e.code = "MODULE_NOT_FOUND"; throw __e; })()`,
          })
          return true
        }
        const id = st.hoistReq(spec)
        st.edits.push({ start: n.start, end: n.end, text: id })
        return true
      }

      if (n.type === 'Identifier' && !isShadowed(sc, n.name)) {
        if (n.name === 'module') {
          otherRefs = true
          usedModule = true
        } else if (n.name === 'exports') {
          otherRefs = true
        } else if (n.name === '__dirname' || n.name === '__filename') {
          const m = `import.meta.${n.name.slice(2)}`
          const t = sh ?? n
          st.edits.push({ start: t.start, end: t.end, text: sh ? `${n.name}: ${m}` : m })
        }
      } else if (
        n.type === 'CallExpression' &&
        !n.optional &&
        n.arguments.length === 3 &&
        n.callee.type === 'MemberExpression' &&
        !n.callee.optional &&
        n.callee.object.type === 'Identifier' &&
        n.callee.object.name === 'Object' &&
        propKey(n.callee.property, n.callee.computed) === 'defineProperty'
      ) {
        const [obj, keyArg] = n.arguments
        const prop = litStr(keyArg)
        const isExp =
          obj.type === 'Identifier' && obj.name === 'exports' && !isShadowed(sc, 'exports')
        const isModE = isModExp(obj) && !isShadowed(sc, 'module')
        if (isModE) {
          usedModule = true
        }
        if (
          (isExp || isModE) &&
          prop &&
          prop !== '__esModule' &&
          prop !== 'default' &&
          !staticKeys.includes(prop)
        ) {
          staticKeys.push(prop)
        }
      } else if (n.type === 'AssignmentExpression' && n.operator === '=') {
        const hit = expProp(n.left)
        if (hit && !isShadowed(sc, hit.base)) {
          if (hit.base === 'module') {
            usedModule = true
          }
          if (hit.prop !== 'default' && !staticKeys.includes(hit.prop)) {
            staticKeys.push(hit.prop)
          }
        } else if (isModExp(n.left) && !isShadowed(sc, 'module')) {
          usedModule = true
          let rhs = unwrap(n.right)
          while (rhs.type === 'AssignmentExpression' && rhs.operator === '=') {
            rhs = unwrap(rhs.right)
          }
          collectObjKeys(
            rhs,
            staticKeys,
            rhs.type === 'Identifier' && isShadowed(sc.slice(1), rhs.name) ? undefined : st.topObjs,
          )
        }
      }

      return false
    })
  }

  return { otherRefs, usedModule, staticKeys }
}

export function transformCommonJs(
  file: string,
  source: string,
  ast: Program,
  canResolve?: (spec: string) => boolean,
): CjsTransformResult {
  const st = makeCtx(file, source, ast, canResolve)
  const top = classifyTop(ast, st)
  const analysis = analyzeCjsExports(ast, st.topNames)
  const body = rewriteBody(ast, st)
  hoistTopArrowFunctions(ast, source, st.edits, st.skip)
  const hasNamedExports = emitExports(st, top, body, analysis)
  let pos = ast.hashbang?.end ?? 0

  if (pos && source[pos] === '\r') {
    pos++
  }

  if (pos && source[pos] === '\n') {
    pos++
  }

  const all: Edit[] = []
  const add = (at: number, ls: string[], nl: boolean) => {
    if (ls.length) {
      all.push({ start: at, end: at, text: `${nl ? '\n' : ''}${ls.join('\n')}\n` })
    }
  }
  add(pos, st.hdr, pos > 0 && source[pos - 1] !== '\n')
  all.push(...st.edits)
  add(source.length, st.post, source.length > 0 && !source.endsWith('\n'))

  return { code: applyEdits(source, all), hasNamedExports }
}
