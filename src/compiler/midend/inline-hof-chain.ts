import { cloneIR, localOf } from './inline-helpers.ts'
import type { GuardedCallback, GuardedHofCtx } from './inline-hof-fast.ts'
import { type Compiled, type IR, isIR, words } from './ir.ts'

const CHAIN_STAGE_OPS = words('filter map')
const CHAIN_TERM_OPS = words('reduce forEach some every find')
const MAX_CHAIN_STAGES = 6

export type ChainHelpers = {
  readonly maxSlots: number
  readonly extractCaptures: (cb: IR) => IR[] | null
  readonly analyzeCallback: (
    fn: Compiled,
    id: number,
    captures: readonly IR[],
    recvLocal: number,
    maxArity: number,
  ) => GuardedCallback | null
  readonly substIR: (
    ir: IR,
    paramMap: readonly IR[],
    paramAliases: ReadonlyMap<number, number>,
    slotMap: ReadonlyMap<number, number>,
    envMap: readonly IR[],
  ) => IR
}

type RawStage = {
  readonly opName: string
  readonly cb: IR
}

type AnalyzedStage = {
  readonly opName: string
  readonly cb: IR
  readonly captures: readonly IR[]
  readonly info: GuardedCallback
}

function collectChain(recv: IR): { base: IR; stages: RawStage[] } | null {
  const stages: RawStage[] = []
  let cur: IR = recv

  while (
    cur[0] === 'method' &&
    typeof cur[1] === 'string' &&
    CHAIN_STAGE_OPS.has(cur[1]) &&
    cur.length === 4 &&
    isIR(cur[2]) &&
    isIR(cur[3])
  ) {
    if (stages.length >= MAX_CHAIN_STAGES) {
      return null
    }
    stages.push({ opName: cur[1], cb: cur[3] })
    cur = cur[2]
  }

  if (stages.length === 0) {
    return null
  }

  stages.reverse()
  return { base: cur, stages }
}

function resolveClosure(
  cb: IR,
  ctx: GuardedHofCtx,
  helpers: ChainHelpers,
  recvLocal: number,
  maxArity: number,
): { captures: readonly IR[]; info: GuardedCallback } | null {
  if (cb[0] !== 'closure' || cb.length < 3) {
    return null
  }

  const fnId = cb[1]
  if (
    typeof fnId !== 'number' ||
    fnId < 1 ||
    fnId >= ctx.functions.length ||
    ctx.cyclic.has(fnId)
  ) {
    return null
  }

  const captures = helpers.extractCaptures(cb)
  if (!captures) {
    return null
  }

  const info = helpers.analyzeCallback(ctx.functions[fnId], fnId, captures, recvLocal, maxArity)
  return info ? { captures, info } : null
}

function allocSlotMap(ctx: GuardedHofCtx, info: GuardedCallback): Map<number, number> {
  const map = new Map<number, number>()
  for (let s = 0; s < info.slots; s++) {
    if (!info.paramAliases.has(s)) {
      map.set(s, ctx.fn[1]++)
    }
  }
  return map
}

