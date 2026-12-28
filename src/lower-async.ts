import type {
  ForInStatement,
  ForOfStatement,
  ForStatement,
  Node,
  Function as OxcFunction,
  SwitchStatement,
  TryStatement,
} from 'oxc-parser'
import {
  type Compiled,
  type CompileOptions,
  type CompilerState,
  type GenKind,
  type IR,
  runtimeParams,
} from './ir.ts'
import { AsyncCtx, type FinFrame, lowerAsyncAssign, lowerAsyncExpr } from './lower-async-expr.ts'
import { lowerClassDeclaration } from './lower-class.ts'
import { lowerAsyncLabeled, lowerAsyncUsing, lowerForAwaitOf } from './lower-gen.ts'
import { lowerBind } from './lower-stmt.ts'
import type { Stmt, Unit } from './modules.ts'
import { ScopeEnv } from './scope.ts'

function emitReturn(ctx: AsyncCtx, value: IR, clearActiveFin?: FinFrame) {
  const fin = ctx.fins.at(-1)
  if (fin) {
    ctx.emit(['set', fin.valSlot, value])
    ctx.emit(['set', fin.kindSlot, ['num', 1]])
    if (clearActiveFin) ctx.emit(['asyncClear', clearActiveFin.kindSlot, clearActiveFin.valSlot])
    ctx.emit(['asyncGoto', fin.startPc])
    return
  }
  if (clearActiveFin) ctx.emit(['asyncClear', clearActiveFin.kindSlot, clearActiveFin.valSlot])
  ctx.emit(['asyncReturn', value])
}

function emitJump(ctx: AsyncCtx, targetPc: number, targetDepth: number, clearSlots: number[] = []) {
  if (clearSlots.length) ctx.emit(['asyncClear', ...clearSlots])
  const fin = ctx.fins.at(-1)
  if (fin && fin.depth > targetDepth) {
    let code = fin.jumps.get(targetPc)
    if (code === undefined) {
      code = 3 + fin.jumps.size
      fin.jumps.set(targetPc, code)
    }
    ctx.emit(['set', fin.kindSlot, ['num', code]])
    ctx.emit(['asyncGoto', fin.startPc])
    return
  }
  ctx.emit(['asyncGoto', targetPc])
}

function lowerAsyncFinally(
  ctx: AsyncCtx,
  finFrame: FinFrame,
  finCatchPc: number,
  finalizer: NonNullable<TryStatement['finalizer']>,
  afterPc: number,
) {
  ctx.fins.pop()
  ctx.switchTo(finCatchPc)
  ctx.emit(['set', finFrame.kindSlot, ['num', 2]])
  ctx.emit(['asyncGoto', finFrame.startPc])

  ctx.switchTo(finFrame.startPc)
  lowerAsyncBlock(ctx, finalizer)
  if (ctx.isTerminated()) return

  const finRetPc = ctx.newState()
  const finThrowPc = ctx.newState()
  const jumpFlat: number[] = []
  const jumpTargets: [number, number][] = []
  for (const [targetPc, code] of finFrame.jumps) {
    const proxyPc = ctx.newState()
    jumpFlat.push(code, proxyPc)
    jumpTargets.push([proxyPc, targetPc])
  }
  ctx.emit(['asyncFinDispatch', finFrame.kindSlot, afterPc, finRetPc, finThrowPc, ...jumpFlat])

  ctx.switchTo(finRetPc)
  const retTmp = ctx.env.allocSlot()
  ctx.emit(['set', retTmp, ['local', finFrame.valSlot]])
  ctx.emit(['asyncClear', finFrame.valSlot])
  emitReturn(ctx, ['local', retTmp])

  ctx.switchTo(finThrowPc)
  const errTmp = ctx.env.allocSlot()
  ctx.emit(['set', errTmp, ['local', finFrame.valSlot]])
  ctx.emit(['asyncClear', finFrame.valSlot])
  ctx.emit(['asyncThrow', ['local', errTmp]])

  for (const [proxyPc, targetPc] of jumpTargets) {
    ctx.switchTo(proxyPc)
    const loop = ctx.loops.find((l) => l.breakPc === targetPc || l.continuePc === targetPc)
    emitJump(ctx, targetPc, loop ? loop.depth : 0)
  }
}

