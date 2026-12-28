// Comprehensive read-only Buffer, Uint8Array, and performance.now() test (ARC and --no-arc).
const mode = process.argv[2]
if (mode === 'unbound') {
  const b: any = Buffer.from('abc')
  console.log(b.subarray)
}

function catchName(fn: () => any): string {
  try {
    fn()
    return 'ok'
  } catch (e: any) {
    return e.name
  }
}

// Metadata, instanceof, Buffer.isBuffer, performance.now().
const b1 = Buffer.from('Hello 世界😊', 'utf8')
const u1 = new Uint8Array([1, 257, -1, 0])
const t0 = performance.now()
const t1 = performance.now()
console.log(
  'meta',
  typeof Buffer,
  typeof Uint8Array,
  typeof performance,
  b1 instanceof Buffer,
  b1 instanceof Uint8Array,
  u1 instanceof Buffer,
  u1 instanceof Uint8Array,
  Buffer.isBuffer(b1),
  Buffer.isBuffer(u1),
  Array.isArray(b1),
  t0 >= 0,
  t1 >= t0,
)

// Encodings roundtrip: utf8 (including lossy), hex, base64, base64url, latin1, ascii.
const hexStr = b1.toString('hex')
const b64Str = b1.toString('base64')
const b64uStr = b1.toString('base64url')
const fromHex = Buffer.from(hexStr, 'hex')
const fromB64 = Buffer.from(b64Str, 'base64')
const fromB64u = Buffer.from(b64uStr, 'base64url')
const latin = Buffer.from('café', 'latin1')
const ascii = Buffer.from([0x41, 0xc2, 0x43])
const lossy = Buffer.from([0xff, 0x41, 0xfe])
console.log(
  'enc',
  b1.length,
  b1.byteLength,
  b1.byteOffset >= 0,
  fromHex.toString('utf8'),
  fromHex.equals(b1),
  fromB64.equals(b1),
  fromB64u.equals(b1),
  latin.toString('latin1'),
  latin.toString('hex'),
  ascii.toString('ascii'),
  lossy.toString('utf8'),
  String(Buffer.from('ok')),
  String(u1),
)

// Buffer.alloc, allocUnsafe, concat, byteLength, compare.
const allocZero = Buffer.alloc(4)
const allocNum = Buffer.alloc(4, 0x2a)
const allocStr = Buffer.alloc(5, 'ab')
const allocHex = Buffer.alloc(4, 'ff01', 'hex')
const allocUnsafe = Buffer.allocUnsafe(3)
const cat1 = Buffer.concat([Buffer.from('ab'), new Uint8Array([99, 100])])
const cat2 = Buffer.concat([Buffer.from('abcd'), Buffer.from('ef')], 3)
const cat3 = Buffer.concat([Buffer.from('ab')], 4)
console.log(
  'static',
  allocZero.toString('hex'),
  allocNum.toString('hex'),
  allocStr.toString('utf8'),
  allocHex.toString('hex'),
  allocUnsafe.length,
  cat1.toString('utf8'),
  cat2.toString('utf8'),
  cat3.toString('hex'),
  Buffer.byteLength('你好😊', 'utf8'),
  Buffer.byteLength('48656c6c6f', 'hex'),
  Buffer.byteLength(b64Str, 'base64'),
  Buffer.byteLength(b1),
  Buffer.compare(Buffer.from('abc'), Buffer.from('abd')),
  Buffer.compare(Buffer.from('abc'), Buffer.from('abc')),
  Buffer.compare(Buffer.from('abd'), Buffer.from('abc')),
)

// Uint8Array constructors, from/of, indexing, slice/subarray, search, iterators, Object/JSON.
const uFrom = Uint8Array.from([1, 2, 3], (x, i) => x * 10 + i)
const uOf = Uint8Array.of(5, 260, -1)
const uCopy = new Uint8Array(Buffer.from('AB'))
const subBase = Buffer.from('abcdef')
const sub = subBase.subarray(1, 4)
const uSub = new Uint8Array([10, 20, 30, 40]).subarray(1, 3)
const sl = uOf.slice(1)
const hay = Buffer.from('hello world hello')
let iterSum = 0
for (const b of uOf) iterSum += b
console.log(
  'u8',
  u1.join('-'),
  uFrom.join(','),
  uOf.join(','),
  uCopy.join(','),
  sub.toString('utf8'),
  sub.byteOffset - subBase.byteOffset,
  uSub.byteOffset,
  sl.join(','),
  u1.at(-1),
  u1[0],
  u1[99],
  hay.indexOf('world'),
  hay.indexOf('hello', 1),
  hay.indexOf(0x77),
  hay.indexOf(Buffer.from('orl')),
  hay.includes('world'),
  hay.includes('xyz'),
  iterSum,
  JSON.stringify([...uOf.keys()]),
  JSON.stringify([...uOf.values()]),
  JSON.stringify([...uOf.entries()]),
  JSON.stringify(Object.keys(uOf)),
  Object.hasOwn(uOf, '0'),
  Object.hasOwn(uOf, '9'),
  Object.hasOwn(uOf, 'length'),
  JSON.stringify(Buffer.from([1, 2, 3])),
  JSON.stringify(new Uint8Array([1, 2, 3])),
)

// Multi-byte integer reads (BE / LE / signed / unsigned).
const numBuf = Buffer.from([0x01, 0x02, 0x80, 0xff, 0x12, 0x34, 0x56, 0x78])
console.log(
  'ints',
  numBuf.readUInt8(2),
  numBuf.readInt8(2),
  numBuf.readUInt16BE(0),
  numBuf.readUInt16LE(0),
  numBuf.readUInt32BE(4),
  numBuf.readUInt32LE(4),
  numBuf.readInt32BE(2),
  numBuf.readInt32LE(2),
)

// Catchable errors & shadowing.
console.log(
  'errs',
  catchName(() => Buffer.alloc(-1)),
  catchName(() => Buffer.alloc('bad' as any)),
  catchName(() => Buffer.from('abc', 'unknown' as any)),
  catchName(() => new Uint8Array(-2)),
  catchName(() => Buffer.concat('bad' as any)),
  catchName(() => Buffer.compare(1 as any, 2 as any)),
  catchName(() => numBuf.readUInt32BE(6)),
  catchName(() => numBuf.readUInt16LE(-1)),
)
{
  const Buffer = (s: string) => 'shadow-b:' + s
  const Uint8Array = (n: number) => n * 3
  console.log('shadow', Buffer('ok'), Uint8Array(4))
}

// Memory stress loop for both ARC and --no-arc.
const rounds = mode === 'long' ? 10000 : 25
let acc = 0
for (let i = 0; i < rounds; i++) {
  const b = Buffer.from('item-' + i, 'utf8')
  const h = b.toString('hex')
  const r = Buffer.from(h, 'hex')
  const u = new Uint8Array(r)
  acc += u.length + u[0]
}
console.log('stress', acc)
