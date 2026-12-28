import { isAscii, isUtf8 } from 'node:buffer'
import events from 'node:events'
import util from 'node:util'
import v8 from 'node:v8'

function testBigIntCore() {
  const a = 123456789012345678901234567890n
  const b = 98765432109876543210987654321n
  const hex = 0xff_ffn
  const bin = 0b1010_0101n
  const oct = 0o77n
  console.log(a + b, a - b, hex, bin, oct)
  console.log(a * 2n, -17n / 5n, -17n % 5n, 2n ** 64n)
  console.log(0xf0n & 0x3cn, 0xf0n | 0x0fn, 0xffn ^ 0x0fn, ~0n, ~5n)
  console.log(1n << 40n, 1024n >> 3n, -5n >> 1n, -1n >> 1n)
  console.log(-a, typeof a, Boolean(0n), Boolean(1n), String(a), `${a}`, 'v=' + 42n)
  console.log((255n).toString(16), (-255n).toString(2), (42n).valueOf())
  console.log(
    1n === 1n,
    (1n as unknown) === 1,
    Object.is(0n, -0n),
    1n < 2,
    2n > 1.5,
    1n < 1.5,
    -2n < -1.5,
    1n < NaN,
    1n < Infinity,
    -1n > -Infinity,
  )
  console.log(
    BigInt('123456789012345678901234567890'),
    BigInt('  -42  '),
    BigInt('0x20'),
    BigInt(true),
    BigInt(false),
    BigInt(123),
    BigInt.asIntN(8, 255n),
    BigInt.asIntN(8, 128n),
    BigInt.asUintN(8, -1n),
    BigInt.asUintN(0, 123n),
  )

  let c = 10n
  const p1 = c++
  const p2 = ++c
  c += 5n
  c *= 2n
  console.log(p1, p2, c)

  const errs: string[] = []
  try {
    const x: unknown = 1n
    const y: unknown = 2
    void ((x as number) + (y as number))
  } catch (e) {
    errs.push((e as Error).name)
  }
  try {
    void (1n / 0n)
  } catch (e) {
    errs.push((e as Error).name)
  }
  try {
    void (2n ** -1n)
  } catch (e) {
    errs.push((e as Error).name)
  }
  try {
    const x: unknown = 1n
    void +(x as number)
  } catch (e) {
    errs.push((e as Error).name)
  }
  try {
    const x: unknown = 1n
    void ((x as number) >>> 1)
  } catch (e) {
    errs.push((e as Error).name)
  }
  try {
    JSON.stringify({ x: 1n })
  } catch (e) {
    errs.push((e as Error).name)
  }
  try {
    BigInt(1.5)
  } catch (e) {
    errs.push((e as Error).name)
  }
  try {
    BigInt('not-a-num')
  } catch (e) {
    errs.push((e as Error).name)
  }
  console.log(errs.join(','))

  const m = new Map<bigint, string>()
  m.set(100n, 'a')
  m.set(2n ** 80n, 'b')
  console.log(m.get(100n), m.get(2n ** 80n), m.has(99n))

  const t1 = process.hrtime.bigint()
  const t2 = process.hrtime.bigint()
  console.log(typeof t1, t2 >= t1, t1 > 0n)
}

function testSymbolCore() {
  const s1 = Symbol('alpha')
  const s2 = Symbol('alpha')
  const s3 = Symbol()
  const g1 = Symbol.for('shared')
  const g2 = Symbol.for('shared')
  console.log(
    typeof s1,
    s1 === s1,
    s1 === s2,
    g1 === g2,
    s1.description,
    s3.description,
    s1.toString(),
    s3.toString(),
    String(s1),
    Symbol.keyFor(g1),
    Symbol.keyFor(s1),
    Symbol.iterator.description,
    Symbol.dispose.description,
    Symbol.toStringTag.description,
  )

  let symPlusErr = ''
  try {
    const x: unknown = s1
    void ('' + (x as string))
  } catch (e) {
    symPlusErr = (e as Error).name
  }
  console.log(symPlusErr)

  const obj: Record<PropertyKey, unknown> = { a: 1, [s1]: 'v1' }
  obj[s2] = 'v2'
  console.log(
    obj[s1],
    obj[s2],
    Object.hasOwn(obj, s1),
    Object.keys(obj).join(','),
    Object.getOwnPropertySymbols(obj).length,
    JSON.stringify(obj),
    JSON.stringify(s1),
  )
  const assigned = Object.assign({}, obj)
  const spread = { ...obj }
  console.log(
    assigned[s1],
    Object.getOwnPropertySymbols(assigned).length,
    spread[s2],
    Object.getOwnPropertySymbols(spread).length,
  )

  // Custom [Symbol.iterator]
  const iterable = {
    [Symbol.iterator]: () => {
      let n = 10
      return {
        next: () => (n < 13 ? { value: n++, done: false } : { value: undefined, done: true }),
      }
    },
  }
  const seen: number[] = []
  for (const x of iterable) seen.push(x)
  console.log(seen.join(','), [...iterable].join(','), Array.from(iterable).join(','))

  // Real [Symbol.dispose] on events.addAbortListener
  const ac1 = new AbortController()
  let count1 = 0
  const d1 = events.addAbortListener(ac1.signal, () => {
    count1 += 1
  })
  d1[Symbol.dispose]()
  ac1.abort()

  const ac2 = new AbortController()
  let count2 = 0
  events.addAbortListener(ac2.signal, () => {
    count2 += 1
  })
  ac2.abort()
  console.log(count1, count2)
}

