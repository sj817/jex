import {
  arithBinaryOps,
  type Compiled,
  type IR,
  isIR,
  loopCoreEnd,
  relBinaryOps,
  words,
} from '../midend/ir.ts'
import {
  isNonStrPrim,
  isPrimOrStr,
  isStrType,
  type ResolvedOpts,
  type ValType,
} from './type-infer-int-types.ts'

const noThrowLeaves = words(
  'num special bool str null undefined local parameter rest env receiver global argv stop next',
)

const noThrowBuiltins = words(
  'perf_now perf_timeOrigin date_now process_pid process_uptime number_isNaN number_isFinite number_isInteger number_isSafeInteger object_is global_Boolean',
)

const noThrowPrimBuiltins = words('global_Number global_isNaN global_isFinite')
const noThrowUnary = words('typeof ! void')
const noThrowClosures = words('closure named selfClosure bindClosure')

type NoThrowCtx = {
  readonly fnCount: number
  readonly opts: ResolvedOpts
  readonly numArr: ReadonlySet<number>
  readonly evalType: (n: IR) => ValType
  readonly callees: Set<number>
}

const isSafePrim = (t: ValType, o: ResolvedOpts): boolean =>
  isNonStrPrim(t) || (!o.hasBigInt && !o.hasSymbol && isPrimOrStr(t))

function noThrowType(n: IR, ctx: NoThrowCtx): ValType {
  if (
    n[0] === 'get' &&
    n.length === 3 &&
    isIR(n[1]) &&
    n[1][0] === 'local' &&
    typeof n[1][1] === 'number' &&
    ctx.numArr.has(n[1][1]) &&
    isIR(n[2]) &&
    ctx.evalType(n[2]) === 'num'
  ) {
    return 'prim_other'
  }

  if (
    n[0] === 'method' &&
    n[1] === 'pop' &&
    n.length === 3 &&
    isIR(n[2]) &&
    n[2][0] === 'local' &&
    typeof n[2][1] === 'number' &&
    ctx.numArr.has(n[2][1])
  ) {
    return 'prim_other'
  }

  return ctx.evalType(n)
}

const noSpreadOk = (items: readonly unknown[], ctx: NoThrowCtx): boolean =>
  items.every((a) => isIR(a) && a[0] !== 'spread' && checkNoThrow(a, ctx))

function checkNoThrowBuiltin(n: IR, ctx: NoThrowCtx): boolean {
  const name = n[1]
  const args = n.slice(2)

  if (typeof name !== 'string' || !noSpreadOk(args, ctx)) {
    return false
  }

  if (noThrowBuiltins.has(name)) {
    return true
  }
  if (noThrowPrimBuiltins.has(name)) {
    return (
      args.length === 0 ||
      (args.length === 1 && isIR(args[0]) && isSafePrim(ctx.evalType(args[0]), ctx.opts))
    )
  }

  return (
    name === 'string_fromCharCode' &&
    (args.length === 0 ||
      (args.length === 1 && isIR(args[0]) && isNonStrPrim(ctx.evalType(args[0]))))
  )
}

function checkNoThrowMember(n: IR, ctx: NoThrowCtx): boolean {
  const op = n[0]

  if (op === 'get' && n.length === 3 && isIR(n[1]) && isIR(n[2])) {
    if (!checkNoThrow(n[1], ctx) || !checkNoThrow(n[2], ctx)) {
      return false
    }
    if (n[2][0] === 'str' && n[2][1] === 'length') {
      const bt = ctx.evalType(n[1])
      return isStrType(bt) || (!ctx.opts.hasProxy && bt === 'arr')
    }
    return (
      n[1][0] === 'local' &&
      typeof n[1][1] === 'number' &&
      ctx.numArr.has(n[1][1]) &&
      ctx.evalType(n[2]) === 'num'
    )
  }

  if (op === 'write' && n.length === 4 && isIR(n[1]) && isIR(n[2]) && isIR(n[3])) {
    return (
      n[1][0] === 'local' &&
      typeof n[1][1] === 'number' &&
      ctx.numArr.has(n[1][1]) &&
      checkNoThrow(n[2], ctx) &&
      checkNoThrow(n[3], ctx) &&
      ctx.evalType(n[2]) === 'num' &&
      ctx.evalType(n[3]) === 'num'
    )
  }

  if (op !== 'method' || typeof n[1] !== 'string' || n.length < 3 || !isIR(n[2])) {
    return false
  }

  const args = n.slice(3)

  if (!checkNoThrow(n[2], ctx) || !noSpreadOk(args, ctx)) {
    return false
  }

  if (n[1] === 'charCodeAt' && args.length <= 1 && isStrType(ctx.evalType(n[2]))) {
    return args.length === 0 || (isIR(args[0]) && isSafePrim(ctx.evalType(args[0]), ctx.opts))
  }

  if (n[2][0] === 'local' && typeof n[2][1] === 'number' && ctx.numArr.has(n[2][1])) {
    return (
      (n[1] === 'pop' && args.length === 0) ||
      (n[1] === 'push' && args.every((a) => isIR(a) && ctx.evalType(a) === 'num'))
    )
  }

  return false
}