export function expandGuardedHofChain(
  ir: IR,
  ctx: GuardedHofCtx,
  helpers: ChainHelpers,
): { preStmts: IR[]; retExpr: IR } | null {
  if (ctx.flags.hasProxy || ir[0] !== 'method' || typeof ir[1] !== 'string') {
    return null
  }

  const termOp = ir[1]
  const isReduce = termOp === 'reduce'

  if (!CHAIN_TERM_OPS.has(termOp) || ir.length !== (isReduce ? 5 : 4)) {
    return null
  }

  if (ctx.mutatedHofProps.has(termOp) || !isIR(ir[2]) || !isIR(ir[3])) {
    return null
  }

  const collected = collectChain(ir[2])
  if (!collected) {
    return null
  }

  const { base, stages: rawStages } = collected

  for (const s of rawStages) {
    if (ctx.mutatedHofProps.has(s.opName)) {
      return null
    }
  }

  let initArg: IR | null = null
  if (isReduce) {
    if (!isIR(ir[4])) {
      return null
    }
    initArg = ir[4]
  }

  const recvLocal = localOf(base)
  const stages: AnalyzedStage[] = []
  let seenFilter = false
  let totalNodes = 0
  let neededSlots = termOp === 'find' ? 6 : 5

  for (const raw of rawStages) {
    const resolved = resolveClosure(raw.cb, ctx, helpers, recvLocal, 2)
    if (!resolved || (seenFilter && resolved.info.arity >= 2)) {
      return null
    }
    if (raw.opName === 'filter') {
      seenFilter = true
    } else {
      neededSlots += 1
    }
    totalNodes += resolved.info.nodeCount
    neededSlots += resolved.info.slots
    stages.push({
      opName: raw.opName,
      cb: raw.cb,
      captures: resolved.captures,
      info: resolved.info,
    })
  }

  const termCb = ir[3]
  const termResolved = resolveClosure(termCb, ctx, helpers, recvLocal, isReduce ? 3 : 2)
  if (!termResolved) {
    return null
  }

  const termUsesIdx = isReduce ? termResolved.info.arity >= 3 : termResolved.info.arity >= 2
  if (seenFilter && termUsesIdx) {
    return null
  }

  totalNodes += termResolved.info.nodeCount
  neededSlots += termResolved.info.slots

  if (
    ctx.addedNodes + totalNodes > ctx.maxNodeGrowth ||
    ctx.fn[1] + neededSlots > helpers.maxSlots
  ) {
    return null
  }

  return buildChainLoop({
    base,
    stages,
    termOp,
    termCb,
    termResolved,
    initArg,
    totalNodes,
    ctx,
    helpers,
  })
}

type BuildChainInput = {
  readonly base: IR
  readonly stages: readonly AnalyzedStage[]
  readonly termOp: string
  readonly termCb: IR
  readonly termResolved: { captures: readonly IR[]; info: GuardedCallback }
  readonly initArg: IR | null
  readonly totalNodes: number
  readonly ctx: GuardedHofCtx
  readonly helpers: ChainHelpers
}

const PURE_NUM_OPS = words('+ - * / % & | ^ << >> >>> neg pos ~')
const PURE_CMP_OPS = words('< <= > >= === !== == !=')

function isNumLitIR(ir: IR): boolean {
  if (ir[0] === 'num' && typeof ir[1] === 'number') {
    return true
  }
  return ir[0] === 'neg' && ir.length === 2 && isIR(ir[1]) && isNumLitIR(ir[1])
}

function isPureNumExpr(ir: IR, allowCmp: boolean): boolean {
  const op = ir[0]
  if (op === 'num' || op === 'parameter' || op === 'local') {
    return true
  }
  if (PURE_NUM_OPS.has(op) || (allowCmp && PURE_CMP_OPS.has(op))) {
    for (let i = 1; i < ir.length; i++) {
      if (isIR(ir[i]) && !isPureNumExpr(ir[i] as IR, allowCmp)) {
        return false
      }
    }
    return true
  }
  return false
}

function isNumericReduceChain(
  stages: readonly AnalyzedStage[],
  termInfo: GuardedCallback,
  initArg: IR | null,
  hasBigInt: boolean,
): boolean {
  if (hasBigInt || !initArg || !isNumLitIR(initArg) || termInfo.bodyStmts.length > 0) {
    return false
  }
  if (!isPureNumExpr(termInfo.retExpr, false)) {
    return false
  }
  for (const st of stages) {
    if (st.info.bodyStmts.length > 0) {
      return false
    }
    if (!isPureNumExpr(st.info.retExpr, st.opName === 'filter')) {
      return false
    }
  }
  return true
}

interface ChainPlan {
  opName: string
  cbStmts: IR[]
  cbRet: IR
  outSlot: number
}

