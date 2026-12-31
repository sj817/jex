import type {
  CallExpression,
  Expression,
  Function as FnNode,
  ForOfStatement,
  IdentifierReference,
  Statement,
  VariableDeclaration,
  YieldExpression,
} from 'oxc-parser'
import type { IR } from '../midend/ir.ts'
import {
  cloneAndRename,
  isId,
  isNode,
  MAX_CALLEE_NODES,
  mkBlock,
  mkExprStmt,
  mkId,
  mkLet,
  mkUndef,
  nd,
  type Rec,
  walk,
} from './inline-class-gen-ast.ts'
import { nodeHasSuspend } from './lower-gen.ts'
import { lowerSequence } from './lower-stmt.ts'
import type { Unit } from './modules.ts'
import type { ScopeEnv } from './scope.ts'

let nextUid = 1

const reassignedCache = new WeakMap<Unit, Set<string>>()

function collectAssignTargetIds(target: unknown, out: Set<string>): void {
  if (!isNode(target)) {
    return
  }
  if (target.type === 'Identifier' && typeof target.name === 'string') {
    out.add(target.name)
    return
  }
  if (target.type === 'ArrayPattern' && Array.isArray(target.elements)) {
    for (const el of target.elements) {
      collectAssignTargetIds(el, out)
    }
    return
  }
  if (target.type === 'ObjectPattern' && Array.isArray(target.properties)) {
    for (const prop of target.properties) {
      if (isNode(prop)) {
        collectAssignTargetIds(prop.type === 'RestElement' ? prop.argument : prop.value, out)
      }
    }
    return
  }
  if (target.type === 'RestElement') {
    collectAssignTargetIds(target.argument, out)
  } else if (target.type === 'AssignmentPattern') {
    collectAssignTargetIds(target.left, out)
  }
}

function getReassignedNames(unit: Unit): Set<string> {
  const cached = reassignedCache.get(unit)
  if (cached) {
    return cached
  }

  const out = new Set<string>()
  walk(unit.body, (n) => {
    if (n.type === 'AssignmentExpression' || n.type === 'UpdateExpression') {
      collectAssignTargetIds(n.type === 'AssignmentExpression' ? n.left : n.argument, out)
    } else if (
      (n.type === 'ForInStatement' || n.type === 'ForOfStatement') &&
      isNode(n.left) &&
      n.left.type !== 'VariableDeclaration'
    ) {
      collectAssignTargetIds(n.left, out)
    }
    return undefined
  })

  reassignedCache.set(unit, out)
  return out
}

function consumerHasUnboundJump(v: unknown, loopDepth: number, switchDepth: number): boolean {
  if (Array.isArray(v)) {
    return v.some((item) => consumerHasUnboundJump(item, loopDepth, switchDepth))
  }
  if (!isNode(v)) {
    return false
  }
  if (
    v.type === 'FunctionDeclaration' ||
    v.type === 'FunctionExpression' ||
    v.type === 'ArrowFunctionExpression' ||
    v.type === 'ClassDeclaration' ||
    v.type === 'ClassExpression'
  ) {
    return false
  }
  if (v.type === 'ReturnStatement') {
    return true
  }
  if (v.type === 'BreakStatement') {
    return Boolean(v.label) || (loopDepth === 0 && switchDepth === 0)
  }
  if (v.type === 'ContinueStatement') {
    return Boolean(v.label) || loopDepth === 0
  }

  const isLoop =
    v.type === 'ForStatement' ||
    v.type === 'WhileStatement' ||
    v.type === 'DoWhileStatement' ||
    v.type === 'ForInStatement' ||
    v.type === 'ForOfStatement'
  const nextLoop = isLoop ? loopDepth + 1 : loopDepth
  const nextSwitch = v.type === 'SwitchStatement' ? switchDepth + 1 : switchDepth

  for (const k of Object.keys(v)) {
    if (k === 'start' || k === 'end' || k === 'loc' || k === 'type') {
      continue
    }
    const val = v[k]
    if (val && typeof val === 'object' && consumerHasUnboundJump(val, nextLoop, nextSwitch)) {
      return true
    }
  }
  return false
}

