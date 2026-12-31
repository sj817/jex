import {
  type ArrowFunctionExpression,
  type CallExpression,
  type Expression,
  type Node,
  type Function as OxcFunction,
  type Program,
  visitorKeys,
} from 'oxc-parser'
import {
  collectMutatedTopVars,
  expProp,
  isModExp,
  isNode,
  isShadowed,
  litStr,
  propKey,
  scopeOf,
  unwrap,
  walk,
} from './cjs-helpers.ts'
import type { Binding, Exports, ModuleRecord } from './modules.ts'

export type CjsStaticExportKind = 'fn' | 'class' | 'value'

export type CjsStaticExport = {
  prop: string
  localName: string
  kind: CjsStaticExportKind
  noFreeThis: boolean
}

export type CjsExportAnalysis = { safe: boolean; staticExports: Map<string, CjsStaticExport> }

export function isVoidZero(expr: Expression): boolean {
  const u = unwrap(expr)
  return u.type === 'UnaryExpression' && u.operator === 'void'
}

export function isEsModuleDefineProperty(n: CallExpression): boolean {
  if (n.optional || n.arguments.length !== 3) {
    return false
  }
  const c = n.callee
  if (
    c.type !== 'MemberExpression' ||
    c.optional ||
    c.object.type !== 'Identifier' ||
    c.object.name !== 'Object' ||
    propKey(c.property, c.computed) !== 'defineProperty'
  ) {
    return false
  }
  const [obj, keyArg, desc] = n.arguments
  return (
    obj.type === 'Identifier' &&
    obj.name === 'exports' &&
    litStr(keyArg) === '__esModule' &&
    desc.type === 'ObjectExpression'
  )
}

export function hasFreeThis(fn: OxcFunction | ArrowFunctionExpression): boolean {
  if (!fn.body) {
    return false
  }
  const isArrow = fn.type === 'ArrowFunctionExpression'
  let found = false

  const visit = (n: Node, allowThis: boolean): void => {
    if (found) {
      return
    }
    if (n.type.startsWith('TS')) {
      return
    }
    if (n.type === 'ThisExpression' || (n.type === 'Super' && !allowThis)) {
      if (!allowThis) {
        found = true
      }
      return
    }
    const nextAllow = n.type === 'ArrowFunctionExpression' ? allowThis : true
    if (
      n.type === 'FunctionDeclaration' ||
      n.type === 'FunctionExpression' ||
      n.type === 'ArrowFunctionExpression'
    ) {
      if (n.body) {
        visit(n.body, nextAllow)
      }
      return
    }
    const rec = n as unknown as Record<string, unknown>
    for (const k of visitorKeys[n.type] ?? []) {
      const c = rec[k]
      for (const x of Array.isArray(c) ? c : [c]) {
        if (isNode(x)) {
          visit(x, allowThis)
        }
      }
    }
  }

  visit(fn.body, !isArrow)
  return found
}

function collectTopBindings(
  ast: Program,
  mutated: Set<string>,
): Map<string, { kind: CjsStaticExportKind; noFreeThis: boolean }> {
  const bindings = new Map<string, { kind: CjsStaticExportKind; noFreeThis: boolean }>()

  for (const stmt of ast.body) {
    if (stmt.type === 'FunctionDeclaration' && stmt.id && !mutated.has(stmt.id.name)) {
      bindings.set(stmt.id.name, { kind: 'fn', noFreeThis: !hasFreeThis(stmt) })
    } else if (stmt.type === 'ClassDeclaration' && stmt.id && !mutated.has(stmt.id.name)) {
      bindings.set(stmt.id.name, { kind: 'class', noFreeThis: false })
    } else if (stmt.type === 'VariableDeclaration') {
      for (const d of stmt.declarations) {
        if (d.id.type !== 'Identifier' || mutated.has(d.id.name)) {
          continue
        }
        const init = d.init ? unwrap(d.init) : null
        if (!init) {
          continue
        }
        if (init.type === 'FunctionExpression' || init.type === 'ArrowFunctionExpression') {
          bindings.set(d.id.name, { kind: 'fn', noFreeThis: !hasFreeThis(init) })
        } else if (init.type === 'ClassExpression') {
          bindings.set(d.id.name, { kind: 'class', noFreeThis: false })
        } else if (stmt.kind === 'const' || stmt.kind === 'var') {
          bindings.set(d.id.name, { kind: 'value', noFreeThis: false })
        }
      }
    }
  }

  return bindings
}

function isPureStaticObjectLiteral(expr: Expression): boolean {
  const u = unwrap(expr)
  if (u.type !== 'ObjectExpression') {
    return false
  }
  for (const p of u.properties) {
    if (p.type !== 'Property' || p.computed || p.kind !== 'init' || p.value.type !== 'Identifier') {
      return false
    }
  }
  return true
}

