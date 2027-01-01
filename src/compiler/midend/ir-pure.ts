import {
  arithBinaryOps,
  type Compiled,
  eqBinaryOps,
  type IR,
  isIR,
  isNativeMathArity,
  loopCoreEnd,
  type PureVal,
  pureBoolBuiltins1,
  pureNumBuiltins0,
  relBinaryOps,
  seqDefinitelyReturns,
} from './ir.ts'

const quickNumOps = new Set('num special parameter stepLocal math neg pos ~ +'.split(' '))

function seedExprKind(
  n: unknown,
  rets: ReadonlyMap<number, PureVal>,
  locs: ReadonlyMap<number, PureVal>,
): PureVal | null {
  if (!isIR(n)) {
    return null
  }

  const [op, a, b, c] = n

  if (quickNumOps.has(op) || arithBinaryOps.has(op)) {
    return 'num'
  }

  if (op === 'bool' || op === '!' || relBinaryOps.has(op) || eqBinaryOps.has(op)) {
    return 'bool'
  }

  if (op === 'local') {
    return typeof a === 'number' ? (locs.get(a) ?? null) : null
  }

  if ((op === '?:' || op === 'lazy') && n.length === 4) {
    return seedExprKind(b, rets, locs) ?? seedExprKind(c, rets, locs)
  }

  if (op === 'call') {
    return typeof a === 'number' ? (rets.get(a) ?? null) : null
  }

  if (op !== 'builtin' || typeof a !== 'string') {
    return null
  }

  if (pureBoolBuiltins1.has(a) || a === 'global_Boolean') {
    return 'bool'
  }

  return pureNumBuiltins0.has(a) || a === 'global_Number' ? 'num' : null
}

function seedFnRetKind(body: readonly IR[], rets: Map<number, PureVal>): PureVal | null {
  const locs = new Map<number, PureVal>()
  let found: PureVal | null = null
  const visit = (s: IR): void => {
    if ((s[0] === 'init' || s[0] === 'set') && typeof s[1] === 'number') {
      const k = seedExprKind(s[2], rets, locs)
      if (k) {
        locs.set(s[1], k)
      }
    } else if (s[0] === 'return') {
      found ??= seedExprKind(s[1], rets, locs)
    } else {
      for (let i = 1; i < s.length; i++) {
        const ch = s[i]
        if (isIR(ch)) {
          visit(ch)
        }
      }
    }
  }

  for (const s of body) {
    visit(s)
  }

  return found
}

type PureFnCtx = {
  arity: number
  slots: number
  ret: PureVal
  fns: readonly Compiled[]
  numFns: ReadonlySet<number>
  boolFns: ReadonlySet<number>
  init: Set<number>
  types: Map<number, PureVal>
}

const inferPureArg = (node: unknown, ctx: PureFnCtx): PureVal | null =>
  isIR(node) ? inferPureFnExpr(node, ctx) : null

function inferPureBuiltin(ir: IR, ctx: PureFnCtx): PureVal | null {
  const name = ir[1]
  const n = ir.length - 2
  if (typeof name !== 'string') {
    return null
  }
  if (pureBoolBuiltins1.has(name)) {
    return n === 1 && inferPureArg(ir[2], ctx) !== null ? 'bool' : null
  }
  if (pureNumBuiltins0.has(name)) {
    return n === 0 ? 'num' : null
  }
  if (name !== 'global_Boolean' && name !== 'global_Number') {
    return null
  }
  const ok = n === 0 || (n === 1 && inferPureArg(ir[2], ctx) !== null)
  if (!ok) {
    return null
  }
  return name === 'global_Boolean' ? 'bool' : 'num'
}

function inferPureCallOrMath(ir: IR, ctx: PureFnCtx): PureVal | null {
  let ret: PureVal | null = 'num'

  if (ir[0] === 'math') {
    if (typeof ir[1] !== 'string' || !isNativeMathArity(ir[1], ir.length - 2)) {
      return null
    }
  } else {
    const c = ir[1]
    if (typeof c !== 'number') {
      return null
    }
    if (ctx.numFns.has(c)) {
      ret = 'num'
    } else if (ctx.boolFns.has(c)) {
      ret = 'bool'
    } else {
      ret = null
    }
    if (ret === null || ir.length - 2 !== ctx.fns[c][0]) {
      return null
    }
  }

  for (let i = 2; i < ir.length; i++) {
    if (inferPureArg(ir[i], ctx) !== 'num') {
      return null
    }
  }

  return ret
}

