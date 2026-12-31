import { type Compiled, type IR, isIR } from './ir.ts'

export type PodField =
  { key: string; kind: 'param'; idx: number } | { key: string; kind: 'lit'; val: IR }

export type PodClassInfo = {
  readonly gid: number
  readonly fields: readonly PodField[]
}

const isPodLit = (ir: IR): boolean =>
  ir[0] === 'num' ||
  ir[0] === 'str' ||
  ir[0] === 'bool' ||
  ir[0] === 'null' ||
  ir[0] === 'undefined' ||
  ir[0] === 'special'

const isPodBinOp = (op: unknown): boolean =>
  op === '+' ||
  op === '-' ||
  op === '*' ||
  op === '/' ||
  op === '%' ||
  op === '|' ||
  op === '&' ||
  op === '^' ||
  op === '<<' ||
  op === '>>' ||
  op === '>>>'

const isPodArithOperand = (ir: IR, depth: number): boolean => {
  if (depth > 4) {
    return false
  }
  if (ir[0] === 'num' || ir[0] === 'bool' || ir[0] === 'local' || ir[0] === 'parameter') {
    return true
  }
  return (
    ir.length === 3 &&
    isPodBinOp(ir[0]) &&
    isIR(ir[1]) &&
    isIR(ir[2]) &&
    isPodArithOperand(ir[1], depth + 1) &&
    isPodArithOperand(ir[2], depth + 1)
  )
}

export const isSimplePodArg = (ir: IR): boolean =>
  isPodLit(ir) ||
  ir[0] === 'local' ||
  ir[0] === 'global' ||
  ir[0] === 'parameter' ||
  ir[0] === 'receiver' ||
  (ir.length === 3 &&
    isPodBinOp(ir[0]) &&
    isIR(ir[1]) &&
    isIR(ir[2]) &&
    isPodArithOperand(ir[1], 1) &&
    isPodArithOperand(ir[2], 1))

export function matchPodConstruct(ir: IR): { gid: number; args: IR[] } | null {
  if (ir[0] === 'invoke' && isIR(ir[1])) {
    const tgt = ir[1]
    if (
      tgt[0] === 'target' &&
      tgt[1] === 'construct' &&
      isIR(tgt[3]) &&
      tgt[3][0] === 'global' &&
      typeof tgt[3][1] === 'number'
    ) {
      const args: IR[] = []
      for (let i = 2; i < ir.length; i++) {
        if (!isIR(ir[i])) {
          return null
        }
        args.push(ir[i] as IR)
      }
      return { gid: tgt[3][1], args }
    }
  }

  if (ir[0] === 'new' && isIR(ir[1]) && ir[1][0] === 'global' && typeof ir[1][1] === 'number') {
    const args: IR[] = []
    for (let i = 2; i < ir.length; i++) {
      if (!isIR(ir[i])) {
        return null
      }
      args.push(ir[i] as IR)
    }
    return { gid: ir[1][1], args }
  }

  return null
}

function parsePodFields(fn: Compiled | undefined): PodField[] | null {
  if (!fn || fn.length >= 4) {
    return null
  }

  const fields: PodField[] = []
  const seen = new Set<string>()

  for (const st of fn[2]) {
    if (!isIR(st) || st[0] !== 'defineOwn' || st.length !== 3) {
      return null
    }
    const key = st[1]
    const val = st[2]
    if (!isIR(key) || key[0] !== 'str' || typeof key[1] !== 'string' || key[1] === '__proto__') {
      return null
    }
    if (seen.has(key[1]) || !isIR(val) || !isPodLit(val)) {
      return null
    }
    fields.push({ key: key[1], kind: 'lit', val })
    seen.add(key[1])
  }

  return fields
}

function parsePodCtor(fn: Compiled | undefined): PodField[] | null {
  if (!fn || fn.length >= 4) {
    return null
  }

  const paramSlots = new Map<number, number>()
  const fields: PodField[] = []
  const seen = new Set<string>()

  for (const st of fn[2]) {
    if (!isIR(st)) {
      return null
    }
    if (
      st[0] === 'init' &&
      st.length === 3 &&
      typeof st[1] === 'number' &&
      isIR(st[2]) &&
      st[2][0] === 'parameter' &&
      typeof st[2][1] === 'number' &&
      st[2][1] >= 0
    ) {
      if (seen.size > 0) {
        return null
      }
      paramSlots.set(st[1], st[2][1])
      continue
    }
    let key: unknown
    let val: unknown
    if (st[0] === 'write' && st.length === 4) {
      if (!isIR(st[1]) || st[1][0] !== 'receiver') {
        return null
      }
      key = st[2]
      val = st[3]
    } else if (st[0] === 'define' && st.length === 3) {
      key = st[1]
      val = st[2]
    } else {
      return null
    }
    if (!isIR(key) || key[0] !== 'str' || typeof key[1] !== 'string' || key[1] === '__proto__') {
      return null
    }
    if (seen.has(key[1]) || !isIR(val)) {
      return null
    }
    if (val[0] === 'parameter' && typeof val[1] === 'number' && val[1] >= 0) {
      fields.push({ key: key[1], kind: 'param', idx: val[1] })
    } else if (val[0] === 'local' && typeof val[1] === 'number' && paramSlots.has(val[1])) {
      fields.push({ key: key[1], kind: 'param', idx: paramSlots.get(val[1]) as number })
    } else if (isPodLit(val)) {
      fields.push({ key: key[1], kind: 'lit', val })
    } else {
      return null
    }
    seen.add(key[1])
  }

  return fields.length > 0 ? fields : null
}

