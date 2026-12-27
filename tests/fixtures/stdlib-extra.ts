function shadow(Number: any, String: any, Boolean: any, parseInt: any, isNaN: any) {
  console.log(Number.v, String.v, Boolean.v, parseInt.v, isNaN.v)
}
shadow({ v: 1 }, { v: 2 }, { v: 3 }, { v: 4 }, { v: 5 })

console.log(
  typeof Number,
  typeof String,
  typeof Boolean,
  typeof isNaN,
  typeof isFinite,
  typeof parseInt,
  typeof parseFloat,
)
console.log(
  Number.MAX_SAFE_INTEGER,
  Number.MIN_SAFE_INTEGER,
  Number.POSITIVE_INFINITY,
  Number.NEGATIVE_INFINITY,
  Number.isNaN(Number.NaN),
  Number.EPSILON > 0,
  Number.MAX_VALUE > 1e300,
  Number.MIN_VALUE > 0,
)

console.log(
  Number(),
  Number(''),
  Number('  \u3000 42 \n'),
  Number('0xff'),
  Number('0b1010'),
  Number('0o77'),
  Number('-0x10'),
  Number('1_000'),
  Number('Infinity'),
  Number('-Infinity'),
  Object.is(Number('-0'), -0),
  Number(true),
  Number(false),
  Number(null),
  Number(undefined),
)
console.log(
  String(),
  String(42),
  String(-0),
  String(null),
  String(undefined),
  String(true),
  Boolean(),
  Boolean(0),
  Boolean('0'),
  Boolean(''),
  Boolean({}),
)
console.log(
  isNaN('abc' as any),
  isNaN('42' as any),
  Number.isNaN('abc'),
  Number.isNaN(NaN),
  isFinite('42' as any),
  isFinite(Infinity),
  Number.isFinite('42'),
  Number.isFinite(42),
  Number.isInteger(4.0),
  Number.isInteger(4.5),
  Number.isInteger(Infinity),
  Number.isInteger('4'),
  Number.isSafeInteger(9007199254740991),
  Number.isSafeInteger(9007199254740992),
)
console.log(
  parseInt('  42px'),
  parseInt('0x10'),
  parseInt('0x10', 16),
  parseInt('10', 16),
  parseInt('08'),
  parseInt('z', 36),
  parseInt('10', 1),
  parseInt('10', 37),
  Object.is(parseInt('-0'), -0),
  Number.parseInt('101', 2),
)
console.log(
  parseFloat('  -3.14xyz'),
  parseFloat('12e+abc'),
  parseFloat('.5'),
  parseFloat('Infinity!'),
  parseFloat('-Infinity'),
  parseFloat('abc'),
  Object.is(parseFloat('-0'), -0),
  Number.parseFloat('2.5e2'),
)
console.log(
  (123.456).toFixed(),
  (1.005).toFixed(2),
  (-0).toFixed(2),
  (-0.001).toFixed(2),
  NaN.toFixed(2),
  Infinity.toFixed(1),
  (1e22).toFixed(2),
)
console.log(
  (255).toString(16),
  (-10).toString(2),
  (0.5).toString(2),
  (10.25).toString(16),
  (-0).toString(),
  (35).toString(36),
  true.toString(),
  'ok'.toString(),
)
console.log(
  Math.clz32(1),
  Math.clz32(0),
  Math.imul(0xffffffff, 5),
  Math.cbrt(27),
  Math.cbrt(-8),
  Math.hypot(),
  Math.hypot(3, 4),
  Math.hypot(3, 4, 12),
  Math.hypot(Infinity, NaN),
  Math.fround(1.5),
  Math.expm1(0),
  Math.log1p(0),
  Math.tan(0),
  Math.asin(0),
  Math.acos(1),
  Math.atan(0),
  Math.atan2(0, 1),
  Math.sinh(0),
  Math.cosh(0),
  Math.tanh(0),
  Math.asinh(0),
  Math.acosh(1),
  Math.atanh(0),
)