function checkNoThrow(n: unknown, ctx: NoThrowCtx): boolean {
  if (!isIR(n)) {
    return false
  }

  const op = n[0]
  if (noThrowLeaves.has(op)) {
    return true
  }
  if (noThrowUnary.has(op) || op === 'discard' || op === 'return') {
    return n.length === 2 && checkNoThrow(n[1], ctx)
  }

  if (op === '===' || op === '!==') {
    return n.length === 3 && checkNoThrow(n[1], ctx) && checkNoThrow(n[2], ctx)
  }

  if (op === '?:') {
    return (
      n.length === 4 &&
      checkNoThrow(n[1], ctx) &&
      checkNoThrow(n[2], ctx) &&
      checkNoThrow(n[3], ctx)
    )
  }

  if (op === 'lazy') {
    return n.length === 4 && checkNoThrow(n[2], ctx) && checkNoThrow(n[3], ctx)
  }

  if (op === 'seq' || op === 'block') {
    return n.slice(1).every((c) => checkNoThrow(c, ctx))
  }

  if (
    op === 'init' ||
    op === 'set' ||
    op === 'globalInit' ||
    op === 'globalSet' ||
    op === 'labeled'
  ) {
    return n.length === 3 && checkNoThrow(n[2], ctx)
  }

  if (op === 'if' || op === 'while' || op === 'do') {
    const end = op === 'if' ? n.length : loopCoreEnd(n)
    return end >= 3 && end <= 4 && n.slice(1, end).every((s) => checkNoThrow(s, ctx))
  }

  if (op === 'switch') {
    return (
      checkNoThrow(n[1], ctx) &&
      n
        .slice(2)
        .every(
          (b) =>
            isIR(b) &&
            b[0] === 'case' &&
            isIR(b[1]) &&
            (b[1][0] === 'none' || checkNoThrow(b[1], ctx)) &&
            checkNoThrow(b[2], ctx),
        )
    )
  }

  if (op === 'neg' || op === 'pos' || op === '~') {
    return (
      n.length === 2 &&
      isIR(n[1]) &&
      checkNoThrow(n[1], ctx) &&
      isSafePrim(noThrowType(n[1], ctx), ctx.opts)
    )
  }

  if (op === 'stepLocal') {
    return typeof n[1] === 'number' && isSafePrim(ctx.evalType(['local', n[1]]), ctx.opts)
  }

  if (op === '+' || arithBinaryOps.has(op) || relBinaryOps.has(op)) {
    if (
      n.length !== 3 ||
      !isIR(n[1]) ||
      !isIR(n[2]) ||
      !checkNoThrow(n[1], ctx) ||
      !checkNoThrow(n[2], ctx)
    ) {
      return false
    }
    const lt = noThrowType(n[1], ctx)
    const rt = noThrowType(n[2], ctx)
    return op === '+'
      ? (isNonStrPrim(lt) && isNonStrPrim(rt)) ||
          (!ctx.opts.hasSymbol && isPrimOrStr(lt) && isPrimOrStr(rt))
      : isSafePrim(lt, ctx.opts) && isSafePrim(rt, ctx.opts)
  }

  if (op === 'math') {
    return (
      noSpreadOk(n.slice(2), ctx) &&
      n.slice(2).every((a) => isIR(a) && isSafePrim(noThrowType(a, ctx), ctx.opts))
    )
  }

  if (op === 'isArray' || op === 'array') {
    return !ctx.opts.hasProxy && noSpreadOk(n.slice(1), ctx)
  }

  if (op === 'object') {
    if (ctx.opts.hasProxy || ctx.opts.hasSymbol || (n.length - 1) % 2 !== 0) {
      return false
    }
    for (let i = 1; i < n.length; i += 2) {
      const k = n[i]
      if (
        !isIR(k) ||
        k[0] !== 'str' ||
        typeof k[1] !== 'string' ||
        k[1].charCodeAt(0) === 0 ||
        !checkNoThrow(n[i + 1], ctx)
      ) {
        return false
      }
    }
    return true
  }

  if (noThrowClosures.has(op)) {
    return n.slice(3).every((a) => checkNoThrow(a, ctx))
  }

  if (op === 'call') {
    const id = n[1]
    if (typeof id !== 'number' || id <= 0 || id >= ctx.fnCount || !noSpreadOk(n.slice(2), ctx)) {
      return false
    }
    ctx.callees.add(id)
    return true
  }

  return op === 'builtin' ? checkNoThrowBuiltin(n, ctx) : checkNoThrowMember(n, ctx)
}

export function findNoThrowFns(
  fns: readonly Compiled[],
  opts: ResolvedOpts,
  numArrSlots: readonly (readonly number[])[],
  evalForFn: (fnId: number, n: IR) => ValType,
): number[] {
  const cands = new Set<number>()
  const edges = new Map<number, Set<number>>()

  for (let id = 1; id < fns.length; id++) {
    if (fns[id].length !== 3) {
      continue
    }
    const callees = new Set<number>()
    const ctx: NoThrowCtx = {
      fnCount: fns.length,
      opts,
      numArr: new Set(numArrSlots[id]),
      evalType: (n) => evalForFn(id, n),
      callees,
    }
    if (fns[id][2].every((s) => checkNoThrow(s, ctx))) {
      cands.add(id)
      edges.set(id, callees)
    }
  }

  for (let changed = true; changed; ) {
    changed = false
    for (const id of [...cands]) {
      for (const c of edges.get(id) ?? []) {
        if (!cands.has(c)) {
          cands.delete(id)
          changed = true
          break
        }
      }
    }
  }

  return [...cands].sort((a, b) => a - b)
}