function inferPureFnExpr(ir: IR, ctx: PureFnCtx): PureVal | null {
  const op = ir[0]

  if (op === 'num' || op === 'special') {
    return 'num'
  }

  if (op === 'bool') {
    return 'bool'
  }
  if (op === 'parameter') {
    return typeof ir[1] === 'number' && ir[1] >= 0 && ir[1] < ctx.arity ? 'num' : null
  }

  if (op === 'local' || op === 'stepLocal') {
    if (typeof ir[1] !== 'number' || !ctx.init.has(ir[1])) {
      return null
    }
    const st = ctx.types.get(ir[1]) ?? null
    if (op === 'local') {
      return ir.length === 2 ? st : null
    }
    const okStep = ir.length === 4 && typeof ir[2] === 'boolean' && typeof ir[3] === 'boolean'
    return okStep && st === 'num' ? 'num' : null
  }

  if (op === 'neg' || op === 'pos' || op === '~') {
    return ir.length === 2 && inferPureArg(ir[1], ctx) === 'num' ? 'num' : null
  }

  if (op === '!') {
    return ir.length === 2 && inferPureArg(ir[1], ctx) !== null ? 'bool' : null
  }

  if (op === '+' || arithBinaryOps.has(op) || relBinaryOps.has(op)) {
    if (
      ir.length !== 3 ||
      inferPureArg(ir[1], ctx) !== 'num' ||
      inferPureArg(ir[2], ctx) !== 'num'
    ) {
      return null
    }
    return relBinaryOps.has(op) ? 'bool' : 'num'
  }

  if (eqBinaryOps.has(op)) {
    const lt = ir.length === 3 ? inferPureArg(ir[1], ctx) : null
    return lt !== null && lt === inferPureArg(ir[2], ctx) ? 'bool' : null
  }

  if (
    (op === 'lazy' && (ir[1] === '&&' || ir[1] === '||' || ir[1] === '??')) ||
    (op === '?:' && inferPureArg(ir[1], ctx) !== null)
  ) {
    const lt = ir.length === 4 ? inferPureArg(ir[2], ctx) : null
    return lt !== null && lt === inferPureArg(ir[3], ctx) ? lt : null
  }

  if (op === 'builtin') {
    return inferPureBuiltin(ir, ctx)
  }

  return op === 'math' || op === 'call' ? inferPureCallOrMath(ir, ctx) : null
}

function checkPureFnScoped(items: readonly unknown[], ctx: PureFnCtx): boolean {
  const added: number[] = []
  try {
    return items.every((item) => isIR(item) && checkPureFnStmt(item, ctx, added))
  } finally {
    for (const s of added) {
      ctx.init.delete(s)
    }
  }
}

function checkPureFnStmt(stmt: IR, ctx: PureFnCtx, added: number[]): boolean {
  const op = stmt[0]
  if (op === 'block') {
    return checkPureFnScoped(stmt.slice(1), ctx)
  }

  if (op === 'init') {
    const slot = stmt[1]
    if (stmt.length !== 3 || typeof slot !== 'number' || slot < 0 || slot >= ctx.slots) {
      return false
    }
    const vt = inferPureArg(stmt[2], ctx)
    const prev = ctx.types.get(slot)
    if (ctx.init.has(slot) || vt === null || (prev !== undefined && prev !== vt)) {
      return false
    }
    ctx.types.set(slot, vt)
    ctx.init.add(slot)
    added.push(slot)
    return true
  }

  if (op === 'set') {
    return (
      stmt.length === 3 &&
      typeof stmt[1] === 'number' &&
      ctx.init.has(stmt[1]) &&
      inferPureArg(stmt[2], ctx) === ctx.types.get(stmt[1])
    )
  }

  if (op === 'if' || op === 'while' || op === 'do') {
    const end = op === 'if' ? stmt.length : loopCoreEnd(stmt)
    if (end < 3 || end > 4 || inferPureArg(stmt[1], ctx) === null) {
      return false
    }
    return checkPureFnScoped([stmt[2]], ctx) && (end === 3 || checkPureFnScoped([stmt[3]], ctx))
  }

  if (op === 'stop' || op === 'next') {
    return stmt.length === 1 || stmt[1] === 0
  }

  if (op === 'return') {
    return stmt.length === 2 && inferPureArg(stmt[1], ctx) === ctx.ret
  }

  return op === 'discard' && stmt.length === 2 && inferPureArg(stmt[1], ctx) !== null
}

export function findPureFns(fns: readonly Compiled[]) {
  const eligible: number[] = []

  for (let id = 1; id < fns.length; id++) {
    const fn = fns[id]
    if (fn.length === 3 && fn[0] >= 0 && fn[0] <= 8 && seqDefinitelyReturns(fn[2])) {
      eligible.push(id)
    }
  }

  const retKinds = new Map<number, PureVal>()

  for (let progressed = true; progressed; ) {
    progressed = false
    for (const id of eligible) {
      if (retKinds.has(id)) {
        continue
      }
      const k = seedFnRetKind(fns[id][2], retKinds)
      if (k) {
        retKinds.set(id, k)
        progressed = true
      }
    }
  }

  const numFns = new Set<number>()
  const boolFns = new Set<number>()

  for (const [id, k] of retKinds) {
    ;(k === 'num' ? numFns : boolFns).add(id)
  }

  const pureSlots = new Map<number, Map<number, PureVal>>()

  for (let changed = true; changed; ) {
    changed = false
    for (const id of [...numFns, ...boolFns]) {
      const [arity, slots, body] = fns[id]
      const ret: PureVal = numFns.has(id) ? 'num' : 'bool'
      const types = new Map<number, PureVal>()
      const ctx: PureFnCtx = { arity, slots, ret, fns, numFns, boolFns, init: new Set(), types }
      if (!checkPureFnScoped(body, ctx)) {
        numFns.delete(id)
        boolFns.delete(id)
        pureSlots.delete(id)
        changed = true
      } else {
        pureSlots.set(id, types)
      }
    }
  }

  return { numFns, boolFns, pureSlots }
}
