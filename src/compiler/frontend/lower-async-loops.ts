import type { ForOfStatement, ForStatement, SwitchStatement, TryStatement } from 'oxc-parser'
import { type IR, needsCell } from '../midend/ir.ts'
import {
  type AsyncCtx,
  emitJump,
  emitReturn,
  type FinFrame,
  lowerAsyncEffect,
  lowerAsyncExpr,
} from './lower-async-expr.ts'
import { lowerAsyncUsing, lowerForAwaitOf } from './lower-gen.ts'
import { lowerBind } from './lower-stmt.ts'
import type { Stmt } from './modules.ts'

export type AsyncLoopOps = {
  lowerAsyncBlock: (ctx: AsyncCtx, n: Stmt) => void
  lowerAsyncSequence: (ctx: AsyncCtx, nodes: Stmt[]) => void
}

export function lowerAsyncFinally(
  ctx: AsyncCtx,
  finFrame: FinFrame,
  finCatchPc: number,
  finalizer: NonNullable<TryStatement['finalizer']>,
  afterPc: number,
  ops: AsyncLoopOps,
) {
  ctx.fins.pop()
  ctx.switchTo(finCatchPc)
  ctx.emit(['set', finFrame.kindSlot, ['num', 2]])
  ctx.emit(['asyncGoto', finFrame.startPc])

  ctx.switchTo(finFrame.startPc)
  ops.lowerAsyncBlock(ctx, finalizer)
  if (ctx.isTerminated()) {
    return
  }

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

export function lowerAsyncTry(ctx: AsyncCtx, n: TryStatement, ops: AsyncLoopOps) {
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
    if (finFrame) {
      ctx.handlers.push({ pc: finCatchPc, errSlot: finFrame.valSlot })
    }
    catchPc = ctx.newState()
    if (finFrame) {
      ctx.handlers.pop()
    }
  }

  // Lower try body
  if (finFrame) {
    ctx.fins.push(finFrame)
  }
  let tryHandler: { pc: number; errSlot: number } | null = null
  if (hasCatch) {
    tryHandler = { pc: catchPc, errSlot: catchErrSlot }
  } else if (finFrame) {
    tryHandler = { pc: finCatchPc, errSlot: finFrame.valSlot }
  }

  if (tryHandler) {
    ctx.handlers.push(tryHandler)
  }
  const tryBodyPc = ctx.newState()
  ctx.emit(['asyncGoto', tryBodyPc])
  ctx.switchTo(tryBodyPc)
  ops.lowerAsyncBlock(ctx, n.block)

  if (!ctx.isTerminated()) {
    if (finFrame) {
      ctx.emit(['set', finFrame.kindSlot, ['num', 0]])
      ctx.emit(['asyncGoto', finFrame.startPc])
    } else {
      ctx.emit(['asyncGoto', afterPc])
    }
  }

  if (tryHandler) {
    ctx.handlers.pop()
  }

  // Lower catch body
  if (n.handler) {
    const handler = n.handler
    if (finFrame) {
      ctx.handlers.push({ pc: finCatchPc, errSlot: finFrame.valSlot })
    }
    ctx.switchTo(catchPc)
    ctx.env.scoped(() => {
      if (handler.param) {
        ctx.env.reserve(handler.param)
        for (const s of lowerBind(ctx.env, handler.param, ['local', catchErrSlot], 'let')) {
          ctx.emit(s)
        }
      }
      ctx.emit(['asyncClear', catchErrSlot])
      ops.lowerAsyncBlock(ctx, handler.body)
      clearScopeSlots(ctx)
    })
    if (!ctx.isTerminated()) {
      if (finFrame) {
        ctx.emit(['set', finFrame.kindSlot, ['num', 0]])
        ctx.emit(['asyncGoto', finFrame.startPc])
      } else {
        ctx.emit(['asyncGoto', afterPc])
      }
    }
    if (finFrame) {
      ctx.handlers.pop()
    }
  }

  // Lower finally body & dispatch
  if (finFrame && n.finalizer) {
    lowerAsyncFinally(ctx, finFrame, finCatchPc, n.finalizer, afterPc, ops)
  }

  ctx.switchTo(afterPc)
}

export function lowerAsyncSwitch(ctx: AsyncCtx, n: SwitchStatement, ops: AsyncLoopOps) {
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
    for (const s of c.consequent) {
      if (s.type === 'VariableDeclaration' && s.kind !== 'var') {
        ctx.env.unit.fail(s, 'wrap case declarations in a block')
      }
    }
    ctx.switchTo(bodyPcs[i])
    ops.lowerAsyncSequence(ctx, c.consequent)
    if (!ctx.isTerminated()) {
      ctx.emit(['asyncGoto', i + 1 < bodyPcs.length ? bodyPcs[i + 1] : afterPc])
    }
  }

  ctx.loops.pop()
  ctx.switchTo(afterPc)
  ctx.emit(['asyncClear', discSlot])
}

