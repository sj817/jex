import {
  type CalleeInfo,
  checkPureOps,
  isDenseArrLit,
  isPlainObjOrArrLit,
  litOps,
  localOf,
  type OptFlags,
} from './inline-helpers.ts'
import { type Compiled, type IR, isIR, loopCoreEnd, words } from './ir.ts'

const protoTrapBuiltins = words(
  'object_defineProperty object_defineProperties reflect_defineProperty object_setPrototypeOf reflect_setPrototypeOf proto_object proto_array',
)

const symbolBuiltins = words(
  'global_Symbol object_getOwnPropertySymbols iter_from reflect_ownKeys events_addAbortListener events_on events_errorMonitor events_captureRejectionSymbol wt_SHARE_ENV array_fromAsync tp_setInterval fsp_watch fsp_open fsp_opendir fs_opendirSync fs_mkdtempDisposableSync fsp_mkdtempDisposable',
)

const statBigIntBuiltins = words('fs_statSync fs_lstatSync fs_fstatSync fsp_stat fsp_lstat')

const bigIntBuiltinRe =
  /^(global_BigInt|bigint_|process_hrtime_bigint|ta_bigu?int64_|sqlite_|crypto_.*Prime)/

const isBigStat = (ir: IR): boolean => {
  const a = ir[ir.length - 1]
  if (ir.length < 4) {
    return false
  }
  if (!isIR(a) || a[0] !== 'object' || (a.length - 1) % 2 !== 0) {
    return true
  }
  for (let i = 1; i < a.length; i += 2) {
    if (!isIR(a[i]) || (a[i] as IR)[0] !== 'str' || (a[i] as IR)[1] === 'bigint') {
      return true
    }
  }
  return false
}

export function scanOptFlags(
  functions: readonly Compiled[],
  noArc: boolean,
  hasAccessors: boolean,
): OptFlags {
  let hasProxy = false
  let hasBigInt = false
  let hasSymbol = false
  let hasTrap = hasAccessors
  const walk = (ir: IR): void => {
    const op = ir[0]

    if (op === 'bigint') {
      hasBigInt = true
    } else if (op === 'tryDispose') {
      hasSymbol = true
    } else if (op === 'str' && typeof ir[1] === 'string' && ir[1].startsWith('\x00')) {
      hasTrap = true
    } else if (op === 'builtin' && typeof ir[1] === 'string') {
      const b = ir[1]
      if (b.startsWith('proxy_')) {
        hasProxy = true
      }
      if (protoTrapBuiltins.has(b)) {
        hasTrap = true
      }
      if (bigIntBuiltinRe.test(b) || (statBigIntBuiltins.has(b) && isBigStat(ir))) {
        hasBigInt = true
      }
      if (/^(symbol_|dispose_|sqlite_)/.test(b) || symbolBuiltins.has(b)) {
        hasSymbol = true
      }
    } else if (op === 'method' && typeof ir[1] === 'string') {
      if (/^(read|write|get|set)Big/.test(ir[1]) || (ir[1] === 'stat' && isBigStat(ir))) {
        hasBigInt = true
      }
    }

    for (let i = 1; i < ir.length; i++) {
      if (isIR(ir[i])) {
        walk(ir[i] as IR)
      }
    }
  }

  for (const fn of functions) {
    for (const s of fn[2]) {
      walk(s)
    }
    for (const st of fn[3] ?? []) {
      for (const s of st[2]) {
        walk(s)
      }
    }
  }

  return { noArc, hasProxy, hasBigInt, hasSymbol, hasAccessorsOrProtoTrap: hasTrap }
}

export function visitControlStmt(
  st: IR,
  onExpr: (e: IR) => IR | undefined,
  onStmt: (s: IR) => IR | undefined,
): boolean {
  const op = st[0]
  const apply = (arr: IR, i: number, fn: (x: IR) => IR | undefined): void => {
    const next = isIR(arr[i]) ? fn(arr[i] as IR) : undefined
    if (next !== undefined) {
      arr[i] = next
    }
  }

  if (op === 'if' || op === 'while' || op === 'do') {
    apply(st, 1, onExpr)
    apply(st, 2, onStmt)
    if ((op === 'if' ? st.length : loopCoreEnd(st)) === 4) {
      apply(st, 3, onStmt)
    }
  } else if (op === 'each' || op === 'tryDispose') {
    const ei = op === 'each' ? 2 : 1
    apply(st, ei, onExpr)
    apply(st, ei + 1, onStmt)
  } else if (op === 'try') {
    for (let i = 1; i <= 3; i++) {
      if (isIR(st[i]) && (st[i] as IR)[0] !== 'none') {
        apply(st, i, onStmt)
      }
    }
  } else if (op === 'labeled') {
    apply(st, 2, onStmt)
  } else if (op === 'switch') {
    apply(st, 1, onExpr)
    for (let i = 2; i < st.length; i++) {
      const br = st[i]
      if (!isIR(br)) {
        continue
      }
      if (isIR(br[1]) && br[1][0] !== 'none') {
        apply(br, 1, onExpr)
      }
      apply(br, 2, onStmt)
    }
  } else {
    return false
  }

  return true
}