function unwrapChainAssign(expr: Expression): { targets: string[]; leaf: Expression } {
  const targets: string[] = []
  let cur: Expression = unwrap(expr)

  while (cur.type === 'AssignmentExpression' && cur.operator === '=') {
    const hit = expProp(cur.left)
    if (!hit) {
      break
    }
    targets.push(hit.prop)
    cur = unwrap(cur.right)
  }

  return { targets, leaf: cur }
}

export function analyzeCjsExports(ast: Program, topNames: ReadonlySet<string>): CjsExportAnalysis {
  const staticExports = new Map<string, CjsStaticExport>()
  const assignCounts = new Map<string, number>()
  const candidates = new Map<string, string>()
  let safe = true
  let modExportCount = 0
  const mutated = collectMutatedTopVars(ast)
  const topBindings = collectTopBindings(ast, mutated)

  const checkUnsafe = (stmt: Node, isTop: boolean) => {
    walk(stmt, [new Set(topNames)], (n, sc) => {
      if (!safe) {
        return true
      }
      if (n.type === 'WithStatement') {
        safe = false
        return true
      }
      if (
        n.type === 'CallExpression' &&
        n.callee.type === 'Identifier' &&
        n.callee.name === 'eval' &&
        !isShadowed(sc, 'eval')
      ) {
        safe = false
        return true
      }
      if (n.type === 'CallExpression' && isEsModuleDefineProperty(n)) {
        return true
      }
      if (
        n.type === 'CallExpression' &&
        n.arguments.some(
          (a) =>
            a.type === 'Identifier' &&
            (a.name === 'exports' || a.name === 'module') &&
            !isShadowed(sc, a.name),
        )
      ) {
        safe = false
        return true
      }
      if (n.type === 'AssignmentExpression' && n.operator === '=') {
        if (isModExp(n.left) && !isShadowed(sc, 'module')) {
          modExportCount++
          if (
            !isTop ||
            sc.length > 1 ||
            modExportCount > 1 ||
            !isPureStaticObjectLiteral(n.right)
          ) {
            safe = false
            return true
          }
          return false
        }
        const hit = expProp(n.left)
        if (hit && !isShadowed(sc, hit.base) && (!isTop || sc.length > 1)) {
          assignCounts.set(hit.prop, (assignCounts.get(hit.prop) ?? 0) + 2)
        }
      }
      return false
    })
  }

  for (const stmt of ast.body) {
    if (stmt.type === 'ExpressionStatement') {
      const e = unwrap(stmt.expression)
      if (e.type === 'AssignmentExpression' && e.operator === '=') {
        const hit = expProp(e.left)
        if (hit && !topNames.has(hit.base)) {
          const { targets, leaf } = unwrapChainAssign(e.right)
          if (isVoidZero(leaf)) {
            continue
          }
          if (targets.length === 0) {
            assignCounts.set(hit.prop, (assignCounts.get(hit.prop) ?? 0) + 1)
            const rhs = unwrap(e.right)
            if (rhs.type === 'Identifier') {
              candidates.set(hit.prop, rhs.name)
            }
            continue
          }
        }
      }
    }
    checkUnsafe(stmt, stmt.type === 'ExpressionStatement')
  }

  if (!safe) {
    return { safe: false, staticExports: new Map() }
  }

  for (const [prop, localName] of candidates) {
    if (assignCounts.get(prop) !== 1) {
      continue
    }
    const info = topBindings.get(localName)
    if (!info) {
      continue
    }
    staticExports.set(prop, { prop, localName, kind: info.kind, noFreeThis: info.noFreeThis })
  }

  return { safe: true, staticExports }
}

function collectAllIdentifiers(body: readonly Node[], out: Set<string>): void {
  const visit = (n: Node): void => {
    if (n.type === 'Identifier') {
      out.add(n.name)
    }
    const rec = n as unknown as Record<string, unknown>
    for (const k of visitorKeys[n.type] ?? []) {
      const c = rec[k]
      for (const x of Array.isArray(c) ? c : [c]) {
        if (isNode(x)) {
          visit(x)
        }
      }
    }
  }
  body.forEach(visit)
}

function makeFreshAlias(used: Set<string>, ns: string, prop: string): string {
  const base = `__jex_cjs_${ns}_${prop}`
  let name = base
  for (let i = 0; used.has(name); i++) {
    name = `${base}_${i}`
  }
  used.add(name)
  return name
}

function isSimpleNsMember(n: Node, nsNames: ReadonlySet<string>, sc: readonly Set<string>[]) {
  if (
    n.type !== 'MemberExpression' ||
    n.optional ||
    n.computed ||
    n.object.type !== 'Identifier' ||
    !nsNames.has(n.object.name) ||
    isShadowed(sc, n.object.name) ||
    n.property.type !== 'Identifier'
  ) {
    return null
  }
  return { ns: n.object.name, prop: n.property.name, node: n }
}

