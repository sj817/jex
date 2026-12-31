import type { Node, TSEnumDeclaration, TSGlobalDeclaration, TSModuleDeclaration } from 'oxc-parser'
import { callbackArity, type IR } from '../midend/ir.ts'
import { emitNestedFnBucket, prepareNestedFunctions } from './lower-hoist.ts'
import { lowerEnumDecl } from './lower-ts-enum.ts'
import type { Stmt } from './modules.ts'
import type { ScopeEnv } from './scope.ts'

const initedModuleTsGlobals = new WeakMap<object, Set<number>>()

type IdentNode = Extract<Node, { type: 'Identifier' }>

export type TsLowerHooks = {
  lowerExpr: (env: ScopeEnv, n: Node) => IR
  lowerBind: (env: ScopeEnv, n: Node, value: IR, kind: 'const' | 'let' | 'assign') => IR[]
  lowerStmt: (env: ScopeEnv, n: Stmt) => IR[]
}

export function ensureContainerBinding(
  env: ScopeEnv,
  idNode: IdentNode,
  targetObj?: IR,
): { ref: IR; init: IR[] } {
  const name = idNode.name

  if (targetObj) {
    const cur = env.current().get(name)
    if (cur && !cur.pending) {
      return { ref: env.load(cur), init: [] }
    }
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
      if (seen.has(existing.id)) {
        return { ref: ['global', existing.id], init: [] }
      }
      seen.add(existing.id)
      return { ref: ['global', existing.id], init: [['globalInit', existing.id, ['object']]] }
    }
    if (existing?.kind === 'fn') {
      return { ref: ['named', existing.id, callbackArity(existing.n.params)], init: [] }
    }
    const slot = env.state.globals++
    env.unit.names.set(name, { kind: 'value', id: slot, mutable: false })
    env.unit.own.add(name)
    return { ref: ['global', slot], init: [['globalInit', slot, ['object']]] }
  }

  const existing = env.current().get(name)

  if (existing && !existing.pending) {
    return { ref: env.load(existing), init: [] }
  }

  if (existing?.pending) {
    env.current().delete(name)
  }
  const localRef = env.declare(idNode, true)

  return { ref: env.load(localRef), init: [['init', localRef.slot, ['object']]] }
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
  if (local && !local.pending) {
    return env.load(local)
  }
  const b = env.unit.names.get(name)
  if (b?.kind === 'value') {
    return ['global', b.id]
  }
  if (b?.kind === 'fn') {
    return ['named', b.id, callbackArity(b.n.params)]
  }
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
          if (decl.id.type === 'Identifier') {
            names.push(decl.id.name)
          }
        }
        if (names.length) {
          exportNamesByIdx.set(idx, names)
        }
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
      if (flushedFns.has(name)) {
        continue
      }
      const val = readLocalOrGlobal(env, name)
      if (val) {
        env.state.objectMethods.add(name)
        out.push(['write', nsRef, ['str', name], val])
        flushedFns.add(name)
      }
    }
  }

  for (let i = 0; i < unwrapped.length; i++) {
    if (plan) {
      out.push(...emitNestedFnBucket(env, i, plan, hooks.lowerBind))
    }
    flushExportedFns()
    const s = unwrapped[i]
    if (s.type === 'TSDeclareFunction' || s.type === 'FunctionDeclaration') {
      continue
    }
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
    if (names) {
      emitNamespaceExports(env, nsRef, names, out)
    }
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
  if (n.declare || n.kind === 'global') {
    return []
  }

  if (n.id.type === 'Literal') {
    return env.unit.fail(n, 'string module declaration not supported')
  }

  const ids: IdentNode[] = []
  flattenNamespaceName(n.id, ids)
  let body = (n.body ?? null) as Node | null

  while (body && body.type === 'TSModuleDeclaration') {
    const bid = (body as TSModuleDeclaration).id
    if (bid.type === 'Identifier') {
      ids.push(bid)
    }
    body = ((body as TSModuleDeclaration).body ?? null) as Node | null
  }

  if (!ids.length) {
    return []
  }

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
  for (const st of lowerTsDecl(ctx.env, n, { lowerExpr, lowerBind, lowerStmt })) {
    ctx.emit(st)
  }
}

export { lowerEnumDecl } from './lower-ts-enum.ts'
