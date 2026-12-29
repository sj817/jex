import * as pathNs from 'node:path'

// 1. Expression-level assignments & sequence expressions
let size = 10.9
const masked = (size |= 0)
let a = 0
let b = 0
const chained = (a = b = 7)
const box: { count: number; label?: string } = { count: 2 }
const nextCount = (box.count += 5)
const defaulted = (box.label ??= 'jex')
let p1 = 0
let p2 = 0
const pair = ([p1, p2] = [3, 4])
const seqVal = ((a += 1), (b += 2), a * 10 + b)
console.log('assign:', masked, chained, a, b, nextCount, defaulted, pair.length, p1, p2, seqVal)

// 2. Named FunctionExpression self-recursion (zero ARC cycle)
const fact = function factorial(n: number): number {
  return n <= 1 ? 1 : n * factorial(n - 1)
}
const nestedFact = (n: number) => {
  const fn = function rec(k: number): number {
    return k <= 0 ? 0 : [k].map((x) => x + rec(x - 1))[0]
  }
  return fn(n)
}
console.log('namedFn:', fact(5), nestedFact(4))

// 3. Nested FunctionDeclaration hoisting & topological ordering & forward closure capture
function runNested(seed: number) {
  const base = seed * 2
  const first = compute(3)
  const makeTag = (s: string) => `${prefix}:${s}`
  const prefix = 'pkg'
  function compute(x: number): number {
    return combine(x) + base
  }
  function combine(v: number): number {
    return v <= 1 ? 1 : v + combine(v - 1)
  }
  return `${first}|${makeTag('ok')}`
}
console.log('nested:', runNested(5))

// 4. First-class global functions, static methods, process & module namespaces
const truthy = [0, 1, '', 'ok', null, undefined, false, true].filter(Boolean)
const nums = ['10', '20', '30'].map(Number)
const strs = [1, 2].map(String)
const isArr = Array.isArray
const procRef: any = process || {}
const { platform } = process
const nsObj: any = pathNs
const denoProbe = (globalThis as any).Deno?.noColor
console.log(
  'values:',
  truthy.join(','),
  nums.join(','),
  strs.join(','),
  isArr(nums),
  typeof procRef.platform === 'string',
  platform === procRef.platform,
  Boolean(procRef.stdout.isTTY && procRef.stdout.hasColors?.()),
  typeof nsObj.join === 'function',
  nsObj.join('a', 'b') === pathNs.join('a', 'b'),
  denoProbe === undefined,
)

// 5. new Array / Array(), built-in .prototype sentinels, hasOwnProperty & dynamic callable properties
const fixed = new Array(3)
const items = Array('x', 'y')
let badLen = ''
try {
  new Array(-1)
} catch (err) {
  badLen = err instanceof RangeError ? 'RangeError' : 'other'
}
const protoOk =
  Object.prototype === Object.prototype &&
  Object.prototype !== Array.prototype &&
  Number.prototype !== String.prototype &&
  Function.prototype !== Object.prototype
const rec: Record<string, any> = { a: 1 }
const hasOwn = `${rec.hasOwnProperty('a')},${rec.hasOwnProperty('b')}`

function makeStylist(tag: string) {
  return (s: string) => `[${tag}:${s}]`
}
const api = { bold: makeStylist('B') }
class Runner {
  _post: (v: number) => number
  constructor(fn?: (v: number) => number) {
    this._post = typeof fn === 'function' ? fn : (v: number) => v * 3
  }
  run(v: number) {
    return this._post(v)
  }
}
console.log(
  'extras:',
  fixed.length,
  fixed[0] === undefined,
  items.join('-'),
  badLen,
  protoOk,
  hasOwn,
  api.bold('hi'),
  new Runner().run(4),
)

// 6. RegExp Unicode property escapes
const reId = /\p{ID_Continue}\.\.\.[>\]]$/u
const reLetter = /^\p{L}+$/u
const reHex = /^[\p{ASCII_Hex_Digit}]+$/u
const reNotNum = /^\P{N}+$/u
console.log(
  'regex:',
  reId.test('<files...>'),
  reId.test('<file>'),
  reLetter.test('Hello'),
  reLetter.test('123'),
  reHex.test('deadBEEF09'),
  reNotNum.test('abc'),
  reNotNum.test('a1'),
)

// 7. Async expression-level assignment, sequence expression & nested function hoisting
async function runAsync() {
  let acc = 1
  const out = ((acc += await Promise.resolve(4)), (acc *= await Promise.resolve(3)))
  const tag = label(out)
  function label(n: number) {
    return `async:${n}`
  }
  return `${tag}:${acc}`
}
console.log(await runAsync())
