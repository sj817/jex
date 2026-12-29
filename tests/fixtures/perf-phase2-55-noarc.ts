// Perf Phase-2 (v0.1.0-alpha.55) --no-arc regression & correctness fixture.
// Strictly synchronous & read-only on collections (no property writes, no array mutations,
// no async/Promise/HTTP, no closures mutating captured vars).

// 1. Large (>20 keys) object literal PropIndex lookup + Object.keys/hasOwn.
function testLargeObjectLiteral(): string {
  const big = {
    k0: 0,
    k1: 10,
    k2: 20,
    k3: 30,
    k4: 40,
    k5: 50,
    k6: 60,
    k7: 70,
    k8: 80,
    k9: 90,
    k10: 100,
    k11: 110,
    k12: 120,
    k13: 130,
    k14: 140,
    k15: 150,
    k16: 160,
    k17: 170,
    k18: 180,
    k19: 190,
    k20: 200,
    k21: 210,
    k22: 220,
    k23: 230,
  } as Record<string, number>
  const keys = Object.keys(big)
  return [
    big.k0,
    big.k11,
    big.k23,
    big['k15'],
    big.missing === undefined,
    'k0' in big,
    'k12' in big,
    'k23' in big,
    'k99' in big,
    Object.hasOwn(big, 'k20'),
    Object.hasOwn(big, 'nope'),
    keys.length,
    keys[0],
    keys[12],
    keys[23],
  ].join('|')
}

// 2. JSON.stringify / JSON.parse fast path (plain 16-key, numeric keys, escapes, toJSON, replacer, space).
function testJsonNoArc(): string {
  const plain = {
    f0: 0,
    f1: 'v1',
    f2: 2,
    f3: 'v3',
    f4: 4,
    f5: 'v5',
    f6: 6,
    f7: 'v7',
    f8: 8,
    f9: 'v9',
    f10: 10,
    f11: 'v11',
    f12: 12,
    f13: 'v13',
    f14: 14,
    f15: 'v15',
    nested: { arr: [1, true, null, 'a"b\\c\n\t\r'] },
    skipUndef: undefined,
    skipFn: () => 1,
  }
  const s1 = JSON.stringify(plain)
  const p1 = JSON.parse(s1)
  const rt1 = `${p1.f0}:${p1.f15}:${p1.nested.arr[3] === 'a"b\\c\n\t\r'}:${'skipUndef' in p1}:${'skipFn' in p1}`

  const numOrder = JSON.stringify({ b: 1, '2': 'two', '1': 'one', a: 0, '10': 'ten', '0': 'zero' })
  const withToJson = JSON.stringify({
    item: {
      n: 7,
      toJSON(k: string) {
        return { k, v: this.n * 3 }
      },
    },
  })
  const repFn = JSON.stringify({ a: 1, b: 2, c: 3 }, (k, v) =>
    k === 'b' ? undefined : typeof v === 'number' ? v + 10 : v,
  )
  const repArr = JSON.stringify({ a: 1, b: 2, c: 3 }, ['c', 'a'])
  const spaced = JSON.stringify(JSON.stringify({ a: 1, b: [2] }, null, 2))
  return [rt1, numOrder, withToJson, repFn, repArr, spaced].join('|')
}

// 3. ArrayExtras: regex match (index/input/groups/keys) + tagged template .raw.
function tagRaw(strings: TemplateStringsArray, ...vals: unknown[]): string {
  return [
    strings.length,
    strings[0] === 'a\nb',
    strings.raw[0] === 'a\\nb',
    strings[1] === '\tc',
    strings.raw[1] === '\\tc',
    vals.join(','),
    Array.isArray(strings),
    Array.isArray(strings.raw),
    Object.isFrozen(strings),
    Object.isFrozen(strings.raw),
  ].join(':')
}

function testArrayExtrasNoArc(): string {
  const m = /(?<w>\w+)-(\d+)/.exec('pre foo-42 post')!
  const matchInfo = [
    m[0],
    m[1],
    m[2],
    m.index,
    m.input,
    m.groups?.w,
    Object.keys(m).join(','),
  ].join('/')
  return `${matchInfo}|${tagRaw`a\nb${42}\tc`}|${String.raw`a\nb${7}\t!`}`
}