function planChainStages(
  input: BuildChainInput,
  fastBody: IR[],
  idxSlot: number,
  initValExpr: IR,
  unboxNum: boolean,
): { plans: ChainPlan[]; curValExpr: IR } {
  const { stages, ctx, helpers } = input
  const plans: ChainPlan[] = []
  let curValExpr: IR = initValExpr
  for (const s of stages) {
    const slotMap = allocSlotMap(ctx, s.info)
    const fullParams: IR[] = [cloneIR(curValExpr), ['local', idxSlot]]
    const paramMap = fullParams.slice(0, s.info.arity)
    const cbStmts = s.info.bodyStmts.map((st) =>
      helpers.substIR(st, paramMap, s.info.paramAliases, slotMap, s.captures),
    )
    const cbRet = helpers.substIR(
      s.info.retExpr,
      paramMap,
      s.info.paramAliases,
      slotMap,
      s.captures,
    )
    let outSlot = -1
    if (s.opName === 'map') {
      outSlot = ctx.fn[1]++
      fastBody.push(['init', outSlot, unboxNum ? ['num', 0] : ['undefined']])
      curValExpr = ['local', outSlot]
    }
    plans.push({ opName: s.opName, cbStmts, cbRet, outSlot })
  }
  return { plans, curValExpr }
}

function buildChainInner(
  input: BuildChainInput,
  plans: ChainPlan[],
  curValExpr: IR,
  slots: { resSlot: number; resNumSlot: number; idxSlot: number; foundSlot: number },
  unboxNum: boolean,
): IR {
  const { termOp, termResolved, ctx, helpers } = input
  const isReduce = termOp === 'reduce'
  const isFind = termOp === 'find'
  const termSlotMap = allocSlotMap(ctx, termResolved.info)
  const accRef: IR = unboxNum ? ['local', slots.resNumSlot] : ['local', slots.resSlot]
  const termFullParams: IR[] = isReduce
    ? [accRef, cloneIR(curValExpr), ['local', slots.idxSlot]]
    : [cloneIR(curValExpr), ['local', slots.idxSlot]]
  const termParamMap = termFullParams.slice(0, termResolved.info.arity)
  const termStmts = termResolved.info.bodyStmts.map((st) =>
    helpers.substIR(
      st,
      termParamMap,
      termResolved.info.paramAliases,
      termSlotMap,
      termResolved.captures,
    ),
  )
  const termRet = helpers.substIR(
    termResolved.info.retExpr,
    termParamMap,
    termResolved.info.paramAliases,
    termSlotMap,
    termResolved.captures,
  )
  let inner: IR
  if (isReduce) {
    inner = ['block', ...termStmts, ['set', unboxNum ? slots.resNumSlot : slots.resSlot, termRet]]
  } else if (termOp === 'forEach') {
    inner = ['block', ...termStmts, ['discard', termRet]]
  } else if (isFind) {
    inner = [
      'block',
      ...termStmts,
      [
        'if',
        termRet,
        [
          'block',
          ['set', slots.foundSlot, ['bool', true]],
          ['set', slots.resSlot, cloneIR(curValExpr)],
        ],
      ],
    ]
  } else {
    inner = ['block', ...termStmts, ['set', slots.resSlot, ['!', ['!', termRet]]]]
  }
  for (let i = plans.length - 1; i >= 0; i--) {
    const plan = plans[i]
    inner =
      plan.opName === 'filter'
        ? ['block', ...plan.cbStmts, ['if', plan.cbRet, inner]]
        : ['block', ...plan.cbStmts, ['set', plan.outSlot, plan.cbRet], inner]
  }
  return inner
}