const isSideEffectFree = (ir: IR, flags: OptFlags): boolean =>
  litOps.has(ir[0]) ||
  ir[0] === 'local' ||
  ir[0] === 'parameter' ||
  checkPureOps(ir, !flags.hasBigInt && !flags.hasSymbol, (c) => isSideEffectFree(c, flags))

function isNonNullObjExpr(
  ir: unknown,
  objSlots: ReadonlySet<number>,
  callees: ReadonlyMap<number, CalleeInfo>,
): boolean {
  if (!isIR(ir)) {
    return false
  }

  const op = ir[0]
  if (isPlainObjOrArrLit(ir)) {
    return true
  }
  if (op === 'local' && typeof ir[1] === 'number') {
    return objSlots.has(ir[1])
  }

  if ((op === 'asObject' || op === 'asArray') && isIR(ir[1])) {
    return isNonNullObjExpr(ir[1], objSlots, callees)
  }

  if (op === 'call' && typeof ir[1] === 'number') {
    return callees.get(ir[1])?.returnsObjOrArr === true
  }

  if (op === '?:' && ir.length === 4) {
    return isNonNullObjExpr(ir[2], objSlots, callees) && isNonNullObjExpr(ir[3], objSlots, callees)
  }

  return op === 'seq' && ir.length >= 2 && isNonNullObjExpr(ir[ir.length - 1], objSlots, callees)
}

function findNonNullObjSlots(fn: Compiled, callees: ReadonlyMap<number, CalleeInfo>): Set<number> {
  const slots = fn[1]
  const inited = new Array<boolean>(slots).fill(false)
  const bad = new Array<boolean>(slots).fill(false)
  const assigns: IR[][] = Array.from({ length: slots }, () => [])
  const walk = (ir: IR): void => {
    const [op, s] = ir

    if (typeof s === 'number' && s >= 0 && s < slots) {
      if (op === 'init' && isIR(ir[2])) {
        inited[s] = true
        assigns[s].push(ir[2])
      } else if (op === 'set' && isIR(ir[2])) {
        assigns[s].push(ir[2])
      } else if (op === 'stepLocal' || op === 'each' || op === 'guard') {
        bad[s] = true
      }
    }

    for (let i = 1; i < ir.length; i++) {
      if (isIR(ir[i])) {
        walk(ir[i] as IR)
      }
    }
  }

  for (const st of fn[2]) {
    walk(st)
  }

  const objSlots = new Set<number>()

  for (let s = 0; s < slots; s++) {
    if (inited[s] && !bad[s] && assigns[s].length > 0) {
      objSlots.add(s)
    }
  }

  for (let changed = true; changed; ) {
    changed = false
    for (const s of [...objSlots]) {
      if (!assigns[s].every((rhs) => isNonNullObjExpr(rhs, objSlots, callees))) {
        objSlots.delete(s)
        changed = true
      }
    }
  }

  return objSlots
}

export function findArraySlots(fn: Compiled, flags: OptFlags): Set<number> {
  if (flags.hasProxy || flags.hasAccessorsOrProtoTrap) {
    return new Set()
  }

  const slots = fn[1]
  const inited = new Array<boolean>(slots).fill(false)
  const bad = new Array<boolean>(slots).fill(false)
  const assigns: IR[][] = Array.from({ length: slots }, () => [])
  const walk = (ir: IR): void => {
    const [op, s] = ir

    if (typeof s === 'number' && s >= 0 && s < slots) {
      if (op === 'init' && isIR(ir[2])) {
        inited[s] = true
        assigns[s].push(ir[2])
      } else if (op === 'set' && isIR(ir[2])) {
        assigns[s].push(ir[2])
      } else if (op === 'stepLocal' || op === 'each' || op === 'guard') {
        bad[s] = true
      }
    }

    if ((op === 'delete' || op === 'setProp' || op === 'assignProp') && isIR(ir[1])) {
      const ls = localOf(ir[1])
      if (ls >= 0 && ls < slots) {
        bad[ls] = true
      }
    }

    for (let i = 1; i < ir.length; i++) {
      if (isIR(ir[i])) {
        walk(ir[i] as IR)
      }
    }
  }

  for (const st of fn[2]) {
    walk(st)
  }

  const arrSlots = new Set<number>()

  for (let s = 0; s < slots; s++) {
    if (inited[s] && !bad[s] && assigns[s].length > 0) {
      arrSlots.add(s)
    }
  }

  for (let changed = true; changed; ) {
    changed = false
    for (const s of [...arrSlots]) {
      const ok = assigns[s].every((rhs) => {
        if (isDenseArrLit(rhs)) {
          return true
        }
        const ls = localOf(rhs)
        return ls >= 0 && arrSlots.has(ls)
      })
      if (!ok) {
        arrSlots.delete(s)
        changed = true
      }
    }
  }

  return arrSlots
}

export { findNonNullObjSlots, isNonNullObjExpr, isSideEffectFree }
