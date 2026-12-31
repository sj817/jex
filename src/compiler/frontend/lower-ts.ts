const initedModuleTsGlobals = new WeakMap<object, Set<number>>()

import type {
  BinaryExpression,
  Node,
  TSEnumDeclaration,
  TSEnumMember,
  TSGlobalDeclaration,
  TSModuleDeclaration,
  UnaryExpression,
} from 'oxc-parser'
import { callbackArity, type IR } from '../midend/ir.ts'
import { emitNestedFnBucket, prepareNestedFunctions } from './lower-hoist.ts'
import type { Stmt } from './modules.ts'
import type { ScopeEnv } from './scope.ts'

type IdentNode = Extract<Node, { type: 'Identifier' }>
export type TsLowerHooks = {
  lowerExpr: (env: ScopeEnv, n: Node) => IR
  lowerBind: (env: ScopeEnv, n: Node, value: IR, kind: 'const' | 'let' | 'assign') => IR[]
  lowerStmt: (env: ScopeEnv, n: Stmt) => IR[]
}

type EnumVal = number | string

function unwrapEnumExpr(n: Node): Node {
  let cur = n
  while (
    cur.type === 'ParenthesizedExpression' ||
    cur.type === 'TSAsExpression' ||
    cur.type === 'TSSatisfiesExpression' ||
    cur.type === 'TSNonNullExpression' ||
    cur.type === 'TSTypeAssertion'
  ) {
    cur = cur.expression
  }
  return cur
}

function evalUnaryEnum(op: UnaryExpression['operator'], val: EnumVal): number | null {
  if (op === '+') return Number(val)
  if (op === '-') return -Number(val)
  if (op === '~') return ~Number(val)
  return null
}

function evalBinaryEnum(
  op: BinaryExpression['operator'],
  left: EnumVal,
  right: EnumVal,
): EnumVal | null {
  if (op === '+') {
    if (typeof left === 'string' || typeof right === 'string') return `${left}${right}`
    return left + right
  }
  const l = Number(left)
  const r = Number(right)
  switch (op) {
    case '-':
      return l - r
    case '*':
      return l * r
    case '/':
      return l / r
    case '%':
      return l % r
    case '**':
      return l ** r
    case '<<':
      return l << r
    case '>>':
      return l >> r
    case '>>>':
      return l >>> r
    case '&':
      return l & r
    case '|':
      return l | r
    case '^':
      return l ^ r
    default:
      return null
  }
}

function evalEnumConstExpr(
  node: Node,
  enumName: string,
  members: Map<string, EnumVal>,
): EnumVal | null {
  const n = unwrapEnumExpr(node)
  if (n.type === 'Literal') {
    if (typeof n.value === 'number' || typeof n.value === 'string') return n.value
    return null
  }
  if (n.type === 'Identifier') {
    const found = members.get(n.name)
    return found === undefined ? null : found
  }
  if (n.type === 'MemberExpression') {
    const obj = unwrapEnumExpr(n.object)
    if (obj.type === 'Identifier' && obj.name === enumName) {
      const key =
        !n.computed && n.property.type === 'Identifier'
          ? n.property.name
          : n.computed && n.property.type === 'Literal'
            ? String(n.property.value)
            : null
      if (key !== null && members.has(key)) return members.get(key) ?? null
    }
    return null
  }
  if (n.type === 'TemplateLiteral' && n.expressions.length === 0) {
    return n.quasis[0]?.value.cooked ?? null
  }
  if (n.type === 'UnaryExpression') {
    const arg = evalEnumConstExpr(n.argument, enumName, members)
    return arg === null ? null : evalUnaryEnum(n.operator, arg)
  }
  if (n.type === 'BinaryExpression') {
    const left = evalEnumConstExpr(n.left, enumName, members)
    const right = evalEnumConstExpr(n.right, enumName, members)
    if (left === null || right === null) return null
    return evalBinaryEnum(n.operator, left, right)
  }
  return null
}

function enumMemberKey(env: ScopeEnv, m: TSEnumMember): string {
  if (m.id.type === 'Identifier') return m.id.name
  if (
    m.id.type === 'Literal' &&
    (typeof m.id.value === 'string' || typeof m.id.value === 'number')
  ) {
    return String(m.id.value)
  }
  return env.unit.fail(m.id, 'unsupported enum member name')
}