console.log(
  `'${'  hi  '.trimStart()}'`,
  `'${'  hi  '.trimEnd()}'`,
  `'${'  hi  '.trimLeft()}'`,
  `'${'  hi  '.trimRight()}'`,
  '7'.padStart(3, '0'),
  '7'.padEnd(4, 'ab'),
  '7'.padStart(3),
  'abc'.padStart(2, '0'),
  'a'.padStart(3, ''),
  'ab'.repeat(3),
  'ab'.repeat(0),
  ''.repeat(5).length,
)
console.log(
  'abca'.lastIndexOf('a'),
  'abca'.lastIndexOf('a', 2),
  'abca'.lastIndexOf('a', NaN),
  'abca'.lastIndexOf('a', -5),
  'ab'.lastIndexOf('', 1),
  'hi'.concat(' ', 'Jex', 11),
  'a😊b'.codePointAt(0),
  'a😊b'.codePointAt(1),
  'a😊b'.codePointAt(2),
  'a😊b'.codePointAt(9),
)
let savedOrig = ''
console.log(
  'foo-bar-foo'.replace('foo', 'baz'),
  'foo-bar-foo'.replaceAll('foo', 'baz'),
  'abc'.replace('b', "[$&|$$|$`|$']"),
  'ab'.replace('', '-'),
  'ab'.replaceAll('', '-'),
  ''.replaceAll('', '-'),
  ('x' + '1-2').replaceAll('-', (m, off, full) => {
    savedOrig = full
    return `[${m}@${off}]`
  }),
  savedOrig,
)
console.log(
  String.fromCharCode(65, 0x4e2d, 0xd83d, 0xde0a),
  String.fromCodePoint(65, 0x4e2d, 0x1f60a),
)

const nested = [1, [2, [3, [4]]]]
console.log(
  [1, 2].concat(3, [4, 5], [[6]]).length,
  [1, 2].concat([3, 4], 5).join(','),
  nested.flat().length,
  nested.flat(0).length,
  nested.flat(2).length,
  nested.flat(Infinity).join(','),
  [1, 2, 3].flatMap((x) => (x === 2 ? [] : [x, x * 10])).join(','),
  ['a', 'b', 'c'].reduceRight((acc, x) => acc + x),
  ['a', 'b'].reduceRight((acc, x) => acc + x, '>'),
  [1, 4, 3, 4, 2].findLast((x) => x > 2),
  [1, 4, 3, 4, 2].findLastIndex((x) => x > 2),
  [1, 2, 3, 2, 1].lastIndexOf(2),
  [1, 2, 3, 2, 1].lastIndexOf(2, 2),
  [1, 2, 3, 2, 1].lastIndexOf(2, -3),
  [NaN].lastIndexOf(NaN),
)
const stableRows = [
  { k: 2, id: 'a' },
  { k: 1, id: 'b' },
  { k: 2, id: 'c' },
  { k: 1, id: 'd' },
  { k: 2, id: 'e' },
]
const sortedRows = stableRows.toSorted((a, b) => a.k - b.k)
console.log(
  [10, 2, undefined, 1, undefined, 20].toSorted().map((x) => String(x)).join(','),
  sortedRows.map((r) => `${r.k}:${r.id}`).join('|'),
  stableRows[0].id,
  [1, 2, 3].toReversed().join(','),
  [1, 2, 3, 4].toSpliced(1, 2, 9, 8).join(','),
  [10, 20, 30].with(-1, 99).join(','),
)

function catchName(fn: () => any) {
  try {
    fn()
    return 'none'
  } catch (e: any) {
    return `${e instanceof Error}:${e.name}`
  }
}
console.log(
  catchName(() => (1).toFixed(-1)),
  catchName(() => (1).toFixed(101)),
  catchName(() => (1).toString(1)),
  catchName(() => (1).toString(37)),
  catchName(() => 'a'.repeat(-1)),
  catchName(() => 'a'.repeat(Infinity)),
  catchName(() => String.fromCodePoint(-1)),
  catchName(() => String.fromCodePoint(1.5)),
  catchName(() => String.fromCodePoint(0x110000)),
  catchName(() => [1, 2].with(5, 0)),
  catchName(() => [1, 2].with(-3, 0)),
  catchName(() => [1, 2].toSorted(123 as any)),
)

try {
  [1, 2, 3].flatMap((x) => {
    if (x === 2) throw new Error('stop-flatMap')
    return [{ x }]
  })
} catch (e: any) {
  console.log(e.message)
}
try {
  [3, 1, 2].toSorted((a, b) => {
    if (a === 1 || b === 1) throw new Error('stop-sort')
    return a - b
  })
} catch (e: any) {
  console.log(e.message)
}
try {
  'a-b-c'.replaceAll('-', (_m, off) => {
    if (off === 3) throw new Error('stop-replace')
    return ':'
  })
} catch (e: any) {
  console.log(e.message)
}

const count = process.argv[2] === 'long' ? 10000 : 2
let last = ''
for (let i = 0; i < count; i++) {
  const arr = [i, [i + 1]].flat().toReversed()
  last = String(arr[0]).padStart(5, '0').replace('0', '#')
}
console.log(last)

if (process.argv[2] === 'surrogate-cp') console.log(String.fromCodePoint(0xd800))
if (process.argv[2] === 'empty-rr') console.log([].reduceRight((a: any, b: any) => a + b))