interface AnalyzedGen {
  params: string[]
  locals: Set<string>
  body: Statement[]
  yieldCount: number
}

function analyzeSyncGen(name: string, fn: FnNode): AnalyzedGen | null {
  if (!fn.generator || fn.async || !fn.body) {
    return null
  }

  const params: string[] = []
  for (const p of fn.params) {
    if (p.type !== 'Identifier') {
      return null
    }
    params.push(p.name)
  }

  const locals = new Set<string>()
  const validYieldExprs = new Set<Rec>()
  let count = 0
  let ok = true
  let yieldCount = 0

  walk(fn.body.body, (n) => {
    if (!ok || ++count > MAX_CALLEE_NODES) {
      ok = false
      return false
    }
    if (
      n.type === 'TryStatement' ||
      n.type === 'ReturnStatement' ||
      n.type === 'WithStatement' ||
      n.type === 'Super' ||
      n.type === 'ThisExpression' ||
      n.type === 'FunctionDeclaration' ||
      n.type === 'FunctionExpression' ||
      n.type === 'ArrowFunctionExpression' ||
      n.type === 'ClassDeclaration' ||
      n.type === 'ClassExpression'
    ) {
      ok = false
      return false
    }
    if (n.type === 'Identifier' && (n.name === 'arguments' || n.name === name)) {
      ok = false
      return false
    }
    if (n.type === 'CallExpression' && isId(n.callee) && n.callee.name === 'eval') {
      ok = false
      return false
    }
    if (n.type === 'VariableDeclaration' && n.kind !== 'let' && n.kind !== 'const') {
      ok = false
      return false
    }
    if (n.type === 'VariableDeclarator') {
      if (!isId(n.id)) {
        ok = false
        return false
      }
      locals.add(n.id.name)
    }
    if (n.type === 'ExpressionStatement' && isNode(n.expression)) {
      if (n.expression.type === 'YieldExpression') {
        if (n.expression.delegate) {
          ok = false
          return false
        }
        validYieldExprs.add(n.expression)
        yieldCount++
      }
    } else if (n.type === 'YieldExpression' && !validYieldExprs.has(n)) {
      ok = false
      return false
    }
    return undefined
  })

  if (!ok || yieldCount === 0) {
    return null
  }
  return { params, locals, body: fn.body.body, yieldCount }
}

function cloneAst(v: unknown): unknown {
  if (Array.isArray(v)) {
    return v.map(cloneAst)
  }
  if (!isNode(v)) {
    return v
  }
  const out: Rec = {}
  for (const k of Object.keys(v)) {
    const val = v[k]
    out[k] = val && typeof val === 'object' ? cloneAst(val) : val
  }
  return out
}

function makeYieldBlock(
  ye: YieldExpression,
  loopKind: 'const' | 'let',
  loopVar: string,
  consumerBody: Statement,
  uid: number,
  idx: number,
): Statement {
  const tmpName = `__jex_gv_${uid}_${idx}`
  const valExpr = (ye.argument ?? mkUndef(ye)) as Expression
  const bodyCopy = idx === 0 ? consumerBody : (cloneAst(consumerBody) as Statement)
  const bindStmt = nd<Statement>('VariableDeclaration', ye, {
    kind: loopKind,
    declarations: [
      {
        type: 'VariableDeclarator',
        id: mkId(loopVar, ye),
        init: mkId(tmpName, ye),
        start: ye.start,
        end: ye.end,
      },
    ],
  })
  return mkBlock([mkLet(tmpName, valExpr, ye), mkBlock([bindStmt, bodyCopy], ye)], ye)
}

