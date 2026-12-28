import { constants, kStringMaxLength, resolveObjectURL, transcode } from 'node:buffer'
import { basename } from 'node:path'
import { Readable } from 'node:stream'
import { types } from 'node:util'
import { deserialize, serialize } from 'node:v8'

function customTag(strings: readonly string[], ...vals: any[]) {
  const raw = (strings as any).raw as readonly string[]
  return `${Array.isArray(strings)}|${Object.isFrozen(strings)}|${Object.isFrozen(raw)}|${raw.join('/')}|${vals.join('+')}`
}

async function* genAsync() {
  yield 3
  yield 6
  yield 9
}

function testMathFloat16() {
  const r1 = Math.random()
  const r2 = Math.random()
  const okRand = typeof r1 === 'number' && r1 >= 0 && r1 < 1 && r2 >= 0 && r2 < 1 && r1 !== r2
  const f16Vals = [
    Math.f16round(1.337),
    Math.f16round(65504),
    Math.f16round(65520),
    Math.f16round(1e-8),
    Object.is(Math.f16round(-0), -0),
    Number.isNaN(Math.f16round(NaN)),
  ]
  const ta = Float16Array.from([1.5, -2.5, 3.25, 4.0])
  ta.copyWithin(0, 2, 4)
  const dv = new DataView(new ArrayBuffer(4))
  dv.setFloat16(0, 1.5, true)
  dv.setFloat16(2, -3.5, false)
  let rngErr = ''
  try {
    crypto.getRandomValues(new Float16Array(2))
  } catch (e: any) {
    rngErr = e.name
  }
  const rt = deserialize(serialize(Float16Array.of(0.5, -1.5)))
  return [
    okRand,
    f16Vals.join(','),
    Float16Array.BYTES_PER_ELEMENT,
    ta instanceof Float16Array,
    types.isFloat16Array(ta),
    Object.prototype.toString.call(ta),
    ta.join(','),
    dv.getFloat16(0, true),
    dv.getFloat16(2, false),
    rngErr,
    rt instanceof Float16Array,
    rt[0],
    rt[1],
  ].join('|')
}

function testArrayBufferResize() {
  const ab = new ArrayBuffer(4, { maxByteLength: 16 })
  const u8 = new Uint8Array(ab)
  u8[0] = 11
  u8[3] = 22
  const s1 = `${ab.resizable}:${ab.byteLength}:${ab.maxByteLength}`
  ab.resize(8)
  const s2 = `${ab.byteLength}:${ab.maxByteLength}:${new Uint8Array(ab)[0]}:${new Uint8Array(ab)[7]}`
  let rangeErr = ''
  try {
    ab.resize(20)
  } catch (e: any) {
    rangeErr = e.name
  }
  const rtAb = deserialize(serialize(ab))
  const sRt = `${rtAb.resizable}:${rtAb.byteLength}:${rtAb.maxByteLength}`
  const ab2 = ab.transfer(6)
  const s3 = `${ab.detached}:${ab.byteLength}:${ab.maxByteLength}:${ab2.resizable}:${ab2.byteLength}:${ab2.maxByteLength}`
  const ab3 = ab2.transferToFixedLength(4)
  let fixedErr = ''
  try {
    ab3.resize(2)
  } catch (e: any) {
    fixedErr = e.name
  }
  return `${s1}|${s2}|${rangeErr}|${sRt}|${s3}|${ab3.resizable}:${ab3.byteLength}:${ab3.maxByteLength}|${fixedErr}`
}