export function lowerAsyncForOf(ctx: AsyncCtx, n: ForOfStatement, ops: AsyncLoopOps) {
  if (n.await) {
    return lowerForAwaitOf(ctx, n, ops.lowerAsyncBlock, clearScopeSlots, emitReturn, emitJump)
  }

  const labels = ctx.pendingLabels.splice(0)
  ctx.env.scoped(() => {
    const left = n.left

    const isDecl = left.type === 'VariableDeclaration'
    const isAssignTarget = !isDecl || left.kind === 'var'

    if (isDecl && !['const', 'let', 'using', 'await using', 'var'].includes(left.kind)) {
      ctx.env.unit.fail(n, 'expected for-of with let, const or using')
    }

    const pattern = isDecl ? left.declarations[0].id : left
    if (!isAssignTarget) {
      ctx.env.reserve(pattern)
    }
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

    if (isDecl && (left.kind === 'using' || left.kind === 'await using')) {
      lowerAsyncUsing(
        ctx,
        left,
        0,
        [n.body],
        (c, nodes) => ops.lowerAsyncBlock(c, nodes[0]),
        emitReturn,
        emitJump,
        ['local', elemSlot],
      )
      ctx.emit(['asyncClear', elemSlot])
    } else {
      if (isAssignTarget && pattern.type === 'Identifier') {
        ctx.emit(ctx.env.storeBinding(pattern, ['local', elemSlot]))
      } else {
        let bindKind: 'const' | 'let' | 'assign' = 'let'
        if (isAssignTarget) {
          bindKind = 'assign'
        } else if (isDecl && left.kind === 'const') {
          bindKind = 'const'
        }
        for (const s of lowerBind(ctx.env, pattern, ['local', elemSlot], bindKind)) {
          ctx.emit(s)
        }
      }
      ctx.emit(['asyncClear', elemSlot])
      ops.lowerAsyncBlock(ctx, n.body)
    }

    clearScopeSlots(ctx)
    if (!ctx.isTerminated()) {
      ctx.emit(['asyncGoto', headPc])
    }
    ctx.loops.pop()
    ctx.switchTo(afterPc)
    ctx.emit(['asyncClear', iterSlot, elemSlot])
  })
}

export function lowerAsyncFor(ctx: AsyncCtx, n: ForStatement, ops: AsyncLoopOps) {
  const labels = ctx.pendingLabels.splice(0)
  ctx.env.scoped(() => {
    if (n.init) {
      if (n.init.type === 'VariableDeclaration') {
        ops.lowerAsyncSequence(ctx, [n.init])
      } else {
        lowerAsyncEffect(ctx, n.init)
      }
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
    } else {
      ctx.emit(['asyncGoto', bodyPc])
    }

    ctx.switchTo(bodyPc)
    ctx.loops.push({ breakPc: afterPc, continuePc: updatePc, depth: ctx.fins.length, labels })
    ops.lowerAsyncBlock(ctx, n.body)
    if (!ctx.isTerminated()) {
      ctx.emit(['asyncGoto', updatePc])
    }
    ctx.loops.pop()

    ctx.switchTo(updatePc)

    const updateStmts = ctx.states[ctx.cur][2]
    const updateStart = updateStmts.length
    if (n.update) {
      lowerAsyncEffect(ctx, n.update)
    }

    const cloneStmts: IR[] = []
    for (const ref of ctx.env.current().values()) {
      if (!ref.pending && needsCell(ref, ctx.env.state.noArc)) {
        cloneStmts.push(['set', ref.slot, ['array', ctx.env.load(ref)]])
      }
    }
    if (cloneStmts.length) {
      updateStmts.splice(updateStart, 0, ...cloneStmts)
    }
    ctx.emit(['asyncGoto', testPc])
    ctx.switchTo(afterPc)
    clearScopeSlots(ctx)
  })
}

export function clearScopeSlots(ctx: AsyncCtx) {
  const slots: number[] = []
  for (const ref of ctx.env.current().values()) {
    if (!ref.pending && ref.slot >= 0) {
      slots.push(ref.slot)
    }
  }
  if (slots.length && !ctx.isTerminated()) {
    ctx.emit(['asyncClear', ...slots])
  }
}

export function lowerAsyncJump(
  ctx: AsyncCtx,
  n: Extract<Stmt, { type: 'BreakStatement' | 'ContinueStatement' }>,
) {
  const isBreak = n.type === 'BreakStatement'
  const lbl = n.label?.name
  let idx: number
  if (lbl) {
    idx = ctx.loops.findLastIndex((l) => l.labels?.includes(lbl))
  } else if (isBreak) {
    idx = ctx.loops.length - 1
  } else {
    idx = ctx.loops.findLastIndex((l) => l.continuePc !== null)
  }

  if (idx < 0) {
    ctx.env.unit.fail(
      n,
      lbl ? `unknown label ${lbl}` : `${isBreak ? 'break' : 'continue'} outside loop`,
    )
  }

  const loop = ctx.loops[idx]
  const targetPc = isBreak ? loop.breakPc : loop.continuePc

  if (targetPc === null) {
    ctx.env.unit.fail(n, lbl ? 'continue target must be a loop' : 'continue outside loop')
  }

  const clear: number[] = []

  for (let j = isBreak ? idx : idx + 1; j < ctx.loops.length; j++) {
    const sl = ctx.loops[j].iterSlot
    if (sl !== undefined) {
      clear.push(sl)
    }
  }

  emitJump(ctx, targetPc, loop.depth, clear)
}