// 4. ASCII & Unicode String fast paths.
function testStringsNoArc(): string {
  const s = '  Hello-JEX-55-World  '
  const core = s.trim()
  const ascii = [
    core.length,
    core[0],
    core[100] === undefined,
    core.charAt(6),
    core.at(-1),
    core.charCodeAt(0),
    core.slice(2, -1),
    core.substring(5, 1),
    core.indexOf('JEX'),
    'ababa'.lastIndexOf('ba'),
    core.includes('55'),
    core.startsWith('Hello'),
    core.endsWith('World'),
    core.split('-').join('/'),
    `'${s.trimStart()}'`,
    `'${s.trimEnd()}'`,
    'foo-bar-foo'.replace('foo', 'baz'),
    'foo-bar-foo'.replaceAll('foo', 'baz'),
    'already-lower'.toLowerCase(),
    core.toLowerCase(),
    'ALREADY-UPPER'.toUpperCase(),
    core.toUpperCase(),
    'ab'.repeat(3),
    'hi'.concat('-', '55'),
    String.fromCharCode(65),
    String.fromCharCode(65, 66, 67),
    core.toString() === core,
    core.valueOf() === core,
  ].join('|')

  const u = '你好😀世界'
  const ws = '\uFEFF\u00A0你好😀世界\u3000\u00A0'
  const uni = [
    u.length,
    u[0],
    u[4],
    u[100] === undefined,
    u.charAt(1),
    u.at(-1),
    u.charCodeAt(2),
    u.charCodeAt(3),
    u.codePointAt(2),
    u.slice(2, 4),
    u.substring(4, 6),
    u.indexOf('世'),
    u.lastIndexOf('好'),
    u.includes('世界'),
    u.startsWith('你好'),
    u.endsWith('世界'),
    u.split('😀').join('/'),
    ws.trim(),
    u.replace('😀', '[$&-$$]'),
    'a😀b😀c'.replaceAll('😀', '★'),
  ].join('|')

  return `${ascii}||${uni}`
}

// 5. Unboxed i32 / u32 / bit32 bitwise math edge cases.
function xorshiftImul(rounds: number): number {
  let x = 2463534242
  let acc = 0
  for (let i = 0; i < rounds; i++) {
    x ^= x << 13
    x ^= x >>> 17
    x ^= x << 5
    acc = (acc + Math.imul(x, 0x9e3779b1)) >>> 0
  }
  return acc >>> 0
}

function addWrapU32(a: number, b: number): number {
  return (a + b) >>> 0
}

function bit32EscapeSigned(seed: number, rounds: number): number {
  let x = seed | 0
  for (let i = 0; i < rounds; i++) {
    x ^= x << 13
    x ^= x >>> 17
    x ^= x << 5
  }
  x |= 0x80000000
  return x
}

function bit32EscapeBranch(seed: number, unsignedOut: boolean): number {
  let x = seed | 0
  x ^= x << 13
  x ^= x >>> 17
  x |= 0x80000000
  if (unsignedOut) {
    x = x >>> 0
  } else {
    x = x | 0
  }
  return x
}

function negZeroIdentity(v: number): number {
  return v * 1
}

function testBitwiseNoArc(): string {
  const nz = negZeroIdentity(-0)
  const negOne = -1
  const negFive = -5
  const fltPos = 1.9
  const fltNeg = -1.9
  const big4g = 4294967296
  const big4g1 = 4294967297
  return [
    xorshiftImul(1000),
    negOne >>> 0,
    negOne >> 1,
    negFive | 0,
    Object.is(nz, -0),
    1 / nz === -Infinity,
    Object.is(nz | 0, 0),
    Object.is(nz >>> 0, 0),
    fltPos | 0,
    fltNeg | 0,
    fltNeg >>> 0,
    Math.imul(0x7fffffff, 2),
    big4g | 0,
    big4g1 >>> 0,
    addWrapU32(0xffffffff, 2),
    Math.clz32(0),
    Math.clz32(16),
    Math.clz32(-1),
    bit32EscapeSigned(2463534242, 7),
    bit32EscapeBranch(2463534242, false),
    bit32EscapeBranch(2463534242, true),
  ].join('|')
}