function ensureContainerBinding(
  env: ScopeEnv,
  idNode: IdentNode,
  targetObj?: IR,
): { ref: IR; init: IR[] } {
  const name = idNode.name
  if (targetObj) {
    const cur = env.current().get(name)
    if (cur && !cur.pending) return { ref: env.load(cur), init: [] }
    const slot = env.allocSlot()
    const localRef = { slot, constant: true, state: { captured: false, written: false } }
    env.current().set(name, localRef)
    const ir: IR = ['local', slot]
    const init: IR[] = [
      ['init', slot, ['get', targetObj, ['str', name]]],
      [
        'if',
        ['===', ir, ['undefined']],
        ['block', ['set', slot, ['object']], ['write', targetObj, ['str', name], ir]],
      ],
    ]
    return { ref: env.load(localRef), init }
  }
  if (env.moduleScope()) {
    const existing = env.unit.names.get(name)
    if (existing?.kind === 'value') {
      let seen = initedModuleTsGlobals.get(env.unit)
      if (!seen) {
        seen = new Set()
        initedModuleTsGlobals.set(env.unit, seen)
      }
      if (seen.has(existing.id)) return { ref: ['global', existing.id], init: [] }
      seen.add(existing.id)
      return { ref: ['global', existing.id], init: [['globalInit', existing.id, ['object']]] }
    }
    if (existing?.kind === 'fn')
      return { ref: ['named', existing.id, callbackArity(existing.n.params)], init: [] }
    const slot = env.state.globals++
    env.unit.names.set(name, { kind: 'value', id: slot, mutable: false })
    env.unit.own.add(name)
    return { ref: ['global', slot], init: [['globalInit', slot, ['object']]] }
  }
  const existing = env.current().get(name)
  if (existing && !existing.pending) return { ref: env.load(existing), init: [] }
  if (existing?.pending) env.current().delete(name)
  const localRef = env.declare(idNode, true)
  return { ref: env.load(localRef), init: [['init', localRef.slot, ['object']]] }
}

function lowerEnumBody(
  env: ScopeEnv,
  n: TSEnumDeclaration,
  enumRef: IR,
  lowerExpr: (env: ScopeEnv, node: Node) => IR,
): IR[] {
  const out: IR[] = []
  const values = new Map<string, EnumVal>()
  let nextNum: number | null = 0
  for (const member of n.body.members) {
    const key = enumMemberKey(env, member)
    if (member.initializer) {
      const evaluated = evalEnumConstExpr(member.initializer, n.id.name, values)
      if (typeof evaluated === 'number') {
        values.set(key, evaluated)
        nextNum = evaluated + 1
        out.push(['write', enumRef, ['str', key], ['num', evaluated]])
        out.push(['write', enumRef, ['str', String(evaluated)], ['str', key]])
      } else if (typeof evaluated === 'string') {
        values.set(key, evaluated)
        nextNum = null
        out.push(['write', enumRef, ['str', key], ['str', evaluated]])
      } else {
        nextNum = null
        const valSlot = env.allocSlot()
        const valRef: IR = ['local', valSlot]
        out.push(['init', valSlot, lowerExpr(env, member.initializer)])
        out.push(['write', enumRef, ['str', key], valRef])
        out.push([
          'if',
          ['===', ['typeof', valRef], ['str', 'number']],
          ['write', enumRef, valRef, ['str', key]],
        ])
      }
      continue
    }
    if (nextNum === null) env.unit.fail(member, 'enum member must have initializer')
    const val = nextNum
    nextNum = val + 1
    values.set(key, val)
    out.push(['write', enumRef, ['str', key], ['num', val]])
    out.push(['write', enumRef, ['str', String(val)], ['str', key]])
  }
  return out
}

export function lowerEnumDecl(
  env: ScopeEnv,
  n: TSEnumDeclaration,
  lowerExpr: (env: ScopeEnv, node: Node) => IR,
  targetObj?: IR,
): IR[] {
  if (n.declare) return []
  const { ref, init } = ensureContainerBinding(env, n.id, targetObj)
  return [...init, ...lowerEnumBody(env, n, ref, lowerExpr)]
}

function flattenNamespaceName(n: Node, out: IdentNode[]): void {
  if (n.type === 'Identifier') {
    out.push(n)
    return
  }
  if (n.type === 'TSQualifiedName') {
    flattenNamespaceName(n.left, out)
    out.push(n.right)
  }
}

function readLocalOrGlobal(env: ScopeEnv, name: string): IR | null {
  const local = env.lookup(name)
  if (local && !local.pending) return env.load(local)
  const b = env.unit.names.get(name)
  if (b?.kind === 'value') return ['global', b.id]
  if (b?.kind === 'fn') return ['named', b.id, callbackArity(b.n.params)]
  return null
}

function emitNamespaceExports(env: ScopeEnv, nsRef: IR, names: string[], out: IR[]): void {
  for (const name of names) {
    const val = readLocalOrGlobal(env, name)
    if (val) {
      env.state.objectMethods.add(name)
      out.push(['write', nsRef, ['str', name], val])
    }
  }
}

