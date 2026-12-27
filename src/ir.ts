import type { Node, Function as OxcFunction, PropertyDefinition } from 'oxc-parser'
import type { Stmt, Unit } from './modules.ts'

export type IR = [string, ...(number | boolean | string | IR)[]]
export type BindingState = { captured: boolean; written: boolean }
export type Local = {
  pending?: false
  slot: number
  constant: boolean
  env?: boolean
  state: BindingState
}
export type Slot = { pending: true } | Local
export type Compiled = [number, number, IR[]]
export type Field = PropertyDefinition
export type ClassScope = {
  slot: number
  derived: boolean
  kind: 'ctor' | 'method' | 'fields'
  fields?: Field[]
}
export type CompileOptions = {
  top?: boolean
  outer?: (name: string) => Slot | undefined
  captures?: IR[]
  home?: ClassScope
}
export type CompilerState = {
  noArc: boolean
  control: boolean
  exceptions: boolean
  classMethods: Set<string>
  all: Compiled[]
  nextId: number
  compile: (
    unit: Unit,
    params: OxcFunction['params'],
    body: Stmt[] | Node,
    options?: CompileOptions,
  ) => Compiled
}

export function callbackArity(params: OxcFunction['params']): number {
  return params.at(-1)?.type === 'RestElement' ? 4 : params.length
}

export function rawSlot(ref: Local): IR {
  if (ref.slot === -1) return ['receiver']
  return [ref.env ? 'env' : 'local', ref.slot]
}

export const mathConstants = new Map(
  Object.entries({
    E: Math.E,
    PI: Math.PI,
    LN2: Math.LN2,
    LN10: Math.LN10,
    LOG2E: Math.LOG2E,
    LOG10E: Math.LOG10E,
    SQRT2: Math.SQRT2,
    SQRT1_2: Math.SQRT1_2,
  }),
)

export const mathCalls = new Set([
  'abs',
  'ceil',
  'floor',
  'trunc',
  'round',
  'sqrt',
  'pow',
  'min',
  'max',
  'sign',
  'sin',
  'cos',
  'exp',
  'log',
  'log2',
  'log10',
])

export const jsonCalls = new Set(['parse', 'stringify'])
export const objectCalls = new Set([
  'keys',
  'values',
  'entries',
  'fromEntries',
  'assign',
  'hasOwn',
  'is',
])
export const arrayCalls = new Set(['isArray', 'from', 'of'])
export const collectionMutations = new Set(['set', 'add', 'delete', 'clear'])

export const methods = new Set([
  'map',
  'filter',
  'reduce',
  'forEach',
  'some',
  'every',
  'find',
  'findIndex',
  'at',
  'slice',
  'substring',
  'includes',
  'startsWith',
  'endsWith',
  'indexOf',
  'trim',
  'toUpperCase',
  'toLowerCase',
  'charAt',
  'charCodeAt',
  'join',
  'push',
  'pop',
  'split',
  'set',
  'get',
  'has',
  'delete',
  'clear',
  'add',
  'keys',
  'values',
  'entries',
  'next',
])
