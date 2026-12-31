import type { Node, Function as OxcFunction } from 'oxc-parser'
import {
  type Compiled,
  type CompileOptions,
  type CompilerState,
  type GenKind,
  type IR,
  needsCell,
  runtimeParams,
} from '../midend/ir.ts'
import { lowerAsyncForIn, lowerAsyncWhile } from './lower-async-assign.ts'
import {
  AsyncCtx,
  emitJump,
  emitReturn,
  lowerAsyncEffect,
  lowerAsyncExpr,
} from './lower-async-expr.ts'
import {
  type AsyncLoopOps,
  clearScopeSlots,
  lowerAsyncFor,
  lowerAsyncForOf,
  lowerAsyncJump,
  lowerAsyncSwitch,
  lowerAsyncTry,
} from './lower-async-loops.ts'
import { lowerClassDeclaration } from './lower-class.ts'
import { lowerAsyncLabeled, lowerAsyncUsing, nodeHasSuspend } from './lower-gen.ts'
import {
  emitNestedFnBucket,
  hoistFunctionVars,
  type NestedFnPlan,
  prepareNestedFunctions,
} from './lower-hoist.ts'
import { lowerBind, lowerStatement as lowerStmt } from './lower-stmt.ts'
import { emitTsDecl } from './lower-ts.ts'
import { evalStaticTypeofGuard, lowerFunctionExpr, lowerSiblingClosures } from './lower-values.ts'
import { bindings, type Stmt, type Unit } from './modules.ts'
import { ScopeEnv } from './scope.ts'

const loopOps: AsyncLoopOps = { lowerAsyncBlock, lowerAsyncSequence }

const STRUCT_BLOCKED = new Set([
  'ReturnStatement',
  'ThrowStatement',
  'TryStatement',
  'SwitchStatement',
  'LabeledStatement',
  'ForOfStatement',
  'ForInStatement',
])

function hasStructuredBlocker(node: Node | null | undefined, inLoop = false): boolean {
  if (!node) return false
  if (node.type === 'BreakStatement' || node.type === 'ContinueStatement')
    return !inLoop || !!node.label
  if (STRUCT_BLOCKED.has(node.type)) return true
  if (node.type === 'VariableDeclaration' && (node.kind === 'using' || node.kind === 'await using'))
    return true
  if (
    node.type === 'FunctionExpression' ||
    node.type === 'ArrowFunctionExpression' ||
    node.type === 'FunctionDeclaration' ||
    node.type === 'ClassDeclaration' ||
    node.type === 'ClassExpression'
  )
    return false
  const isLoop =
    node.type === 'WhileStatement' ||
    node.type === 'DoWhileStatement' ||
    node.type === 'ForStatement'
  for (const [k, val] of Object.entries(node)) {
    if (!val || typeof val !== 'object') continue
    const childInLoop = inLoop || (isLoop && k === 'body')
    if (Array.isArray(val)) {
      for (const item of val) {
        if (
          item &&
          typeof item === 'object' &&
          'type' in item &&
          hasStructuredBlocker(item as Node, childInLoop)
        )
          return true
      }
    } else if ('type' in val && hasStructuredBlocker(val as Node, childInLoop)) return true
  }
  return false
}

function canStayStructured(ctx: AsyncCtx, n: Node): boolean {
  if (ctx.env.pendingLoopLabels.length > 0) return false
  return !nodeHasSuspend(n) && !hasStructuredBlocker(n)
}

function lowerAsyncBlock(ctx: AsyncCtx, n: Stmt) {
  if (n.type === 'BlockStatement') {
    ctx.env.scoped(() => {
      lowerAsyncSequence(ctx, n.body)
      clearScopeSlots(ctx)
    })
  } else lowerAsyncStmt(ctx, n)
}

