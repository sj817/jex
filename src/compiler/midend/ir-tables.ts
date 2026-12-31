// Built-in constants, static calls and constructor tables.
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

export const typedArraySpecs: readonly (readonly [string, string, number])[] = [
  ['Int8Array', 'int8', 1],
  ['Uint8ClampedArray', 'uint8_clamped', 1],
  ['Int16Array', 'int16', 2],
  ['Uint16Array', 'uint16', 2],
  ['Int32Array', 'int32', 4],
  ['Uint32Array', 'uint32', 4],
  ['Float16Array', 'float16', 2],
  ['Float32Array', 'float32', 4],
  ['Float64Array', 'float64', 8],
  ['BigInt64Array', 'bigint64', 8],
  ['BigUint64Array', 'biguint64', 8],
]

export const mathCalls = new Set(
  'abs ceil floor trunc round sqrt pow min max sign sin cos tan asin acos atan atan2 sinh cosh tanh asinh acosh atanh exp expm1 log log1p log2 log10 cbrt hypot clz32 imul fround f16round random'.split(
    ' ',
  ),
)

export const jsonCalls = new Set(['parse', 'stringify', 'rawJSON', 'isRawJSON'])

export const objectCalls = new Set([
  'keys',
  'values',
  'entries',
  'fromEntries',
  'assign',
  'hasOwn',
  'is',
  'create',
  'defineProperty',
  'defineProperties',
  'getOwnPropertyNames',
  'getOwnPropertyDescriptor',
  'getOwnPropertyDescriptors',
  'getOwnPropertySymbols',
  'getPrototypeOf',
  'setPrototypeOf',
  'freeze',
  'isFrozen',
  'seal',
  'isSealed',
  'preventExtensions',
  'isExtensible',
  'groupBy',
])

export const mapStaticCalls = new Set(['groupBy'])

export const regexStaticCalls = new Set(['escape'])

export type RegexLitKind = 'test' | 'exec' | 'search' | 'replace' | 'split'

export const regexLitBuiltins: Readonly<Record<RegexLitKind, string>> = {
  test: 'regex_lit_test',
  exec: 'regex_lit_exec',
  search: 'regex_lit_search',
  replace: 'regex_lit_replace',
  split: 'regex_lit_split',
}

export const regexAotBuiltins: Readonly<Record<RegexLitKind, string>> = {
  test: 'regex_aot_test',
  exec: 'regex_aot_exec',
  search: 'regex_aot_search',
  replace: 'regex_aot_replace',
  split: 'regex_aot_split',
}

export const iteratorStaticCalls = new Set(['from'])

export const reflectCalls = new Set([
  'get',
  'set',
  'has',
  'deleteProperty',
  'ownKeys',
  'apply',
  'construct',
  'defineProperty',
  'getOwnPropertyDescriptor',
  'getPrototypeOf',
  'setPrototypeOf',
  'isExtensible',
  'preventExtensions',
])

export const navigatorProps = new Set([
  'hardwareConcurrency',
  'platform',
  'userAgent',
  'language',
  'languages',
])

export const bigintStaticCalls = new Set(['asIntN', 'asUintN'])

export const symbolStaticCalls = new Set(['for', 'keyFor'])

export const symbolWellKnown = new Set([
  'iterator',
  'asyncIterator',
  'toStringTag',
  'dispose',
  'asyncDispose',
  'hasInstance',
  'species',
  'toPrimitive',
])

export const errorSubclasses = [
  'Error',
  'TypeError',
  'RangeError',
  'SyntaxError',
  'ReferenceError',
  'URIError',
  'EvalError',
  'AggregateError',
  'SuppressedError',
] as const

export const arrayCalls = new Set(['isArray', 'from', 'fromAsync', 'of'])

export const stringCalls = new Set(['fromCharCode', 'fromCodePoint', 'raw'])

export const dateCalls = new Set(['now', 'parse', 'UTC'])

export const promiseCalls = new Set([
  'resolve',
  'reject',
  'try',
  'withResolvers',
  'all',
  'allSettled',
  'race',
  'any',
])

export const perfCalls = new Set([
  'now',
  'mark',
  'measure',
  'getEntries',
  'getEntriesByName',
  'getEntriesByType',
  'clearMarks',
  'clearMeasures',
])

export const urlCalls = new Set(['canParse', 'parse', 'createObjectURL', 'revokeObjectURL'])

export const responseCalls = new Set(['json', 'redirect', 'error'])

export const abortSignalCalls = new Set(['abort', 'timeout', 'any'])

export const arrayBufferCalls = new Set(['isView'])

export const consoleCalls = new Set([
  'error',
  'warn',
  'info',
  'debug',
  'assert',
  'time',
  'timeLog',
  'timeEnd',
  'dir',
  'count',
  'countReset',
  'group',
  'groupCollapsed',
  'groupEnd',
  'table',
  'clear',
  'trace',
  'dirxml',
])

export const globalCryptoCalls = new Set(['randomUUID', 'getRandomValues'])

export const subtleCalls = new Set([
  'digest',
  'generateKey',
  'importKey',
  'exportKey',
  'sign',
  'verify',
  'encrypt',
  'decrypt',
  'deriveBits',
  'deriveKey',
  'wrapKey',
  'unwrapKey',
])

export const webSocketConstants = new Map<string, number>([
  ['CONNECTING', 0],
  ['OPEN', 1],
  ['CLOSING', 2],
  ['CLOSED', 3],
])

export const uint8Calls = new Set(['from', 'of'])

export const bufferCalls = new Set([
  'alloc',
  'allocUnsafe',
  'allocUnsafeSlow',
  'from',
  'concat',
  'isBuffer',
  'isEncoding',
  'of',
  'byteLength',
  'compare',
  'copyBytesFrom',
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
  'BigInt',
  'Symbol',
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
  'fetch',
  'encodeURI',
  'decodeURI',
  'encodeURIComponent',
  'decodeURIComponent',
  'atob',
  'btoa',
  'escape',
  'unescape',
  'structuredClone',
])

export const throwingGlobalCalls = new Set([
  'BigInt',
  'Symbol',
  'queueMicrotask',
  'fetch',
  'encodeURI',
  'decodeURI',
  'encodeURIComponent',
  'decodeURIComponent',
  'atob',
  'btoa',
  'escape',
  'unescape',
  'structuredClone',
])

export {
  bareNewOnlyNames,
  builtinFunctionNames,
  builtinInstanceKinds,
  builtinNewOps,
  importedCtorNewOps,
  intlCtors,
  streamRoles,
  webStreamKinds,
} from './ir-tables-node.ts'
