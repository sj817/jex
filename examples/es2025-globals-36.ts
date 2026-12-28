import { constants, kStringMaxLength, resolveObjectURL, transcode } from 'node:buffer'
import { basename } from 'node:path'
import { Readable } from 'node:stream'
import { types } from 'node:util'
import { deserialize, serialize } from 'node:v8'

function tag(strings: readonly string[], ...vals: any[]) {
  const raw = (strings as any).raw as readonly string[]
  return `${Array.isArray(strings)}:${Object.isFrozen(strings)}:${Object.isFrozen(raw)}:${raw[0]}|${vals.join(',')}|${strings[1]}`
}

async function* asyncNums() {
  yield 10
  yield 20
  yield 30
}

async function main() {
  const r1 = Math.random()
  const r2 = Math.random()
  console.log('rand:', typeof r1, r1 >= 0 && r1 < 1, r2 >= 0 && r2 < 1, r1 !== r2)
  console.log(
    'f16:',
    Math.f16round(1.337),
    Math.f16round(65504),
    Math.f16round(65520),
    Object.is(Math.f16round(-0), -0),
  )

  const f16 = Float16Array.of(1.5, 2.25, -3.5)
  console.log(
    'f16arr:',
    Float16Array.BYTES_PER_ELEMENT,
    f16 instanceof Float16Array,
    types.isFloat16Array(f16),
    Object.prototype.toString.call(f16),
    f16[0],
    f16[1],
    f16[2],
  )
  const dv = new DataView(new ArrayBuffer(4))
  dv.setFloat16(0, 1.5, true)
  dv.setFloat16(2, -2.5, false)
  console.log('dv16:', dv.getFloat16(0, true), dv.getFloat16(2, false))

  const ab = new ArrayBuffer(4, { maxByteLength: 16 })
  ab.resize(8)
  const ab2 = ab.transfer(6)
  const ab3 = ab2.transferToFixedLength(4)
  console.log(
    'ab:',
    ab.detached,
    ab2.detached,
    ab3.resizable,
    ab3.byteLength,
    ab3.maxByteLength,
    deserialize(serialize(new Float16Array([1.5, 2.5])))[1],
  )

  const nums = [1, 2, 3, 4, 5]
  nums.copyWithin(0, 3, 5)
  console.log('copyWithin:', nums.join(','))

  const a1 = await Array.fromAsync(asyncNums(), async (x: number) => x + 1)
  const a2 = await Array.fromAsync([Promise.resolve(2), 4], (x: number, i: number) => x * (i + 1))
  const a3 = await Array.fromAsync(Readable.from(['hi', 'js']))
  console.log('fromAsync:', a1.join(','), a2.join(','), a3.join('+'))

  console.log(
    'numfmt:',
    (123.456).toExponential(2),
    (123.456).toExponential(),
    (123.456).toPrecision(4),
    (0.000000123).toPrecision(2),
  )

  const rawText = String.raw`a\n${7}b`
  const tagged = tag`hi\n${await Promise.resolve(9)}end`
  console.log(
    'str:',
    rawText,
    tagged,
    'abc'.isWellFormed(),
    'abc'.toWellFormed(),
    'abcdef'.substr(-3, 2),
  )

  console.log(
    'meta:',
    import.meta.url.startsWith('file:///'),
    import.meta.url.endsWith('/es2025-globals-36.ts'),
    basename(import.meta.filename),
    basename(import.meta.dirname),
  )

  const objUrl = URL.createObjectURL(new Blob(['hello-url'], { type: 'text/plain' }))
  const resolved = resolveObjectURL(objUrl)
  const text = resolved ? await resolved.text() : ''
  URL.revokeObjectURL(objUrl)
  const u16 = new Uint16Array([0x0102, 0x0304, 0x0506])
  const copied = Buffer.copyBytesFrom(u16, 1, 1)
  const tc = transcode(Buffer.from('hi€', 'utf8'), 'utf8', 'ascii')
  console.log(
    'buf:',
    objUrl.startsWith('blob:nodedata:'),
    text,
    resolveObjectURL(objUrl) === undefined,
    copied.toString('hex'),
    tc.toString('utf8'),
    kStringMaxLength === constants.MAX_STRING_LENGTH,
  )
}

await main()