function replaceYieldStmts(
  s: Statement,
  loopKind: 'const' | 'let',
  loopVar: string,
  consumerBody: Statement,
  uid: number,
  state: { idx: number },
): Statement {
  if (s.type === 'ExpressionStatement' && s.expression.type === 'YieldExpression') {
    return makeYieldBlock(s.expression, loopKind, loopVar, consumerBody, uid, state.idx++)
  }

  switch (s.type) {
    case 'BlockStatement':
      return {
        ...s,
        body: s.body.map((st) =>
          replaceYieldStmts(st, loopKind, loopVar, consumerBody, uid, state),
        ),
      } as unknown as Statement
    case 'IfStatement':
      return {
        ...s,
        consequent: replaceYieldStmts(s.consequent, loopKind, loopVar, consumerBody, uid, state),
        alternate: s.alternate
          ? replaceYieldStmts(s.alternate, loopKind, loopVar, consumerBody, uid, state)
          : null,
      } as unknown as Statement
    case 'WhileStatement':
    case 'DoWhileStatement':
    case 'ForStatement':
    case 'ForInStatement':
    case 'ForOfStatement':
    case 'LabeledStatement':
      return {
        ...s,
        body: replaceYieldStmts(s.body, loopKind, loopVar, consumerBody, uid, state),
      } as unknown as Statement
    case 'SwitchStatement':
      return {
        ...s,
        cases: s.cases.map((c) => ({
          ...c,
          consequent: c.consequent.map((st) =>
            replaceYieldStmts(st, loopKind, loopVar, consumerBody, uid, state),
          ),
        })),
      } as unknown as Statement
    default:
      return s
  }
}

export function tryFuseSyncGenForOf(
  env: ScopeEnv,
  n: ForOfStatement,
  left: VariableDeclaration,
): IR[] | null {
  if (left.kind !== 'const' && left.kind !== 'let') {
    return null
  }
  if (left.declarations.length !== 1) {
    return null
  }
  const decl = left.declarations[0]
  if (decl?.id.type !== 'Identifier') {
    return null
  }

  const rhs = n.right
  if (rhs.type !== 'CallExpression' || rhs.callee.type !== 'Identifier') {
    return null
  }
  const call = rhs as CallExpression
  if (call.arguments.some((a) => a.type === 'SpreadElement')) {
    return null
  }

  const genName = (rhs.callee as IdentifierReference).name
  if (env.lookup(genName)) {
    return null
  }
  const binding = env.unit.names.get(genName)
  if (binding?.kind !== 'fn') {
    return null
  }
  if (getReassignedNames(env.unit).has(genName)) {
    return null
  }

  const info = analyzeSyncGen(genName, binding.n)
  if (!info) {
    return null
  }

  if (nodeHasSuspend(n.body) || consumerHasUnboundJump(n.body, 0, 0)) {
    return null
  }

  const uid = nextUid++
  const rename = new Map<string, string>()
  const lblPrefix = `__jex_gl_${uid}_`
  const paramStmts: Statement[] = []
  const args = call.arguments as Expression[]

  for (let i = 0; i < info.params.length; i++) {
    const pName = info.params[i]
    const renamed = `__jex_gi_${uid}_${pName}`
    rename.set(pName, renamed)
    paramStmts.push(mkLet(renamed, args[i] ?? mkUndef(n), n))
  }
  for (let i = info.params.length; i < args.length; i++) {
    const extra = args[i]
    if (extra) {
      paramStmts.push(mkExprStmt(extra, n))
    }
  }
  for (const loc of info.locals) {
    rename.set(loc, `__jex_gi_${uid}_${loc}`)
  }

  const clonedBody = cloneAndRename(
    info.body,
    rename,
    lblPrefix,
    { kind: 'tail' },
    false,
  ) as Statement[]
  const loopVar = decl.id.name
  const state = { idx: 0 }
  const fusedBody = clonedBody.map((st) =>
    replaceYieldStmts(st, left.kind as 'const' | 'let', loopVar, n.body, uid, state),
  )

  return lowerSequence(env, [...paramStmts, ...fusedBody])
}