function lowerNamespaceStmts(env: ScopeEnv, stmts: Stmt[], nsRef: IR, hooks: TsLowerHooks): IR[] {
  const unwrapped: Stmt[] = []
  const exportNamesByIdx = new Map<number, string[]>()
  const exportedFns: string[] = []
  for (const s of stmts) {
    if (s.type === 'ExportNamedDeclaration' && s.declaration) {
      const d = s.declaration as Stmt
      const idx = unwrapped.length
      if (d.type === 'FunctionDeclaration' && d.id) {
        exportedFns.push(d.id.name)
      } else if (d.type === 'VariableDeclaration') {
        const names: string[] = []
        for (const decl of d.declarations) {
          if (decl.id.type === 'Identifier') names.push(decl.id.name)
        }
        if (names.length) exportNamesByIdx.set(idx, names)
      } else if (d.type === 'ClassDeclaration' && d.id) {
        exportNamesByIdx.set(idx, [d.id.name])
      }
      unwrapped.push(d)
    } else {
      unwrapped.push(s)
    }
  }
  const { plan, pre } = prepareNestedFunctions(env, unwrapped, hooks.lowerBind)
  const out: IR[] = [...pre]
  const flushedFns = new Set<string>()
  const flushExportedFns = () => {
    for (const name of exportedFns) {
      if (flushedFns.has(name)) continue
      const val = readLocalOrGlobal(env, name)
      if (val) {
        env.state.objectMethods.add(name)
        out.push(['write', nsRef, ['str', name], val])
        flushedFns.add(name)
      }
    }
  }
  for (let i = 0; i < unwrapped.length; i++) {
    if (plan) out.push(...emitNestedFnBucket(env, i, plan, hooks.lowerBind))
    flushExportedFns()
    const s = unwrapped[i]
    if (s.type === 'TSDeclareFunction' || s.type === 'FunctionDeclaration') continue
    if (s.type === 'TSEnumDeclaration') {
      const isExport = stmts[i]?.type === 'ExportNamedDeclaration'
      out.push(...lowerEnumDecl(env, s, hooks.lowerExpr, isExport ? nsRef : undefined))
      continue
    }
    if (s.type === 'TSModuleDeclaration') {
      const isExport = stmts[i]?.type === 'ExportNamedDeclaration'
      out.push(...lowerNamespaceDecl(env, s, hooks, isExport ? nsRef : undefined))
      continue
    }
    out.push(...hooks.lowerStmt(env, s))
    const names = exportNamesByIdx.get(i)
    if (names) emitNamespaceExports(env, nsRef, names, out)
  }
  flushExportedFns()
  return out
}

export function lowerNamespaceDecl(
  env: ScopeEnv,
  n: TSModuleDeclaration | TSGlobalDeclaration,
  hooks: TsLowerHooks,
  targetObj?: IR,
): IR[] {
  if (n.declare || n.kind === 'global') return []
  if (n.id.type === 'Literal') return env.unit.fail(n, 'string module declaration not supported')
  const ids: IdentNode[] = []
  flattenNamespaceName(n.id, ids)
  let body = (n.body ?? null) as Node | null
  while (body && body.type === 'TSModuleDeclaration') {
    const bid = (body as TSModuleDeclaration).id
    if (bid.type === 'Identifier') ids.push(bid)
    body = ((body as TSModuleDeclaration).body ?? null) as Node | null
  }
  if (!ids.length) return []
  const out: IR[] = []
  const root = ensureContainerBinding(env, ids[0], targetObj)
  out.push(...root.init)
  let curRef: IR = root.ref
  for (let i = 1; i < ids.length; i++) {
    const seg = ids[i].name
    const slot = env.allocSlot()
    const childRef: IR = ['local', slot]
    out.push(['init', slot, ['get', curRef, ['str', seg]]])
    out.push([
      'if',
      ['===', childRef, ['undefined']],
      ['block', ['set', slot, ['object']], ['write', curRef, ['str', seg], childRef]],
    ])
    curRef = childRef
  }
  if (body && body.type === 'TSModuleBlock') {
    const nsSlot = env.allocSlot()
    const nsRef: IR = ['local', nsSlot]
    out.push(['init', nsSlot, curRef])
    out.push(
      ...env.scoped(() =>
        lowerNamespaceStmts(
          env,
          (body as Extract<Node, { type: 'TSModuleBlock' }>).body as Stmt[],
          nsRef,
          hooks,
        ),
      ),
    )
  }
  return out
}

export function lowerTsDecl(
  env: ScopeEnv,
  n: TSEnumDeclaration | TSModuleDeclaration | TSGlobalDeclaration,
  hooks: TsLowerHooks,
): IR[] {
  return n.type === 'TSEnumDeclaration'
    ? lowerEnumDecl(env, n, hooks.lowerExpr)
    : lowerNamespaceDecl(env, n, hooks)
}

export function emitTsDecl(
  ctx: { env: ScopeEnv; emit: (s: IR) => void },
  n: TSEnumDeclaration | TSModuleDeclaration | TSGlobalDeclaration,
  lowerExpr: (env: ScopeEnv, x: Node) => IR,
  lowerBind: TsLowerHooks['lowerBind'],
  lowerStmt: TsLowerHooks['lowerStmt'],
): void {
  for (const st of lowerTsDecl(ctx.env, n, { lowerExpr, lowerBind, lowerStmt })) ctx.emit(st)
}