function testNumberStringMeta() {
  const exp = [
    (123.456).toExponential(),
    (123.456).toExponential(2),
    (0).toExponential(3),
    (0.000123).toExponential(1),
    (-12.5).toExponential(0),
    NaN.toExponential(200),
    Infinity.toExponential(2),
  ].join(',')
  const prec = [
    (123.456).toPrecision(4),
    (123.456).toPrecision(2),
    (0.000123).toPrecision(2),
    (0.000000123).toPrecision(2),
    (0).toPrecision(3),
    (123.456).toPrecision(),
  ].join(',')
  let expErr = ''
  try {
    ;(1).toExponential(101)
  } catch (e: any) {
    expErr = e.name
  }
  let precErr = ''
  try {
    ;(1).toPrecision(0)
  } catch (e: any) {
    precErr = e.name
  }
  const objFmt = {
    prefix: 'P:',
    tag(strings: readonly string[], v: any) {
      return `${this.prefix}${strings[0]}${v}${strings[1]}`
    },
  }
  const arr = [1, 2, 3, 4, 5]
  arr.copyWithin(1, 0, 3)
  const { url, dirname, filename } = import.meta
  return [
    exp,
    prec,
    expErr,
    precErr,
    String.raw`x\n${9}y`,
    String.raw({ raw: ['p\\t', 'q'] }, 5),
    customTag`a\n${1}b${2}c`,
    objFmt.tag`[${8}]`,
    'ok'.isWellFormed(),
    'ok'.toWellFormed(),
    'abcdef'.substr(2, 3),
    'abcdef'.substr(-2),
    'abcdef'.substr(1, 0),
    arr.join(','),
    url.startsWith('file:///'),
    basename(filename),
    basename(dirname),
  ].join('|')
}

async function testFromAsync() {
  const a1 = await Array.fromAsync(genAsync(), async (x: number, i: number) => x + i)
  const a2 = await Array.fromAsync([Promise.resolve(5), 10], (x: number) => x * 2)
  const a3 = await Array.fromAsync(Readable.from(['m', 'n']))
  const a4 = await Array.fromAsync({ length: 2, 0: Promise.resolve('a'), 1: 'b' } as any)
  let closed = false
  const src = {
    [Symbol.asyncIterator]() {
      let i = 0
      return {
        async next() {
          i += 1
          return { value: i, done: false }
        },
        async return() {
          closed = true
          return { value: undefined, done: true }
        },
      }
    },
  }
  let errMsg = ''
  try {
    await Array.fromAsync(src as any, () => {
      throw new Error('boom')
    })
  } catch (e: any) {
    errMsg = e.message
  }
  const taggedAsync = customTag`k\t${await Promise.resolve(42)}z`
  return `${a1.join(',')}|${a2.join(',')}|${a3.join(',')}|${a4.join(',')}|${closed}:${errMsg}|${taggedAsync}`
}

async function testBufferObjectUrl() {
  const blob = new Blob(['data-36'], { type: 'application/octet-stream' })
  const u = URL.createObjectURL(blob)
  const got = resolveObjectURL(u)
  const txt = got ? await got.text() : ''
  const mime = got ? got.type : ''
  URL.revokeObjectURL(u)
  const after = resolveObjectURL(u)
  let badUrlErr = ''
  try {
    URL.createObjectURL({} as any)
  } catch (e: any) {
    badUrlErr = e.name
  }
  const slow = Buffer.allocUnsafeSlow(4)
  slow.fill(0x61)
  const u16 = new Uint16Array([0x0102, 0x0304, 0x0506])
  const copied = Buffer.copyBytesFrom(u16, 1, 2)
  const t1 = transcode(Buffer.from('hi€', 'utf8'), 'utf8', 'utf16le')
  const t2 = transcode(t1, 'utf16le', 'utf8')
  const t3 = transcode(Buffer.from('hi€', 'utf8'), 'utf8', 'ascii')
  return [
    u.startsWith('blob:nodedata:'),
    txt,
    mime,
    after === undefined,
    badUrlErr,
    slow.toString('utf8'),
    copied.toString('hex'),
    t1.toString('hex'),
    t2.toString('utf8'),
    t3.toString('utf8'),
    kStringMaxLength,
    constants.MAX_STRING_LENGTH,
  ].join('|')
}

async function runOnce() {
  const s1 = testMathFloat16()
  const s2 = testArrayBufferResize()
  const s3 = testNumberStringMeta()
  const s4 = await testFromAsync()
  const s5 = await testBufferObjectUrl()
  return `${s1}\n${s2}\n${s3}\n${s4}\n${s5}`
}

const isLong = process.argv[2] === 'long'
const rounds = isLong ? 4 : 1
let last = ''
for (let i = 0; i < rounds; i++) last = await runOnce()
console.log(last)