function testBufferAndBigIntTA() {
  // utf16le / ucs2
  const u16 = Buffer.from('AB中😀', 'utf16le')
  const ucs = Buffer.from('Hi', 'ucs2')
  console.log(
    u16.length,
    u16.toString('utf16le'),
    ucs.toString('ucs2'),
    Buffer.byteLength('AB中', 'utf16le'),
  )
  const wbuf = Buffer.alloc(6)
  const wn = wbuf.write('ABC', 0, 6, 'utf16le')
  console.log(wn, wbuf.toString('utf16le'))

  // swap16/32/64 & lastIndexOf
  const sw2 = Buffer.from([1, 2, 3, 4]).swap16()
  const sw4 = Buffer.from([1, 2, 3, 4, 5, 6, 7, 8]).swap32()
  const sw8 = Buffer.from([1, 2, 3, 4, 5, 6, 7, 8]).swap64()
  console.log(sw2.toString('hex'), sw4.toString('hex'), sw8.toString('hex'))

  const hay = Buffer.from('ab-cd-ab-ef')
  console.log(hay.lastIndexOf('ab'), hay.lastIndexOf('ab', 5), hay.lastIndexOf(0x61), hay.lastIndexOf('zz'))

  // signed int, float, double, 64-bit bigint
  const io = Buffer.alloc(32)
  io.writeInt8(-42, 0)
  io.writeInt16BE(-1234, 1)
  io.writeInt16LE(-5678, 3)
  io.writeInt32BE(-100000, 5)
  io.writeInt32LE(-200000, 9)
  io.writeFloatBE(1.5, 13)
  io.writeDoubleLE(3.25, 17)
  console.log(
    io.readInt8(0),
    io.readInt16BE(1),
    io.readInt16LE(3),
    io.readInt32BE(5),
    io.readInt32LE(9),
    io.readFloatBE(13),
    io.readDoubleLE(17),
  )

  const b64 = Buffer.alloc(16)
  b64.writeBigInt64BE(-9007199254740993n, 0)
  b64.writeBigUInt64LE(18446744073709551615n, 8)
  console.log(b64.readBigInt64BE(0), b64.readBigUInt64LE(8))
  console.log(
    isAscii(Buffer.from('abc')),
    isAscii(Buffer.from([0x80])),
    isUtf8(Buffer.from('你好')),
    isUtf8(Buffer.from([0xff, 0xfe])),
  )

  // BigInt64Array / BigUint64Array / DataView 64-bit
  const i64 = new BigInt64Array([-5n, 100n, 0n, -9007199254740995n])
  const u64 = BigUint64Array.of(1n, 18446744073709551615n, 42n)
  i64.sort()
  console.log(
    i64 instanceof BigInt64Array,
    u64 instanceof BigUint64Array,
    util.types.isBigInt64Array(i64),
    util.types.isBigUint64Array(u64),
    i64.join(','),
    u64.toSorted().join(','),
    i64.includes(-5n),
    u64.indexOf(42n),
  )
  const ab = new ArrayBuffer(16)
  const dv = new DataView(ab)
  dv.setBigInt64(0, -123456789012345n, false)
  dv.setBigUint64(8, 987654321098765n, true)
  console.log(dv.getBigInt64(0, false), dv.getBigUint64(8, true))
}

function testV8AndDeep() {
  const src = {
    u: undefined,
    n: null,
    b: true,
    num: 3.5,
    str: 'hello',
    big: 9007199254740999n,
    dt: new Date(1700000000000),
    arr: [1, 'x', 2n],
    map: new Map([['k', 7n]]),
    set: new Set([1n, 2n]),
    buf: Buffer.from('abc'),
    i64: new BigInt64Array([-1n, 2n]),
  }
  const bytes = v8.serialize(src)
  const out = v8.deserialize(bytes) as typeof src
  console.log(
    Buffer.isBuffer(bytes),
    out.u,
    out.n,
    out.b,
    out.num,
    out.str,
    out.big,
    out.dt.getTime(),
    out.arr[2],
    out.map.get('k'),
    out.set.has(2n),
    Buffer.from(out.buf).toString('utf8'),
    out.i64[0],
    out.i64[1],
    util.isDeepStrictEqual(123n, 123n),
    util.isDeepStrictEqual(123n, 124n),
    structuredClone(999n) === 999n,
  )

  let badDeser = false
  try {
    v8.deserialize(Buffer.from([0x00, 0x01]))
  } catch (e) {
    badDeser = e instanceof Error
  }
  let badSer = false
  try {
    v8.serialize(() => 1)
  } catch (e) {
    badSer = e instanceof Error
  }
  const hs = v8.getHeapStatistics()
  const spaces = v8.getHeapSpaceStatistics()
  console.log(
    badDeser,
    badSer,
    Object.keys(hs).length,
    typeof hs.used_heap_size,
    spaces.length > 0,
    Object.keys(spaces[0]).length,
    typeof v8.cachedDataVersionTag(),
  )
}

testBigIntCore()
testSymbolCore()
testBufferAndBigIntTA()
testV8AndDeep()

if (process.argv[2] === 'long') {
  for (let i = 0; i < 1000; i++) {
    const bi = BigInt(i) * 1000000000000000000n + 7n
    const sy = Symbol('s')
    const o: Record<PropertyKey, bigint> = { [sy]: bi }
    const buf = v8.serialize({ v: bi })
    const back = v8.deserialize(buf) as { v: bigint }
    if (o[sy] !== back.v) throw new Error('mismatch')
  }
  console.log('long-ok')
}