function lowerAsyncStmt(ctx: AsyncCtx, n: Stmt) {
  if (ctx.isTerminated()) return
  switch (n.type) {
    case 'TSDeclareFunction':
    case 'TSTypeAliasDeclaration':
    case 'TSInterfaceDeclaration':
    case 'FunctionDeclaration':
    case 'EmptyStatement':
      return
    case 'TSModuleDeclaration':
    case 'TSEnumDeclaration':
      return emitTsDecl(ctx, n, (_, x) => lowerAsyncExpr(ctx, x), lowerBind, lowerStmt)
    case 'BlockStatement':
      return lowerAsyncBlock(ctx, n)
    case 'VariableDeclaration':
      if (n.declare) return
      if (!['const', 'let', 'var'].includes(n.kind))
        ctx.env.unit.fail(n, 'only const, let and var supported')
      for (const d of n.declarations) {
        if (n.kind === 'var' && !d.init) continue
        const mark = ctx.temps.length
        const val = d.init ? lowerAsyncExpr(ctx, d.init) : (['undefined'] as IR)
        const kind = n.kind === 'var' ? 'assign' : n.kind === 'const' ? 'const' : 'let'
        for (const s of lowerBind(ctx.env, d.id, val, kind)) ctx.emit(s)
        ctx.clearTemps(mark)
      }
      return
    case 'ExpressionStatement':
      return lowerAsyncEffect(ctx, n.expression)
    case 'ClassDeclaration':
      if (n.declare) return
      for (const s of lowerClassDeclaration(ctx.env, n)) ctx.emit(s)
      return
    case 'ExportDefaultDeclaration': {
      const d = n.declaration
      if (d.type === 'Identifier' && ctx.env.unit.names.get(d.name)?.kind === 'fn') return
      const b = ctx.env.unit.names.get('#default')
      if (b?.kind !== 'value') ctx.env.unit.fail(n)
      const mark = ctx.temps.length
      ctx.emit(['globalInit', b.id, lowerAsyncExpr(ctx, d)])
      ctx.clearTemps(mark)
      return
    }
    case 'ReturnStatement': {
      if (ctx.env.noReturn) ctx.env.unit.fail(n, 'return is not allowed at module top level')
      const mark = ctx.temps.length
      const retSlot = ctx.env.allocSlot()
      ctx.emit([
        'set',
        retSlot,
        n.argument ? lowerAsyncExpr(ctx, n.argument) : (['undefined'] as IR),
      ])
      ctx.clearTemps(mark)
      emitReturn(ctx, ['local', retSlot])
      return
    }
    case 'ThrowStatement': {
      const mark = ctx.temps.length
      const errSlot = ctx.env.allocSlot()
      ctx.emit(['set', errSlot, lowerAsyncExpr(ctx, n.argument)])
      ctx.clearTemps(mark)
      ctx.emit(['asyncThrow', ['local', errSlot]])
      return
    }
    case 'IfStatement': {
      if (canStayStructured(ctx, n)) {
        for (const s of lowerStmt(ctx.env, n)) ctx.emit(s)
        return
      }
      const staticGuard = evalStaticTypeofGuard(ctx.env, n.test)
      if (staticGuard === true) return lowerAsyncBlock(ctx, n.consequent)
      if (staticGuard === false) return n.alternate ? lowerAsyncBlock(ctx, n.alternate) : undefined
      const mark = ctx.temps.length
      const cond = lowerAsyncExpr(ctx, n.test)
      const consPc = ctx.newState()
      const afterPc = ctx.newState()
      const altPc = n.alternate ? ctx.newState() : afterPc
      ctx.emitBranch(cond, consPc, altPc, mark)
      ctx.switchTo(consPc)
      lowerAsyncBlock(ctx, n.consequent)
      if (!ctx.isTerminated()) ctx.emit(['asyncGoto', afterPc])
      if (n.alternate) {
        ctx.switchTo(altPc)
        lowerAsyncBlock(ctx, n.alternate)
        if (!ctx.isTerminated()) ctx.emit(['asyncGoto', afterPc])
      }
      ctx.switchTo(afterPc)
      return
    }
    case 'WhileStatement':
    case 'DoWhileStatement':
      if (canStayStructured(ctx, n)) {
        for (const s of lowerStmt(ctx.env, n)) ctx.emit(s)
        return
      }
      return lowerAsyncWhile(ctx, n, lowerAsyncBlock)
    case 'ForStatement':
      if (canStayStructured(ctx, n)) {
        for (const s of lowerStmt(ctx.env, n)) ctx.emit(s)
        return
      }
      return lowerAsyncFor(ctx, n, loopOps)
    case 'ForOfStatement':
      return lowerAsyncForOf(ctx, n, loopOps)
    case 'ForInStatement':
      return lowerAsyncForIn(ctx, n, lowerAsyncBlock, clearScopeSlots)
    case 'SwitchStatement':
      return lowerAsyncSwitch(ctx, n, loopOps)
    case 'TryStatement':
      return lowerAsyncTry(ctx, n, loopOps)
    case 'LabeledStatement':
      return lowerAsyncLabeled(ctx, n, lowerAsyncStmt, lowerAsyncBlock)
    case 'BreakStatement':
    case 'ContinueStatement':
      return lowerAsyncJump(ctx, n)
    default:
      ctx.env.unit.fail(n)
  }
}