function lowerAsyncTry(ctx: AsyncCtx, n: TryStatement) {
  const afterPc = ctx.newState()
  const hasCatch = !!n.handler
  const hasFin = !!n.finalizer
  let finFrame: FinFrame | undefined
  let finCatchPc = -1

  if (hasFin) {
    const kindSlot = ctx.env.allocSlot()
    const valSlot = ctx.env.allocSlot()
    const startPc = ctx.newState()
    finCatchPc = ctx.newState()
    finFrame = { startPc, kindSlot, valSlot, depth: ctx.fins.length + 1, jumps: new Map() }
  }

  let catchPc = -1
  let catchErrSlot = -1
  if (hasCatch) {
    catchErrSlot = ctx.env.allocSlot()
    if (finFrame) ctx.handlers.push({ pc: finCatchPc, errSlot: finFrame.valSlot })
    catchPc = ctx.newState()
    if (finFrame) ctx.handlers.pop()
  }

  // Lower try body
  if (finFrame) ctx.fins.push(finFrame)
  const tryHandler = hasCatch
    ? { pc: catchPc, errSlot: catchErrSlot }
    : finFrame
      ? { pc: finCatchPc, errSlot: finFrame.valSlot }
      : null
  if (tryHandler) ctx.handlers.push(tryHandler)
  const tryBodyPc = ctx.newState()
  ctx.emit(['asyncGoto', tryBodyPc])
  ctx.switchTo(tryBodyPc)
  lowerAsyncBlock(ctx, n.block)
  if (!ctx.isTerminated()) {
    if (finFrame) {
      ctx.emit(['set', finFrame.kindSlot, ['num', 0]])
      ctx.emit(['asyncGoto', finFrame.startPc])
    } else ctx.emit(['asyncGoto', afterPc])
  }
  if (tryHandler) ctx.handlers.pop()

  // Lower catch body
  if (n.handler) {
    const handler = n.handler
    if (finFrame) ctx.handlers.push({ pc: finCatchPc, errSlot: finFrame.valSlot })
    ctx.switchTo(catchPc)
    ctx.env.scoped(() => {
      if (handler.param) {
        ctx.env.reserve(handler.param)
        for (const s of lowerBind(ctx.env, handler.param, ['local', catchErrSlot], 'let'))
          ctx.emit(s)
      }
      ctx.emit(['asyncClear', catchErrSlot])
      lowerAsyncBlock(ctx, handler.body)
      clearScopeSlots(ctx)
    })
    if (!ctx.isTerminated()) {
      if (finFrame) {
        ctx.emit(['set', finFrame.kindSlot, ['num', 0]])
        ctx.emit(['asyncGoto', finFrame.startPc])
      } else ctx.emit(['asyncGoto', afterPc])
    }
    if (finFrame) ctx.handlers.pop()
  }

  // Lower finally body & dispatch
  if (finFrame && n.finalizer) lowerAsyncFinally(ctx, finFrame, finCatchPc, n.finalizer, afterPc)
  ctx.switchTo(afterPc)
}

function lowerAsyncSwitch(ctx: AsyncCtx, n: SwitchStatement) {
  const discSlot = ctx.env.allocSlot()
  const mark = ctx.temps.length
  ctx.emit(['set', discSlot, lowerAsyncExpr(ctx, n.discriminant)])
  ctx.clearTemps(mark)
  const afterPc = ctx.newState()
  const bodyPcs = n.cases.map(() => ctx.newState())
  let defaultPc = afterPc

  for (const [i, c] of n.cases.entries()) {
    if (!c.test) {
      defaultPc = bodyPcs[i]
      continue
    }
    const nextTestPc = ctx.newState()
    const m = ctx.temps.length
    const testVal = lowerAsyncExpr(ctx, c.test)
    ctx.emitBranch(['===', ['local', discSlot], testVal], bodyPcs[i], nextTestPc, m)
    ctx.switchTo(nextTestPc)
  }
  ctx.emit(['asyncGoto', defaultPc])

  ctx.loops.push({ breakPc: afterPc, continuePc: null, depth: ctx.fins.length })
  for (const [i, c] of n.cases.entries()) {
    for (const s of c.consequent)
      if (s.type === 'VariableDeclaration')
        ctx.env.unit.fail(s, 'wrap case declarations in a block')
    ctx.switchTo(bodyPcs[i])
    lowerAsyncSequence(ctx, c.consequent)
    if (!ctx.isTerminated())
      ctx.emit(['asyncGoto', i + 1 < bodyPcs.length ? bodyPcs[i + 1] : afterPc])
  }
  ctx.loops.pop()
  ctx.switchTo(afterPc)
  ctx.emit(['asyncClear', discSlot])
}