function buildChainLoop(input: BuildChainInput): { preStmts: IR[]; retExpr: IR } {
  const { base, stages, termOp, termCb, termResolved, initArg, totalNodes, ctx, helpers } = input
  const isReduce = termOp === 'reduce'
  const isFind = termOp === 'find'
  const isSome = termOp === 'some'
  const isEvery = termOp === 'every'
  const recvSlot = ctx.fn[1]++
  const resSlot = ctx.fn[1]++
  const lenSlot = ctx.fn[1]++
  const idxSlot = ctx.fn[1]++
  const elemSlot = ctx.fn[1]++
  const foundSlot = isFind ? ctx.fn[1]++ : -1
  const unboxNum =
    isReduce &&
    isNumericReduceChain(stages, termResolved.info, initArg, ctx.flags.hasBigInt) &&
    ctx.fn[1] + 4 <= helpers.maxSlots
  const elemNumSlot = unboxNum ? ctx.fn[1]++ : -1
  const resNumSlot = unboxNum ? ctx.fn[1]++ : -1
  const okSlot = unboxNum ? ctx.fn[1]++ : -1
  const fastBody: IR[] = [
    ['init', lenSlot, ['|', ['get', ['local', recvSlot], ['str', 'length']], ['num', 0]]],
    ['init', idxSlot, ['num', 0]],
    ['init', elemSlot, ['undefined']],
  ]
  if (unboxNum && initArg) {
    fastBody.push(
      ['init', elemNumSlot, ['num', 0]],
      ['init', resNumSlot, cloneIR(initArg)],
      ['init', okSlot, ['bool', true]],
    )
  } else if (isFind) {
    fastBody.push(['init', foundSlot, ['bool', false]])
  }
  const initValExpr: IR = unboxNum ? ['local', elemNumSlot] : ['local', elemSlot]
  const { plans, curValExpr } = planChainStages(input, fastBody, idxSlot, initValExpr, unboxNum)
  const inner = buildChainInner(
    input,
    plans,
    curValExpr,
    { resSlot, resNumSlot, idxSlot, foundSlot },
    unboxNum,
  )
  const fullCond: IR = ['<', ['local', idxSlot], ['local', lenSlot]]
  let loopCond: IR = fullCond
  if (isFind) {
    loopCond = ['lazy', '&&', fullCond, ['!', ['local', foundSlot]]]
  } else if (isSome) {
    loopCond = ['lazy', '&&', fullCond, ['!', ['local', resSlot]]]
  } else if (isEvery) {
    loopCond = ['lazy', '&&', fullCond, ['local', resSlot]]
  }
  const loopUpdate: IR = ['set', idxSlot, ['|', ['+', ['local', idxSlot], ['num', 1]], ['num', 0]]]
  const elemLoad: IR = ['set', elemSlot, ['get', ['local', recvSlot], ['local', idxSlot]]]
  const bodyStep: IR = unboxNum
    ? [
        'if',
        ['===', ['typeof', ['local', elemSlot]], ['str', 'number']],
        ['block', ['set', elemNumSlot, ['pos', ['local', elemSlot]]], inner],
        ['block', ['set', okSlot, ['bool', false]], ['stop', 0]],
      ]
    : inner
  fastBody.push(
    ['while', loopCond, ['block', elemLoad, bodyStep], loopUpdate],
    ['set', elemSlot, ['undefined']],
  )
  for (const plan of plans) {
    if (plan.outSlot >= 0 && !unboxNum) {
      fastBody.push(['set', plan.outSlot, ['undefined']])
    }
  }
  let slowExpr: IR = ['local', recvSlot]
  for (const s of stages) {
    slowExpr = ['method', s.opName, slowExpr, cloneIR(s.cb)]
  }
  const slowStmt: IR = isReduce
    ? ['set', resSlot, ['method', termOp, slowExpr, cloneIR(termCb), ['local', resSlot]]]
    : ['set', resSlot, ['method', termOp, slowExpr, cloneIR(termCb)]]
  if (unboxNum) {
    fastBody.push([
      'if',
      ['local', okSlot],
      ['block', ['set', resSlot, ['local', resNumSlot]]],
      ['block', slowStmt],
    ])
  }
  let initRes: IR
  if (isReduce && initArg) {
    initRes = initArg
  } else if (isFind || termOp === 'forEach') {
    initRes = ['undefined']
  } else {
    initRes = ['bool', isEvery]
  }
  ctx.addedNodes += totalNodes
  return {
    preStmts: [
      ['init', recvSlot, base],
      ['init', resSlot, initRes],
      ['if', ['isArray', ['local', recvSlot]], ['block', ...fastBody], ['block', slowStmt]],
      ['set', recvSlot, ['undefined']],
    ],
    retExpr: ['local', resSlot],
  }
}
