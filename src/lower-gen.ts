import type { ForOfStatement, Node, YieldExpression } from 'oxc-parser'
import type { IR } from './ir.ts'
import type { AsyncCtx } from './lower-async-expr.ts'
import { lowerAsyncExpr } from './lower-async-expr.ts'
import { lowerBind } from './lower-stmt.ts'
import type { Stmt } from './modules.ts'

type EmitReturnFn = (ctx: AsyncCtx, value: IR) => void
type LowerBlockFn = (ctx: AsyncCtx, n: Stmt) => void
type ClearScopeFn = (ctx: AsyncCtx) => void

function lowerYieldStar(ctx: AsyncCtx, n: YieldExpression, emitReturn: EmitReturnFn): IR {
  if (!n.argument) ctx.env.unit.fail(n, 'yield* requires an operand')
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
  if (ctx.genKind === 'async') ctx.env.unit.fail(n, 'yield requires a generator function')
  if (n.delegate) return lowerYieldStar(ctx, n, emitReturn)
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

export function lowerForAwaitOf(
  ctx: AsyncCtx,
  n: ForOfStatement,
  lowerAsyncBlock: LowerBlockFn,
  clearScopeSlots: ClearScopeFn,
) {
  if (ctx.genKind === 'gen') ctx.env.unit.fail(n, 'for await requires an async function')
  ctx.env.scoped(() => {
    const left = n.left
    if (left.type !== 'VariableDeclaration' || (left.kind !== 'const' && left.kind !== 'let'))
      ctx.env.unit.fail(n, 'expected for-await-of with let or const')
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
    ctx.loops.push({ breakPc: closePc, continuePc: headPc, depth: ctx.fins.length })
    for (const s of lowerBind(ctx.env, pattern, ['local', elemSlot], left.kind)) ctx.emit(s)
    ctx.emit(['asyncClear', elemSlot])
    lowerAsyncBlock(ctx, n.body)
    clearScopeSlots(ctx)
    if (!ctx.isTerminated()) ctx.emit(['asyncGoto', headPc])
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
  if (!node) return false
  if (node.type === 'AwaitExpression' || node.type === 'YieldExpression') return true
  if (node.type === 'ForOfStatement' && node.await) return true
  if (
    node.type === 'FunctionExpression' ||
    node.type === 'ArrowFunctionExpression' ||
    node.type === 'FunctionDeclaration' ||
    node.type === 'ClassDeclaration' ||
    node.type === 'ClassExpression'
  )
    return false
  for (const val of Object.values(node)) {
    if (!val || typeof val !== 'object') continue
    if (Array.isArray(val)) {
      for (const item of val) {
        if (item && typeof item === 'object' && 'type' in item && nodeHasSuspend(item as Node))
          return true
      }
    } else if ('type' in val && nodeHasSuspend(val as Node)) return true
  }
  return false
}