function lowerAsyncForOf(ctx: AsyncCtx, n: ForOfStatement) {
  if (n.await)
    return lowerForAwaitOf(ctx, n, lowerAsyncBlock, clearScopeSlots, emitReturn, emitJump)
  const labels = ctx.pendingLabels.splice(0)
  ctx.env.scoped(() => {
    const left = n.left
    if (
      left.type !== 'VariableDeclaration' ||
      !['const', 'let', 'using', 'await using'].includes(left.kind)
    )
      ctx.env.unit.fail(n, 'expected for-of with let, const or using')
    const pattern = left.declarations[0].id
    ctx.env.reserve(pattern)
    const mark = ctx.temps.length
    const src = lowerAsyncExpr(ctx, n.right)
    const iterSlot = ctx.env.allocSlot()
    const elemSlot = ctx.env.allocSlot()
    ctx.emit(['asyncIterInit', iterSlot, src])
    ctx.clearTemps(mark)
    const headPc = ctx.newState()
    const bodyPc = ctx.newState()
    const afterPc = ctx.newState()
    ctx.emit(['asyncGoto', headPc])
    ctx.switchTo(headPc)
    ctx.emit(['asyncIterNext', iterSlot, elemSlot, bodyPc, afterPc])
    ctx.switchTo(bodyPc)
    ctx.loops.push({
      breakPc: afterPc,
      continuePc: headPc,
      depth: ctx.fins.length,
      iterSlot,
      labels,
    })
    if (left.kind === 'using' || left.kind === 'await using') {
      lowerAsyncUsing(
        ctx,
        left,
        0,
        [n.body],
        (c, nodes) => lowerAsyncBlock(c, nodes[0]),
        emitReturn,
        emitJump,
        ['local', elemSlot],
      )
      ctx.emit(['asyncClear', elemSlot])
    } else {
      const bindKind = left.kind === 'const' ? 'const' : 'let'
      for (const s of lowerBind(ctx.env, pattern, ['local', elemSlot], bindKind)) ctx.emit(s)
      ctx.emit(['asyncClear', elemSlot])
      lowerAsyncBlock(ctx, n.body)
    }
    clearScopeSlots(ctx)
    if (!ctx.isTerminated()) ctx.emit(['asyncGoto', headPc])
    ctx.loops.pop()
    ctx.switchTo(afterPc)
    ctx.emit(['asyncClear', iterSlot, elemSlot])
  })
}

function lowerAsyncForIn(ctx: AsyncCtx, n: ForInStatement) {
  const labels = ctx.pendingLabels.splice(0)
  ctx.env.scoped(() => {
    const left = n.left
    if (left.type !== 'VariableDeclaration' || (left.kind !== 'const' && left.kind !== 'let'))
      ctx.env.unit.fail(n, 'expected for-in with let or const')
    const pattern = left.declarations[0].id
    ctx.env.reserve(pattern)
    const mark = ctx.temps.length
    const src: IR = ['builtin', 'forin_keys', lowerAsyncExpr(ctx, n.right)]
    const iterSlot = ctx.env.allocSlot()
    const elemSlot = ctx.env.allocSlot()
    ctx.emit(['asyncIterInit', iterSlot, src])
    ctx.clearTemps(mark)
    const headPc = ctx.newState()
    const bodyPc = ctx.newState()
    const afterPc = ctx.newState()
    ctx.emit(['asyncGoto', headPc])
    ctx.switchTo(headPc)
    ctx.emit(['asyncIterNext', iterSlot, elemSlot, bodyPc, afterPc])
    ctx.switchTo(bodyPc)
    ctx.loops.push({
      breakPc: afterPc,
      continuePc: headPc,
      depth: ctx.fins.length,
      iterSlot,
      labels,
    })
    for (const s of lowerBind(ctx.env, pattern, ['local', elemSlot], left.kind)) ctx.emit(s)
    ctx.emit(['asyncClear', elemSlot])
    lowerAsyncBlock(ctx, n.body)
    clearScopeSlots(ctx)
    if (!ctx.isTerminated()) ctx.emit(['asyncGoto', headPc])
    ctx.loops.pop()
    ctx.switchTo(afterPc)
    ctx.emit(['asyncClear', iterSlot, elemSlot])
  })
}

