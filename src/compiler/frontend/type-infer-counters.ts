import { arithBinaryOps, type Compiled, type IR, isIR, loopCoreEnd } from '../midend/ir.ts'
import { inferSlotExpr, type SlotCtx } from './type-infer-ops.ts'

export type FnSlots = {
  num: number[]
  bool: number[]
  prim: number[]
  str: number[]
  arr: number[]
  numArr: number[]
}

export function promoteNumArrReads(
  body: readonly IR[],
  res: FnSlots,
  ctx: SlotCtx,
  arity: number,
): void {
  const numSet = new Set(res.num),
    naSet = new Set(res.numArr),
    cands = new Set<number>()

  const isGet = (n: IR) =>
    n[0] === 'get' && isIR(n[1]) && n[1][0] === 'local' && naSet.has(n[1][1] as number)

  const walk = (n: IR, safe: boolean, init: boolean): void => {
    const op = n[0]
    if (
      init &&
      (op === 'init' || op === 'set') &&
      typeof n[1] === 'number' &&
      n[1] >= arity &&
      isIR(n[2]) &&
      !numSet.has(n[1]) &&
      !ctx.f.hard[n[1]] &&
      !ctx.f.prim[n[1]] &&
      isGet(n[2])
    ) {
      cands.add(n[1])
    }

    if (!init && op === 'local' && !safe) {
      cands.delete(n[1] as number)
    }

    if (!init && (op === 'init' || op === 'set') && isIR(n[2])) {
      if (
        typeof n[1] === 'number' &&
        cands.has(n[1]) &&
        !isGet(n[2]) &&
        inferSlotExpr(n[2], ctx) !== 'num'
      ) {
        cands.delete(n[1])
      }
      walk(n[2], numSet.has(n[1] as number) || cands.has(n[1] as number), false)
      return
    }

    if (
      !init &&
      op === 'write' &&
      isIR(n[1]) &&
      n[1][0] === 'local' &&
      naSet.has(n[1][1] as number)
    ) {
      if (isIR(n[2])) {
        walk(n[2], true, false)
      }
      if (isIR(n[3])) {
        walk(n[3], true, false)
      }
      return
    }

    const cs =
      arithBinaryOps.has(op) ||
      op === '+' ||
      op === 'neg' ||
      op === 'pos' ||
      op === '~' ||
      op === '<' ||
      op === '<=' ||
      op === '>' ||
      op === '>=' ||
      op === 'math'
    for (let i = 1; i < n.length; i++) {
      if (isIR(n[i])) {
        walk(n[i] as IR, cs, init)
      }
    }
  }

  for (const st of body) {
    walk(st, false, true)
  }

  if (cands.size === 0) {
    return
  }
  for (const st of body) {
    walk(st, false, false)
  }
  if (cands.size > 0) {
    res.num = [...res.num, ...cands].sort((a, b) => a - b)
  }
}

export function promoteCounters(
  fn: Compiled,
  numSlots: readonly number[],
  res: { i32: number[]; u32: number[]; bit32: number[] },
): void {
  if (fn.length !== 3 || fn[1] <= 0) {
    return
  }
  const [, slots, body] = fn
  const numSet = new Set(numSlots)
  const i32Set = new Set(res.i32)
  const inits = new Array<number>(slots).fill(0)
  const sets = new Array<number>(slots).fill(0)
  const steps = new Array<number>(slots).fill(0)
  const initOk = new Array<boolean>(slots).fill(false)
  const bounds: Array<number[]> = Array.from({ length: slots }, () => [])

  const isLit = (n: unknown) =>
    isIR(n) &&
    n[0] === 'num' &&
    typeof n[1] === 'number' &&
    Number.isInteger(n[1]) &&
    n[1] >= 0 &&
    n[1] <= 0x7fffffff

  const isInc = (n: unknown, sl: number): boolean => {
    if (!isIR(n)) {
      return false
    }
    if (n[0] === 'block') {
      return n.length >= 2 && isInc(n[n.length - 1], sl)
    }
    return (
      n[0] === 'discard' &&
      n.length === 2 &&
      isIR(n[1]) &&
      n[1][0] === 'stepLocal' &&
      n[1][1] === sl &&
      n[1][2] === true
    )
  }

  const walk = (ir: IR): void => {
    const [op, sl] = ir
    if (typeof sl === 'number' && sl >= 0 && sl < slots) {
      if (op === 'init') {
        inits[sl]++
        initOk[sl] = isLit(ir[2])
      } else if (op === 'set') {
        sets[sl]++
      } else if (op === 'stepLocal') {
        steps[sl]++
      }
    }
    if (
      op === 'while' &&
      isIR(ir[1]) &&
      ir[1][0] === '<' &&
      ir[1].length === 3 &&
      isIR(ir[1][1]) &&
      ir[1][1][0] === 'local' &&
      typeof ir[1][1][1] === 'number'
    ) {
      const ls = ir[1][1][1]
      const end = loopCoreEnd(ir)
      const rhs = ir[1][2]
      if (ls >= 0 && ls < slots && (end === 4 ? isInc(ir[3], ls) : end === 3 && isInc(ir[2], ls))) {
        if (isLit(rhs)) {
          bounds[ls].push(-1)
        } else if (isIR(rhs) && rhs[0] === 'local' && typeof rhs[1] === 'number') {
          bounds[ls].push(rhs[1])
        }
      }
    }
    for (let i = 1; i < ir.length; i++) {
      if (isIR(ir[i])) {
        walk(ir[i] as IR)
      }
    }
  }

  for (const st of body) {
    walk(st)
  }

  for (let p = 0; p < 4; p++) {
    let added = false
    for (let sl = 0; sl < slots; sl++) {
      if (
        i32Set.has(sl) ||
        !numSet.has(sl) ||
        inits[sl] !== 1 ||
        !initOk[sl] ||
        sets[sl] !== 0 ||
        steps[sl] !== 1
      ) {
        continue
      }
      if (bounds[sl].some((b) => b === -1 || i32Set.has(b))) {
        i32Set.add(sl)
        added = true
      }
    }
    if (!added) {
      break
    }
  }

  res.i32 = [...i32Set].sort((a, b) => a - b)
}
