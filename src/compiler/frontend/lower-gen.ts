import type { ForOfStatement, Node, VariableDeclaration, YieldExpression } from 'oxc-parser'
import type { IR } from '../midend/ir.ts'
import type { AsyncCtx, FinFrame } from './lower-async-expr.ts'
import { lowerAsyncExpr } from './lower-async-expr.ts'
import { lowerBind } from './lower-stmt.ts'
import type { Stmt } from './modules.ts'

type EmitReturnFn = (ctx: AsyncCtx, value: IR) => void

type EmitJumpFn = (ctx: AsyncCtx, targetPc: number, depth: number, clearSlots?: number[]) => void

type LowerBlockFn = (ctx: AsyncCtx, n: Stmt) => void

type ClearScopeFn = (ctx: AsyncCtx) => void

type LowerSeqFn = (ctx: AsyncCtx, nodes: Stmt[]) => void

function lowerYieldStar(ctx: AsyncCtx, n: YieldExpression, emitReturn: EmitReturnFn): IR {
  if (!n.argument) {
    ctx.env.unit.fail(n, 'yield* requires an operand')
  }
  const isAsync = ctx.genKind === 'async_gen'
  const src = lowerAsyncExpr(ctx, n.argument)
  const iterSlot = ctx.env.allocSlot()
  const modeSlot = ctx.env.allocSlot()
  const inValSlot = ctx.env.allocSlot()
  const outValSlot = ctx.env.allocSlot()
  ctx.emit([isAsync ? 'asyncForAwaitInit' : 'genDelInit', iterSlot, src])
  ctx.emit(['set', modeSlot, ['num', 0]])
  ctx.emit(['set', inValSlot, ['undefined']])
  const loopPc = ctx.newState()
  const yieldPc = ctx.newState()
  const resumePc = ctx.newState()
  const donePc = ctx.newState()
  const retPc = ctx.newState()
  const afterPc = ctx.newState()
  ctx.emit(['asyncGoto', loopPc])
  ctx.switchTo(loopPc)

  if (isAsync) {
    const stepPc = ctx.newState()
    ctx.emit(['asyncForAwaitNext', iterSlot, ['local', modeSlot], ['local', inValSlot], stepPc])
    ctx.switchTo(stepPc)
    ctx.emit(['asyncForAwaitStep', outValSlot, yieldPc, donePc])
  } else {
    ctx.emit(['genDelStep', iterSlot, modeSlot, inValSlot, outValSlot, yieldPc, donePc])
  }

  ctx.switchTo(yieldPc)
  ctx.emit(['genYield', ['local', outValSlot], resumePc])
  ctx.switchTo(resumePc)
  ctx.emit(['genResumeRaw', inValSlot, modeSlot])
  ctx.emit(['asyncGoto', loopPc])
  ctx.switchTo(donePc)
  ctx.emit(['asyncClear', iterSlot, inValSlot])
  ctx.emit(['asyncBranch', ['===', ['local', modeSlot], ['num', 1]], retPc, afterPc])
  ctx.switchTo(retPc)
  ctx.emit(['asyncClear', modeSlot])
  emitReturn(ctx, ['local', outValSlot])
  ctx.switchTo(afterPc)
  ctx.emit(['asyncClear', modeSlot])
  ctx.temps.push(outValSlot)

  return ['local', outValSlot]
}

export function lowerYieldExpr(ctx: AsyncCtx, n: YieldExpression, emitReturn: EmitReturnFn): IR {
  if (ctx.genKind === 'async') {
    ctx.env.unit.fail(n, 'yield requires a generator function')
  }

  if (n.delegate) {
    return lowerYieldStar(ctx, n, emitReturn)
  }

  let val: IR = n.argument ? lowerAsyncExpr(ctx, n.argument) : ['undefined']

  if (ctx.genKind === 'async_gen') {
    const awaitedSlot = ctx.allocTemp()
    const afterAwaitPc = ctx.newState()
    ctx.emit(['asyncAwait', val, afterAwaitPc])
    ctx.switchTo(afterAwaitPc)
    ctx.emit(['asyncResume', awaitedSlot])
    val = ['local', awaitedSlot]
  }

  const dst = ctx.allocTemp()
  const resumePc = ctx.newState()
  ctx.emit(['genYield', val, resumePc])
  ctx.switchTo(resumePc)

  if (ctx.fins.length > 0) {
    const retPc = ctx.newState()
    const contPc = ctx.newState()
    ctx.emit(['genResume', dst, retPc])
    ctx.emit(['asyncGoto', contPc])
    ctx.switchTo(retPc)
    emitReturn(ctx, ['local', dst])
    ctx.switchTo(contPc)
  } else {
    ctx.emit(['genResume', dst, -1])
  }

  return ['local', dst]
}