function lowerAsyncFor(ctx: AsyncCtx, n: ForStatement) {
  const labels = ctx.pendingLabels.splice(0)
  ctx.env.scoped(() => {
    if (n.init) {
      if (n.init.type === 'VariableDeclaration') lowerAsyncSequence(ctx, [n.init])
      else lowerAsyncEffect(ctx, n.init)
    }
    const testPc = ctx.newState()
    const bodyPc = ctx.newState()
    const updatePc = ctx.newState()
    const afterPc = ctx.newState()
    ctx.emit(['asyncGoto', testPc])
    ctx.switchTo(testPc)
    if (n.test) {
      const mark = ctx.temps.length
      const cond = lowerAsyncExpr(ctx, n.test)
      ctx.emitBranch(cond, bodyPc, afterPc, mark)
    } else ctx.emit(['asyncGoto', bodyPc])

    ctx.switchTo(bodyPc)
    ctx.loops.push({ breakPc: afterPc, continuePc: updatePc, depth: ctx.fins.length, labels })
    lowerAsyncBlock(ctx, n.body)
    if (!ctx.isTerminated()) ctx.emit(['asyncGoto', updatePc])
    ctx.loops.pop()

    ctx.switchTo(updatePc)
    for (const ref of ctx.env.current().values()) {
      if (!ref.pending && !ref.constant && ref.state.captured)
        ctx.emit(['set', ref.slot, ['array', ctx.env.load(ref)]])
    }
    if (n.update) lowerAsyncEffect(ctx, n.update)
    ctx.emit(['asyncGoto', testPc])
    ctx.switchTo(afterPc)
    clearScopeSlots(ctx)
  })
}

function clearScopeSlots(ctx: AsyncCtx) {
  const slots: number[] = []
  for (const ref of ctx.env.current().values()) {
    if (!ref.pending && ref.slot >= 0) slots.push(ref.slot)
  }
  if (slots.length && !ctx.isTerminated()) ctx.emit(['asyncClear', ...slots])
}

function lowerAsyncEffect(ctx: AsyncCtx, n: Node) {
  const mark = ctx.temps.length
  const expr = n.type === 'ParenthesizedExpression' ? n.expression : n
  if (expr.type === 'AssignmentExpression') lowerAsyncAssign(ctx, expr)
  else ctx.emit(['discard', lowerAsyncExpr(ctx, expr)])
  ctx.clearTemps(mark)
}

function lowerAsyncBlock(ctx: AsyncCtx, n: Stmt) {
  if (n.type === 'BlockStatement') {
    ctx.env.scoped(() => {
      lowerAsyncSequence(ctx, n.body)
      clearScopeSlots(ctx)
    })
  } else lowerAsyncStmt(ctx, n)
}

function lowerAsyncWhile(
  ctx: AsyncCtx,
  n: Extract<Stmt, { type: 'WhileStatement' | 'DoWhileStatement' }>,
) {
  const labels = ctx.pendingLabels.splice(0)
  const isDo = n.type === 'DoWhileStatement'
  const testPc = ctx.newState()
  const bodyPc = ctx.newState()
  const afterPc = ctx.newState()
  ctx.emit(['asyncGoto', isDo ? bodyPc : testPc])
  if (!isDo) {
    ctx.switchTo(testPc)
    const mark = ctx.temps.length
    ctx.emitBranch(lowerAsyncExpr(ctx, n.test), bodyPc, afterPc, mark)
  }
  ctx.switchTo(bodyPc)
  ctx.loops.push({ breakPc: afterPc, continuePc: testPc, depth: ctx.fins.length, labels })
  lowerAsyncBlock(ctx, n.body)
  if (!ctx.isTerminated()) ctx.emit(['asyncGoto', testPc])
  ctx.loops.pop()
  if (isDo) {
    ctx.switchTo(testPc)
    const mark = ctx.temps.length
    ctx.emitBranch(lowerAsyncExpr(ctx, n.test), bodyPc, afterPc, mark)
  }
  ctx.switchTo(afterPc)
}