export function scanPodClasses(functions: readonly Compiled[]): Map<number, PodClassInfo> {
  const initCount = new Map<number, number>()
  const writtenGlobals = new Set<number>()
  const rawDefs = new Map<number, IR>()
  const walk = (ir: IR): void => {
    const op = ir[0]
    if (op === 'globalSet' && typeof ir[1] === 'number') {
      writtenGlobals.add(ir[1])
    }
    if (op === 'globalInit' && typeof ir[1] === 'number') {
      initCount.set(ir[1], (initCount.get(ir[1]) ?? 0) + 1)
      if (isIR(ir[2]) && ir[2][0] === 'class') {
        rawDefs.set(ir[1], ir[2])
      }
    }
    for (let i = 1; i < ir.length; i++) {
      if (isIR(ir[i])) {
        walk(ir[i] as IR)
      }
    }
  }

  for (const fn of functions) {
    for (const st of fn[2]) {
      walk(st)
    }
    if (fn[3]) {
      for (const br of fn[3]) {
        for (const st of br[2]) {
          walk(st)
        }
      }
    }
  }

  const result = new Map<number, PodClassInfo>()

  for (const [gid, def] of rawDefs) {
    if (initCount.get(gid) !== 1 || writtenGlobals.has(gid)) {
      continue
    }
    if (def.length < 5 || !isIR(def[2]) || def[2][0] !== 'undefined' || def[3] !== false) {
      continue
    }
    let ctorId = -1
    let fieldsId = -1
    let ok = true
    for (let i = 4; i < def.length; i++) {
      const m = def[i]
      if (!isIR(m) || m[0] !== 'member' || m.length !== 4) {
        ok = false
        break
      }
      if (m[1] === 'get' || m[1] === 'set') {
        ok = false
        break
      }
      if (m[1] === 'ctor') {
        if (!isIR(m[3]) || m[3][0] !== 'named' || typeof m[3][1] !== 'number') {
          ok = false
          break
        }
        ctorId = m[3][1]
      } else if (m[1] === 'fields') {
        if (!isIR(m[3]) || m[3][0] !== 'named' || typeof m[3][1] !== 'number') {
          ok = false
          break
        }
        fieldsId = m[3][1]
      }
    }
    if (!ok || ctorId < 1 || ctorId >= functions.length) {
      continue
    }
    const initFields =
      fieldsId >= 1 && fieldsId < functions.length ? parsePodFields(functions[fieldsId]) : []
    if (!initFields) {
      continue
    }
    const ctorFields = parsePodCtor(functions[ctorId])
    if (!ctorFields) {
      continue
    }
    if (
      fieldsId >= 1 &&
      fieldsId < functions.length &&
      initFields.length > 0 &&
      initFields.every((f, i) => i < ctorFields.length && ctorFields[i].key === f.key)
    ) {
      functions[fieldsId][2] = []
    }
    const merged: PodField[] = [...initFields]
    const byKey = new Map<string, number>()
    for (let i = 0; i < merged.length; i++) {
      byKey.set(merged[i].key, i)
    }
    for (const f of ctorFields) {
      const idx = byKey.get(f.key)
      if (idx !== undefined) {
        merged[idx] = f
      } else {
        byKey.set(f.key, merged.length)
        merged.push(f)
      }
    }
    if (merged.length > 0) {
      result.set(gid, { gid, fields: merged })
    }
  }

  return result
}

export function buildPodObjLit(info: PodClassInfo, args: readonly IR[]): IR {
  const out: IR = ['object']
  for (const f of info.fields) {
    out.push(['str', f.key])
    if (f.kind === 'param') {
      out.push(f.idx < args.length ? args[f.idx] : ['undefined'])
    } else {
      out.push(f.val)
    }
  }
  return out
}
