import { constants, kStringMaxLength, resolveObjectURL, transcode } from 'node:buffer'
import { basename } from 'node:path'
import { types } from 'node:util'

function tag(strings: readonly string[], v: number) {
  const raw = (strings as any).raw as readonly string[]
  return `${Array.isArray(strings)}:${Object.isFrozen(strings)}:${raw[0]}#${v}#${strings[1]}`
}

function runOnce() {
  const r = Math.random()
  const f16 = Float16Array.of(1.5, -2.25, 3.5)
  const dv = new DataView(f16.buffer)
  const ab = new ArrayBuffer(4, { maxByteLength: 12 })
  const u16 = new Uint16Array([0x0102, 0x0304])
  const copied = Buffer.copyBytesFrom(u16, 1, 1)
  const slow = Buffer.allocUnsafeSlow(2)
  const tc = transcode(Buffer.from('hi€', 'utf8'), 'utf8', 'ascii')
  const url = URL.createObjectURL(new Blob(['ok'], { type: 'text/plain' }))
  const resolved = resolveObjectURL(url)
  const rInfo = resolved ? `${resolved.size}:${resolved.type}` : 'none'
  URL.revokeObjectURL(url)
  return [
    r >= 0 && r < 1,
    Math.f16round(1.337),
    Float16Array.BYTES_PER_ELEMENT,
    f16 instanceof Float16Array,
    types.isFloat16Array(f16),
    f16.toSorted().join(','),
    dv.getFloat16(0, true),
    ab.resizable,
    ab.byteLength,
    ab.maxByteLength,
    (123.456).toExponential(2),
    (123.456).toPrecision(4),
    String.raw`a\n${5}b`,
    tag`x\t${7}y`,
    'abc'.isWellFormed(),
    'abc'.toWellFormed(),
    'abcdef'.substr(-3, 2),
    import.meta.url.startsWith('file:///'),
    basename(import.meta.filename),
    basename(import.meta.dirname),
    url.startsWith('blob:nodedata:'),
    rInfo,
    resolveObjectURL(url) === undefined,
    copied.toString('hex'),
    slow.length,
    tc.toString('utf8'),
    kStringMaxLength === constants.MAX_STRING_LENGTH,
  ].join('|')
}

const rounds = process.argv[2] === 'long' ? 4 : 1
let out = ''
for (let i = 0; i < rounds; i++) out = runOnce()
console.log(out)