function lowerAsyncStmt(ctx: AsyncCtx, n: Stmt) {
  if (ctx.isTerminated()) return
  switch (n.type) {
    case 'EmptyStatement':
      return
    case 'BlockStatement':
      return lowerAsyncBlock(ctx, n)
    case 'VariableDeclaration': {
      if (!['const', 'let'].includes(n.kind) || n.declare)
        ctx.env.unit.fail(n, 'only const and let supported')
      for (const d of n.declarations) {
        const mark = ctx.temps.length
        const val = d.init ? lowerAsyncExpr(ctx, d.init) : (['undefined'] as IR)
        for (const s of lowerBind(ctx.env, d.id, val, n.kind === 'const' ? 'const' : 'let'))
          ctx.emit(s)
        ctx.clearTemps(mark)
      }
      return
    }
    case 'ExpressionStatement':
      return lowerAsyncEffect(ctx, n.expression)
    case 'ClassDeclaration': {
      for (const s of lowerClassDeclaration(ctx.env, n)) ctx.emit(s)
      return
    }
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
      const val = n.argument ? lowerAsyncExpr(ctx, n.argument) : (['undefined'] as IR)
      const retSlot = ctx.env.allocSlot()
      ctx.emit(['set', retSlot, val])
      ctx.clearTemps(mark)
      emitReturn(ctx, ['local', retSlot])
      return
    }
    case 'ThrowStatement': {
      const mark = ctx.temps.length
      const val = lowerAsyncExpr(ctx, n.argument)
      const errSlot = ctx.env.allocSlot()
      ctx.emit(['set', errSlot, val])
      ctx.clearTemps(mark)
      ctx.emit(['asyncThrow', ['local', errSlot]])
      return
    }
    case 'IfStatement': {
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
      return lowerAsyncWhile(ctx, n)
    case 'ForStatement':
      return lowerAsyncFor(ctx, n)
    case 'ForOfStatement':
      return lowerAsyncForOf(ctx, n)
    case 'ForInStatement':
      return lowerAsyncForIn(ctx, n)
    case 'SwitchStatement':
      return lowerAsyncSwitch(ctx, n)
    case 'TryStatement':
      return lowerAsyncTry(ctx, n)
    case 'LabeledStatement':
      return lowerAsyncLabeled(ctx, n, lowerAsyncStmt, lowerAsyncBlock)
    case 'BreakStatement':
    case 'ContinueStatement': {
      const isBreak = n.type === 'BreakStatement'
      const lbl = n.label?.name
      const idx = lbl
        ? ctx.loops.findLastIndex((l) => l.labels?.includes(lbl))
        : isBreak
          ? ctx.loops.length - 1
          : ctx.loops.findLastIndex((l) => l.continuePc !== null)
      if (idx < 0)
        ctx.env.unit.fail(
          n,
          lbl ? `unknown label ${lbl}` : isBreak ? 'break outside loop' : 'continue outside loop',
        )
      const loop = ctx.loops[idx]
      const targetPc = isBreak ? loop.breakPc : loop.continuePc
      if (targetPc === null)
        ctx.env.unit.fail(n, lbl ? 'continue target must be a loop' : 'continue outside loop')
      const clear: number[] = []
      const from = isBreak ? idx : idx + 1
      for (let j = from; j < ctx.loops.length; j++) {
        const sl = ctx.loops[j].iterSlot
        if (sl !== undefined) clear.push(sl)
      }
      emitJump(ctx, targetPc, loop.depth, clear)
      return
    }
    default:
      ctx.env.unit.fail(n)
  }
}

function lowerAsyncSeqItems(ctx: AsyncCtx, nodes: Stmt[]) {
  for (let i = 0; i < nodes.length; i++) {
    const n = nodes[i]
    if (n.type === 'VariableDeclaration' && (n.kind === 'using' || n.kind === 'await using')) {
      lowerAsyncUsing(ctx, n, 0, nodes.slice(i + 1), lowerAsyncSeqItems, emitReturn, emitJump)
      return
    }
    lowerAsyncStmt(ctx, n)
  }
}

function lowerAsyncSequence(ctx: AsyncCtx, nodes: Stmt[]) {
  for (const n of nodes)
    if (n.type === 'VariableDeclaration') {
      for (const d of n.declarations) ctx.env.reserve(d.id)
    }
  lowerAsyncSeqItems(ctx, nodes)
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
  )
  for (const p of realParams) env.reserve(p)
  const initStmts: IR[] = realParams.flatMap((p, i) =>
    p.type === 'RestElement'
      ? lowerBind(env, p.argument, ['rest', i], 'let')
      : lowerBind(env, p, ['parameter', i], 'let'),
  )
  const genKind: GenKind = options.isGenerator ? (options.isAsync ? 'async_gen' : 'gen') : 'async'
  const ctx = new AsyncCtx(env, genKind, (v) => emitReturn(ctx, v))
  if (Array.isArray(body)) {
    lowerAsyncSequence(ctx, body)
    if (!ctx.isTerminated()) ctx.emit(['asyncReturn', ['undefined']])
  } else {
    const val = lowerAsyncExpr(ctx, body)
    ctx.emit(['asyncReturn', val])
  }
  env.runFixups()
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
    lowerAsyncSequence(ctx, unit.body)
  }
  if (!ctx.isTerminated()) ctx.emit(['asyncReturn', ['undefined']])
  env.runFixups()
  return [0, env.count, [], ctx.states]
}