function emitUsingFinDispatch(
  ctx: AsyncCtx,
  finFrame: FinFrame,
  afterPc: number,
  emitReturn: EmitReturnFn,
  emitJump: EmitJumpFn,
) {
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

export function lowerAsyncUsing(
  ctx: AsyncCtx,
  decl: VariableDeclaration,
  idx: number,
  rest: Stmt[],
  lowerSeq: LowerSeqFn,
  emitReturn: EmitReturnFn,
  emitJump: EmitJumpFn,
  initOverride?: IR,
) {
  const isAsync = decl.kind === 'await using'

  if (isAsync && ctx.genKind === 'gen') {
    ctx.env.unit.fail(decl, 'await using requires an async function')
  }

  if (idx >= decl.declarations.length) {
    return lowerSeq(ctx, rest)
  }

  const d = decl.declarations[idx]

  if (d.id.type !== 'Identifier' || (!d.init && !initOverride)) {
    ctx.env.unit.fail(d, 'using requires an identifier with initializer')
  }

  const mark = ctx.temps.length
  const rawInit = initOverride ?? lowerAsyncExpr(ctx, d.init)
  const checked: IR = ['builtin', 'dispose_check', rawInit, ['bool', isAsync]]
  const dispSlot = ctx.env.allocSlot()
  ctx.emit(['set', dispSlot, checked])

  for (const s of lowerBind(ctx.env, d.id, ['local', dispSlot], 'const')) {
    ctx.emit(s)
  }

  ctx.clearTemps(mark)

  const afterPc = ctx.newState()
  const kindSlot = ctx.env.allocSlot()
  const valSlot = ctx.env.allocSlot()
  const startPc = ctx.newState()
  const finCatchPc = ctx.newState()
  const finFrame: FinFrame = {
    startPc,
    kindSlot,
    valSlot,
    depth: ctx.fins.length + 1,
    jumps: new Map(),
  }
  ctx.fins.push(finFrame)
  ctx.handlers.push({ pc: finCatchPc, errSlot: valSlot })
  const bodyPc = ctx.newState()
  ctx.emit(['asyncGoto', bodyPc])
  ctx.switchTo(bodyPc)
  lowerAsyncUsing(ctx, decl, idx + 1, rest, lowerSeq, emitReturn, emitJump)

  if (!ctx.isTerminated()) {
    ctx.emit(['set', kindSlot, ['num', 0]])
    ctx.emit(['asyncGoto', startPc])
  }

  ctx.handlers.pop()
  ctx.fins.pop()

  ctx.switchTo(finCatchPc)
  ctx.emit(['set', kindSlot, ['num', 2]])
  ctx.emit(['asyncGoto', startPc])

  ctx.switchTo(startPc)
  const dispErrSlot = ctx.env.allocSlot()
  const dispErrPc = ctx.newState()
  const dispDonePc = ctx.newState()
  ctx.handlers.push({ pc: dispErrPc, errSlot: dispErrSlot })
  const callPc = ctx.newState()
  ctx.emit(['asyncGoto', callPc])
  ctx.switchTo(callPc)

  if (isAsync) {
    const resumePc = ctx.newState()
    const tmp = ctx.env.allocSlot()
    ctx.emit(['asyncAwait', ['builtin', 'dispose_async', ['local', dispSlot]], resumePc])
    ctx.switchTo(resumePc)
    ctx.emit(['asyncResume', tmp])
    ctx.emit(['asyncClear', tmp])
  } else {
    ctx.emit(['discard', ['builtin', 'dispose_sync', ['local', dispSlot]]])
  }

  ctx.emit(['asyncGoto', dispDonePc])
  ctx.handlers.pop()

  ctx.switchTo(dispErrPc)
  ctx.emit(['asyncClear', dispSlot])
  const supPc = ctx.newState()
  const plainErrPc = ctx.newState()
  ctx.emit(['asyncBranch', ['===', ['local', kindSlot], ['num', 2]], supPc, plainErrPc])
  ctx.switchTo(supPc)
  const supSlot = ctx.env.allocSlot()
  ctx.emit([
    'set',
    supSlot,
    ['builtin', 'dispose_suppressed', ['local', dispErrSlot], ['local', valSlot]],
  ])
  ctx.emit(['asyncClear', dispErrSlot, valSlot, kindSlot])
  ctx.emit(['asyncThrow', ['local', supSlot]])
  ctx.switchTo(plainErrPc)
  ctx.emit(['asyncClear', valSlot, kindSlot])
  ctx.emit(['asyncThrow', ['local', dispErrSlot]])

  ctx.switchTo(dispDonePc)
  ctx.emit(['asyncClear', dispSlot])
  emitUsingFinDispatch(ctx, finFrame, afterPc, emitReturn, emitJump)
  ctx.switchTo(afterPc)
}

export function lowerAsyncLabeled(
  ctx: AsyncCtx,
  n: Extract<Stmt, { type: 'LabeledStatement' }>,
  lowerStmt: LowerBlockFn,
  lowerBlock: LowerBlockFn,
) {
  const name = n.label.name

  if (ctx.activeLabels.some((l) => l.name === name)) {
    ctx.env.unit.fail(n, `duplicate label ${name}`)
  }

  let cur: Stmt = n.body

  while (cur.type === 'LabeledStatement') {
    cur = cur.body
  }

  const isLoop =
    cur.type === 'WhileStatement' ||
    cur.type === 'DoWhileStatement' ||
    cur.type === 'ForStatement' ||
    cur.type === 'ForOfStatement' ||
    cur.type === 'ForInStatement'
  ctx.activeLabels.push({ name, isLoop })

  if (isLoop) {
    ctx.pendingLabels.push(name)
    lowerStmt(ctx, n.body)
    ctx.activeLabels.pop()
    return
  }

  const afterPc = ctx.newState()
  ctx.loops.push({ breakPc: afterPc, continuePc: null, depth: ctx.fins.length, labels: [name] })
  lowerBlock(ctx, n.body)
  if (!ctx.isTerminated()) {
    ctx.emit(['asyncGoto', afterPc])
  }
  ctx.loops.pop()
  ctx.activeLabels.pop()
  ctx.switchTo(afterPc)
}

export function lowerForAwaitOf(
  ctx: AsyncCtx,
  n: ForOfStatement,
  lowerAsyncBlock: LowerBlockFn,
  clearScopeSlots: ClearScopeFn,
  emitReturn: EmitReturnFn,
  emitJump: EmitJumpFn,
) {
  if (ctx.genKind === 'gen') {
    ctx.env.unit.fail(n, 'for await requires an async function')
  }

  const labels = ctx.pendingLabels.splice(0)
  ctx.env.scoped(() => {
    const left = n.left

    if (
      left.type !== 'VariableDeclaration' ||
      !['const', 'let', 'using', 'await using'].includes(left.kind)
    ) {
      ctx.env.unit.fail(n, 'expected for-await-of with let, const or using')
    }

    const pattern = left.declarations[0].id
    ctx.env.reserve(pattern)
    const mark = ctx.temps.length
    const src = lowerAsyncExpr(ctx, n.right)
    const iterSlot = ctx.env.allocSlot()
    const elemSlot = ctx.env.allocSlot()
    ctx.emit(['asyncForAwaitInit', iterSlot, src])
    ctx.clearTemps(mark)
    const headPc = ctx.newState()
    const stepPc = ctx.newState()
    const bodyPc = ctx.newState()
    const closePc = ctx.newState()
    const afterClosePc = ctx.newState()
    const afterPc = ctx.newState()
    ctx.emit(['asyncGoto', headPc])
    ctx.switchTo(headPc)
    ctx.emit(['asyncForAwaitNext', iterSlot, ['num', 0], ['undefined'], stepPc])
    ctx.switchTo(stepPc)
    ctx.emit(['asyncForAwaitStep', elemSlot, bodyPc, afterPc])
    ctx.switchTo(bodyPc)
    ctx.loops.push({ breakPc: closePc, continuePc: headPc, depth: ctx.fins.length, labels })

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
      for (const s of lowerBind(ctx.env, pattern, ['local', elemSlot], bindKind)) {
        ctx.emit(s)
      }
      ctx.emit(['asyncClear', elemSlot])
      lowerAsyncBlock(ctx, n.body)
    }

    clearScopeSlots(ctx)
    if (!ctx.isTerminated()) {
      ctx.emit(['asyncGoto', headPc])
    }
    ctx.loops.pop()
    ctx.switchTo(closePc)
    ctx.emit(['asyncForAwaitNext', iterSlot, ['num', 1], ['undefined'], afterClosePc])
    ctx.switchTo(afterClosePc)
    const discardSlot = ctx.env.allocSlot()
    ctx.emit(['asyncResume', discardSlot])
    ctx.emit(['asyncClear', discardSlot])
    ctx.emit(['asyncGoto', afterPc])
    ctx.switchTo(afterPc)
    ctx.emit(['asyncClear', iterSlot, elemSlot])
  })
}

export function nodeHasSuspend(node: Node | null | undefined): boolean {
  if (!node) {
    return false
  }
  if (node.type === 'AwaitExpression' || node.type === 'YieldExpression') {
    return true
  }

  if (node.type === 'ForOfStatement' && node.await) {
    return true
  }

  if (node.type === 'VariableDeclaration' && node.kind === 'await using') {
    return true
  }

  if (node.type === 'ClassExpression' || node.type === 'ClassDeclaration') {
    return nodeHasSuspend(node.superClass)
  }

  if (
    node.type === 'FunctionExpression' ||
    node.type === 'ArrowFunctionExpression' ||
    node.type === 'FunctionDeclaration'
  ) {
    return false
  }

  for (const val of Object.values(node)) {
    if (!val || typeof val !== 'object') {
      continue
    }
    if (Array.isArray(val)) {
      for (const item of val) {
        if (item && typeof item === 'object' && 'type' in item && nodeHasSuspend(item as Node)) {
          return true
        }
      }
    } else if ('type' in val && nodeHasSuspend(val as Node)) {
      return true
    }
  }

  return false
}
