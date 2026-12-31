export type PrimVal = 'num' | 'bool' | 'prim_other' | 'lit_str' | 'prim_mix'
export type ValType = 'unseen' | PrimVal | 'str' | 'arr' | 'any'
export type ResolvedOpts = { hasBigInt: boolean; hasSymbol: boolean; hasProxy: boolean }

export const isStrType = (t: ValType): boolean => t === 'lit_str' || t === 'str'

export const isNonStrPrim = (t: ValType): boolean =>
  t === 'num' || t === 'bool' || t === 'prim_other'

export const isPrimOrStr = (t: ValType): boolean =>
  isStrType(t) || isNonStrPrim(t) || t === 'prim_mix'

export function joinType(a: ValType, b: ValType): ValType {
  if (a === 'unseen') {
    return b
  }
  if (b === 'unseen' || a === b) {
    return a
  }
  if (a === 'any' || b === 'any' || a === 'arr' || b === 'arr') {
    return 'any'
  }
  if (a === 'str' || b === 'str') {
    return a === 'lit_str' || b === 'lit_str' ? 'str' : 'any'
  }
  return 'prim_mix'
}

export type IntSlotResult = { i32: number[]; u32: number[]; bit32: number[] }