function collectSafeCallableExports(depRec: ModuleRecord): Set<string> {
  const safeBindings = new Set<Binding>()
  for (const stmt of depRec.unit.body) {
    if (stmt.type !== 'VariableDeclaration') {
      continue
    }
    for (const d of stmt.declarations) {
      if (d.id.type !== 'Identifier' || !d.init) {
        continue
      }
      const b = depRec.unit.names.get(d.id.name)
      const init = unwrap(d.init)
      if (
        b?.kind === 'value' &&
        !b.mutable &&
        (init.type === 'ArrowFunctionExpression' ||
          (init.type === 'FunctionExpression' && !hasFreeThis(init)))
      ) {
        safeBindings.add(b)
      }
    }
  }
  return new Set([...depRec.exports].filter(([, b]) => b && safeBindings.has(b)).map(([k]) => k))
}

export function devirtCjsConsumers(order: ModuleRecord[]): number {
  let rewritten = 0
  const callableCache = new Map<ModuleRecord, Set<string>>()

  for (const rec of order) {
    const nsDeps = new Map<string, Exports>()
    const nsCallables = new Map<string, Set<string>>()
    for (const { node, dep } of rec.imports) {
      for (const s of node.specifiers) {
        if (s.type !== 'ImportDefaultSpecifier') {
          continue
        }
        const local = s.local.name
        const existing = rec.unit.names.get(local)
        if (!existing || existing.kind === 'namespace') {
          continue
        }
        const depRec = order.find((r) => r.exports === dep)
        if (!depRec?.unit.cjsExports || depRec.unit.cjsExports.length === 0) {
          continue
        }
        nsDeps.set(local, dep)
        let callables = callableCache.get(depRec)
        if (!callables) {
          callables = collectSafeCallableExports(depRec)
          callableCache.set(depRec, callables)
        }
        nsCallables.set(local, callables)
      }
    }

    if (nsDeps.size === 0) {
      continue
    }

    const nsNames = new Set(nsDeps.keys())
    const usedNames = new Set<string>(rec.unit.names.keys())
    const roots: Node[] = [...rec.unit.body, ...rec.unit.functions.map((f) => f.n)]
    collectAllIdentifiers(roots, usedNames)
    const aliases = new Map<string, string>()

    const getAlias = (ns: string, prop: string, b: Binding): string => {
      const key = `${ns}.${prop}`
      let alias = aliases.get(key)
      if (!alias) {
        alias = makeFreshAlias(usedNames, ns, prop)
        aliases.set(key, alias)
        rec.unit.names.set(alias, b)
      }
      return alias
    }

    const makeId = (name: string, src: Node) => ({
      type: 'Identifier' as const,
      name,
      start: src.start,
      end: src.end,
    })

    const rewriteNode = (n: Node, sc: Set<string>[]): void => {
      if (n.type.startsWith('TS')) {
        return
      }
      const add = scopeOf(n)
      if (add) {
        sc.push(add)
      }
      const recNode = n as unknown as Record<string, unknown>

      const tryDevirt = (target: Node, isCall: boolean): Node | null => {
        const hit = isSimpleNsMember(target, nsNames, sc)
        if (!hit) {
          return null
        }
        const b = nsDeps.get(hit.ns)?.get(hit.prop)
        const okFn = isCall && b?.kind === 'fn' && !hasFreeThis(b.n)
        const okValFn =
          isCall &&
          b?.kind === 'value' &&
          !b.mutable &&
          nsCallables.get(hit.ns)?.has(hit.prop) === true
        const okVal = !isCall && b?.kind === 'value' && !b.mutable
        if (!okFn && !okValFn && !okVal) {
          return null
        }
        rewritten++
        return makeId(getAlias(hit.ns, hit.prop, b), target)
      }

      for (const k of visitorKeys[n.type] ?? []) {
        if (
          k === 'label' ||
          (n.type === 'AssignmentExpression' && k === 'left') ||
          (n.type === 'UpdateExpression' && k === 'argument') ||
          (n.type === 'UnaryExpression' && n.operator === 'delete' && k === 'argument') ||
          (n.type === 'MemberExpression' && !n.computed && k === 'property')
        ) {
          continue
        }
        const c = recNode[k]
        if (Array.isArray(c)) {
          for (let i = 0; i < c.length; i++) {
            const x = c[i]
            if (isNode(x)) {
              const repl = tryDevirt(x, false)
              if (repl) {
                c[i] = repl
              } else {
                rewriteNode(x, sc)
              }
            }
          }
        } else if (isNode(c)) {
          const repl = tryDevirt(c, n.type === 'CallExpression' && k === 'callee')
          if (repl) {
            recNode[k] = repl
          } else {
            rewriteNode(c, sc)
          }
        }
      }

      if (add) {
        sc.pop()
      }
    }

    for (const root of roots) {
      rewriteNode(root, [new Set()])
    }
  }

  return rewritten
}