// 6. Borrowed reads on if / ! / typeof / === / !== / == / != / switch.
function dynTypeof(v: unknown): string {
  return typeof v
}

function dynTruthy(v: unknown): string {
  const a = v ? 1 : 0
  const b = !v ? 0 : 1
  return `${a}${b}`
}

function switchDispatch(val: unknown, dynKey: string): string {
  switch (val) {
    case 0:
      return 'zero'
    case 1:
    case 2:
      return 'one-or-two'
    case 'alpha':
      return 'lit-alpha'
    case `${dynKey}-hit`:
      return 'comp-hit'
    case null:
      return 'nil'
    default:
      return 'other'
  }
}

function testBorrowedNoArc(): string {
  const sym = Symbol('na')
  const fn = () => 1
  const objA = { k: 1 }
  const objB = { k: 1 }

  const types = [
    dynTypeof(undefined),
    dynTypeof(null),
    dynTypeof(true),
    dynTypeof(42),
    dynTypeof('hi'),
    dynTypeof(10n),
    dynTypeof(sym),
    dynTypeof(fn),
    dynTypeof(objA),
    dynTypeof([1]),
  ].join(',')

  const truth = [
    dynTruthy(0),
    dynTruthy(-0),
    dynTruthy(NaN),
    dynTruthy(1),
    dynTruthy(''),
    dynTruthy('x'),
    dynTruthy(null),
    dynTruthy(undefined),
    dynTruthy(false),
    dynTruthy(true),
    dynTruthy(objA),
    dynTruthy(0n),
    dynTruthy(1n),
  ].join(',')

  const u: any = undefined
  const nl: any = null
  const z: any = 0
  const f: any = false
  const e: any = ''
  const nan: any = NaN
  const eqs = [
    nl === u,
    nl !== u,
    nl == u,
    nl != u,
    z === f,
    z == f,
    e == f,
    e == z,
    nl == z,
    u == f,
    nan === nan,
    nan !== nan,
    nan == nan,
    objA === objA,
    objA === objB,
    objA == objB,
    ('he' + 'llo') === 'hello',
    '42' == (42 as any),
  ]
    .map((b) => (b ? '1' : '0'))
    .join('')

  const sw = [
    switchDispatch(0, 'k'),
    switchDispatch(1, 'k'),
    switchDispatch(2, 'k'),
    switchDispatch('alpha', 'k'),
    switchDispatch('k-hit', 'k'),
    switchDispatch(null, 'k'),
    switchDispatch(undefined, 'k'),
  ].join(',')

  return [types, truth, eqs, sw].join('|')
}

// 7. Bounded-memory stress loop in --no-arc mode.
function runStressNoArc(rounds: number): number {
  let acc = 0
  for (let i = 0; i < rounds; i++) {
    const obj = {
      k0: i,
      k1: 1,
      k2: 2,
      k3: 3,
      k4: 4,
      k5: 5,
      k6: 6,
      k7: 7,
      k8: 8,
      k9: 9,
      k10: 10,
      k11: 11,
      k12: i + 12,
      k13: 13,
      k14: 14,
      k15: 15,
      k16: 16,
      k17: 17,
      k18: 18,
      k19: 19,
      k20: i + 20,
    }
    const m = /(?<w>\w+)-(\d+)/.exec(`item-${i}`)
    const s = JSON.stringify({ a: obj.k0, b: obj.k20, w: m?.groups?.w })
    const p = JSON.parse(s)
    acc = (acc + p.a + p.b + xorshiftImul(10)) >>> 0
  }
  return acc >>> 0
}

const isLong = process.argv[2] === 'long'
console.log('PROP-NA:', testLargeObjectLiteral())
console.log('JSON-NA:', testJsonNoArc())
console.log('ARR-EXT-NA:', testArrayExtrasNoArc())
console.log('STR-NA:', testStringsNoArc())
console.log('BIT-NA:', testBitwiseNoArc())
console.log('BORROW-NA:', testBorrowedNoArc())
console.log('STRESS-NA:', runStressNoArc(isLong ? 150 : 5))