function lowerAsyncSeqItems(
  ctx: AsyncCtx,
  nodes: Stmt[],
  plan: NestedFnPlan | null = null,
  offset = 0,
) {
  for (let i = 0; i < nodes.length; i++) {
    const absIdx = offset + i
    if (plan) for (const s of emitNestedFnBucket(ctx.env, absIdx, plan, lowerBind)) ctx.emit(s)
    const n = nodes[i]
    if (n.type === 'TSDeclareFunction' || n.type === 'FunctionDeclaration') continue
    const sibGroup = plan?.siblingGroups.get(absIdx)
    if (sibGroup) {
      for (const s of lowerSiblingClosures(ctx.env, sibGroup, lowerBind)) ctx.emit(s)
      i += sibGroup.count - 1
      continue
    }
    if (n.type === 'VariableDeclaration' && (n.kind === 'using' || n.kind === 'await using')) {
      lowerAsyncUsing(ctx, n, 0, nodes.slice(i + 1), lowerAsyncSeqItems, emitReturn, emitJump)
      return
    }
    if (
      n.type === 'VariableDeclaration' &&
      (n.kind === 'let' || n.kind === 'const' || n.kind === 'var') &&
      plan &&
      n.declarations.some(
        (d) =>
          d.id.type === 'Identifier' &&
          (plan.hoistedVars.has(d.id.name) || plan.selfClosures.has(d.id.name)),
      )
    ) {
      const bindKind = n.kind === 'const' ? 'const' : n.kind === 'var' ? 'assign' : 'let'
      for (const d of n.declarations) {
        if (n.kind === 'var' && !d.init) continue
        const mark = ctx.temps.length
        const val: IR =
          d.id.type === 'Identifier' &&
          plan.selfClosures.has(d.id.name) &&
          d.init &&
          (d.init.type === 'ArrowFunctionExpression' || d.init.type === 'FunctionExpression')
            ? lowerFunctionExpr(ctx.env, d.init, false, d.id.name)
            : d.init
              ? lowerAsyncExpr(ctx, d.init)
              : ['undefined']
        if (d.id.type === 'Identifier' && plan.hoistedVars.has(d.id.name))
          ctx.emit(ctx.env.storeBinding(d.id, val))
        else for (const s of lowerBind(ctx.env, d.id, val, bindKind)) ctx.emit(s)
        ctx.clearTemps(mark)
      }
      continue
    }
    lowerAsyncStmt(ctx, n)
  }
}

function lowerAsyncSequence(ctx: AsyncCtx, nodes: Stmt[]) {
  const { plan, pre } = prepareNestedFunctions(ctx.env, nodes, lowerBind)
  for (const s of pre) ctx.emit(s)
  lowerAsyncSeqItems(ctx, nodes, plan, 0)
}

export function compileAsyncFunction(
  state: CompilerState,
  unit: Unit,
  params: OxcFunction['params'],
  body: Stmt[] | Node,
  options: CompileOptions = {},
): Compiled {
  state.control = state.exceptions = true
  const realParams = runtimeParams(params)
  const fixed = realParams.length - Number(realParams.at(-1)?.type === 'RestElement')
  const env = new ScopeEnv(
    state,
    unit,
    options.top,
    options.outer,
    options.captures,
    options.home,
    options.privates,
    options.hasThis,
    options.noReturn,
    options.classSelfs,
    options.selfFn,
    options.hasArguments,
    options.selfFns,
    options.sharedCaptured,
  )
  const paramNames = new Set<string>()
  for (const p of realParams) {
    env.reserve(p)
    for (const id of bindings(p)) paramNames.add(id.name)
  }
  const initStmts: IR[] = realParams.flatMap((p, i) =>
    p.type === 'RestElement'
      ? lowerBind(env, p.argument, ['rest', i], 'let')
      : lowerBind(env, p, ['parameter', i], 'let'),
  )
  if (Array.isArray(body)) initStmts.push(...hoistFunctionVars(env, body, paramNames))
  const genKind: GenKind = options.isGenerator ? (options.isAsync ? 'async_gen' : 'gen') : 'async'
  const ctx = new AsyncCtx(env, genKind, (v) => emitReturn(ctx, v))
  if (Array.isArray(body)) {
    lowerAsyncSequence(ctx, body)
    if (!ctx.isTerminated()) ctx.emit(['asyncReturn', ['undefined']])
  } else {
    const val = lowerAsyncExpr(ctx, body)
    ctx.emit(['asyncReturn', val])
  }
  for (const [name, slot] of env.selfSlots) {
    const sf = env.selfFns.get(name)
    if (sf) initStmts.unshift(['init', slot.slot, ['selfClosure', sf.id, sf.arity]])
  }
  if (env.argumentsSlot) {
    const argRef = env.argumentsSlot
    const argInit: IR = ['init', argRef.slot, ['rest', 0]]
    env.fixups.push(() => {
      if (needsCell(argRef, env.state.noArc)) argInit[2] = ['array', ['rest', 0]]
    })
    initStmts.unshift(argInit)
  }
  return genKind === 'async'
    ? [fixed, env.count, initStmts, ctx.states]
    : [fixed, env.count, initStmts, ctx.states, genKind]
}

export function compileTopLevelAsync(state: CompilerState, units: Unit[]): Compiled {
  state.control = state.exceptions = true
  const env = new ScopeEnv(state, units[0], true, undefined, [], undefined, undefined, false, true)
  const ctx = new AsyncCtx(env, 'async', (v) => emitReturn(ctx, v))
  for (const unit of units) {
    env.unit = unit
    env.scopes = [new Map()]
    for (const id of unit.varGlobals) ctx.emit(['globalInit', id, ['undefined']])
    lowerAsyncSequence(ctx, unit.body)
  }
  if (!ctx.isTerminated()) ctx.emit(['asyncReturn', ['undefined']])
  return [0, env.count, [], ctx.states]
}
