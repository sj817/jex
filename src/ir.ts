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
export type AsyncState = [number, number, IR[]]
export type Compiled = [number, number, IR[]] | [number, number, IR[], AsyncState[]]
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
  isAsync?: boolean
}
export type CompilerState = {
  noArc: boolean
  control: boolean
  exceptions: boolean
  classMethods: Set<string>
  builtinWrappers: Map<string, number>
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
  return params.at(-1)?.type === 'RestElement' ? 64 : params.length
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

export const numberConstants = new Map<string, number | 'NaN' | 'Infinity' | '-Infinity'>([
  ['MAX_SAFE_INTEGER', Number.MAX_SAFE_INTEGER],
  ['MIN_SAFE_INTEGER', Number.MIN_SAFE_INTEGER],
  ['MAX_VALUE', Number.MAX_VALUE],
  ['MIN_VALUE', Number.MIN_VALUE],
  ['EPSILON', Number.EPSILON],
  ['POSITIVE_INFINITY', 'Infinity'],
  ['NEGATIVE_INFINITY', '-Infinity'],
  ['NaN', 'NaN'],
])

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
  'tan',
  'asin',
  'acos',
  'atan',
  'atan2',
  'sinh',
  'cosh',
  'tanh',
  'asinh',
  'acosh',
  'atanh',
  'exp',
  'expm1',
  'log',
  'log1p',
  'log2',
  'log10',
  'cbrt',
  'hypot',
  'clz32',
  'imul',
  'fround',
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
export const stringCalls = new Set(['fromCharCode', 'fromCodePoint'])
export const dateCalls = new Set(['now', 'parse', 'UTC'])
export const promiseCalls = new Set([
  'resolve',
  'reject',
  'withResolvers',
  'all',
  'allSettled',
  'race',
  'any',
])
export const perfCalls = new Set(['now'])
export const urlCalls = new Set(['canParse', 'parse'])
export const uint8Calls = new Set(['from', 'of'])
export const bufferCalls = new Set([
  'alloc',
  'allocUnsafe',
  'from',
  'concat',
  'isBuffer',
  'byteLength',
  'compare',
])
export const timerCalls = new Set([
  'setTimeout',
  'clearTimeout',
  'setInterval',
  'clearInterval',
  'setImmediate',
  'clearImmediate',
])
export const numberCalls = new Set([
  'isNaN',
  'isFinite',
  'isInteger',
  'isSafeInteger',
  'parseInt',
  'parseFloat',
])
export const globalCalls = new Set([
  'Number',
  'String',
  'Boolean',
  'isNaN',
  'isFinite',
  'parseInt',
  'parseFloat',
  'queueMicrotask',
  'setTimeout',
  'clearTimeout',
  'setInterval',
  'clearInterval',
  'setImmediate',
  'clearImmediate',
])
export const arrayMutations = new Set([
  'push',
  'pop',
  'reverse',
  'sort',
  'shift',
  'unshift',
  'splice',
  'fill',
])
export const collectionMutations = new Set(['set', 'add', 'delete', 'clear'])
export const bufferMutations = new Set([
  'copy',
  'write',
  'writeUInt8',
  'writeUInt16BE',
  'writeUInt16LE',
  'writeUInt32BE',
  'writeUInt32LE',
])
export const dateMutations = new Set([
  'setTime',
  'setMilliseconds',
  'setUTCMilliseconds',
  'setSeconds',
  'setUTCSeconds',
  'setMinutes',
  'setUTCMinutes',
  'setHours',
  'setUTCHours',
  'setDate',
  'setUTCDate',
  'setMonth',
  'setUTCMonth',
  'setFullYear',
  'setUTCFullYear',
])
export const builtinNewOps: readonly (readonly [string, string, boolean, boolean])[] = [
  ['Map', 'mapNew', false, false],
  ['Set', 'setNew', false, false],
  ['Date', 'date_new', false, false],
  ['RegExp', 'regex_new', true, false],
  ['Promise', 'promise_new', true, true],
  ['Uint8Array', 'uint8_new', true, false],
  ['URL', 'url_new', true, false],
  ['URLSearchParams', 'urlparams_new', true, false],
  ['TextEncoder', 'text_encoder_new', false, false],
  ['TextDecoder', 'text_decoder_new', true, false],
]
export const builtinInstanceKinds: readonly (readonly [string, string])[] = [
  ['Map', 'map'],
  ['Set', 'set'],
  ['Date', 'date'],
  ['RegExp', 'regexp'],
  ['Promise', 'promise'],
  ['Uint8Array', 'bytes'],
  ['URL', 'url'],
  ['URLSearchParams', 'search_params'],
  ['Array', 'array'],
]
export const builtinFunctionNames = new Set([
  'Error',
  'Array',
  'Map',
  'Set',
  'Object',
  'Date',
  'RegExp',
  'Promise',
  'Uint8Array',
  'Buffer',
  'URL',
  'URLSearchParams',
  'TextEncoder',
  'TextDecoder',
  'Number',
  'String',
  'Boolean',
  'isNaN',
  'isFinite',
  'parseInt',
  'parseFloat',
  'queueMicrotask',
  'setTimeout',
  'clearTimeout',
  'setInterval',
  'clearInterval',
  'setImmediate',
  'clearImmediate',
])
export const bareNewOnlyNames = [
  'Map',
  'Set',
  'Date',
  'Promise',
  'Uint8Array',
  'URL',
  'URLSearchParams',
  'TextEncoder',
  'TextDecoder',
] as const
export const throwingMethods = new Set([
  'repeat',
  'toFixed',
  'toString',
  'toISOString',
  'with',
  'sort',
  'toSorted',
  'replace',
  'replaceAll',
  'match',
  'matchAll',
  'search',
  'startsWith',
  'endsWith',
  'includes',
  'indexOf',
  'fill',
  'set',
  'copy',
  'write',
  'equals',
  'compare',
  'readUInt8',
  'readInt8',
  'readUInt16BE',
  'readUInt16LE',
  'readUInt32BE',
  'readUInt32LE',
  'readInt32BE',
  'readInt32LE',
  'writeUInt8',
  'writeUInt16BE',
  'writeUInt16LE',
  'writeUInt32BE',
  'writeUInt32LE',
  'flatMap',
  'reduceRight',
  'findLast',
  'findLastIndex',
  'append',
  'getAll',
  'get',
  'has',
  'delete',
  'forEach',
  'encode',
  'encodeInto',
  'decode',
  'update',
  'digest',
])

export const methods = new Set([
  'map',
  'filter',
  'reduce',
  'reduceRight',
  'forEach',
  'some',
  'every',
  'find',
  'findIndex',
  'findLast',
  'findLastIndex',
  'flat',
  'flatMap',
  'concat',
  'at',
  'slice',
  'substring',
  'includes',
  'startsWith',
  'endsWith',
  'indexOf',
  'lastIndexOf',
  'trim',
  'trimStart',
  'trimEnd',
  'trimLeft',
  'trimRight',
  'padStart',
  'padEnd',
  'repeat',
  'replace',
  'replaceAll',
  'match',
  'matchAll',
  'search',
  'test',
  'exec',
  'toUpperCase',
  'toLowerCase',
  'charAt',
  'charCodeAt',
  'codePointAt',
  'join',
  'push',
  'pop',
  'shift',
  'unshift',
  'splice',
  'toSpliced',
  'reverse',
  'toReversed',
  'sort',
  'toSorted',
  'fill',
  'with',
  'split',
  'toFixed',
  'toString',
  'valueOf',
  'getTime',
  'setTime',
  'toISOString',
  'toUTCString',
  'toJSON',
  'getTimezoneOffset',
  'getFullYear',
  'getUTCFullYear',
  'getMonth',
  'getUTCMonth',
  'getDate',
  'getUTCDate',
  'getDay',
  'getUTCDay',
  'getHours',
  'getUTCHours',
  'getMinutes',
  'getUTCMinutes',
  'getSeconds',
  'getUTCSeconds',
  'getMilliseconds',
  'getUTCMilliseconds',
  'setFullYear',
  'setUTCFullYear',
  'setMonth',
  'setUTCMonth',
  'setDate',
  'setUTCDate',
  'setHours',
  'setUTCHours',
  'setMinutes',
  'setUTCMinutes',
  'setSeconds',
  'setUTCSeconds',
  'setMilliseconds',
  'setUTCMilliseconds',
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
  'then',
  'catch',
  'finally',
  'resolve',
  'reject',
  'subarray',
  'copy',
  'write',
  'equals',
  'compare',
  'readUInt8',
  'readInt8',
  'readUInt16BE',
  'readUInt16LE',
  'readUInt32BE',
  'readUInt32LE',
  'readInt32BE',
  'readInt32LE',
  'writeUInt8',
  'writeUInt16BE',
  'writeUInt16LE',
  'writeUInt32BE',
  'writeUInt32LE',
  'isFile',
  'isDirectory',
  'isSymbolicLink',
  'append',
  'getAll',
  'encode',
  'encodeInto',
  'decode',
  'update',
  'digest',
])
