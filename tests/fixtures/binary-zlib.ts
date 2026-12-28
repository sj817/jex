import { Buffer as NBuf, Blob as NBlob, File as NFile, atob as natob, btoa as nbtoa, kMaxLength } from 'node:buffer'
import { execFileSync, execSync, spawnSync } from 'node:child_process'
import { join } from 'node:path'
import { performance as perfMod } from 'node:perf_hooks'
import util from 'node:util'
import zlib, {
  crc32,
  deflateRawSync,
  deflateSync,
  gunzipSync,
  gzipSync,
  inflateRawSync,
  inflateSync,
  unzipSync,
} from 'node:zlib'

function testBinaryViews() {
  const ab = new ArrayBuffer(16)
  console.log(
    ab instanceof ArrayBuffer,
    ab.byteLength,
    ab.slice(2, 10).byteLength,
    ab.slice(-4).byteLength,
    ArrayBuffer.isView(ab),
  )

  const src = new Uint8Array([0x01, 0x02, 0x03, 0x04, 0x00, 0x00, 0x00, 0x40])
  const dv = new DataView(src.buffer)
  console.log(
    dv instanceof DataView,
    dv.byteLength,
    dv.byteOffset,
    dv.buffer instanceof ArrayBuffer,
    ArrayBuffer.isView(dv),
    dv.getInt8(0),
    dv.getUint8(3),
    dv.getInt16(0, false),
    dv.getUint16(0, true),
    dv.getInt32(0, false),
    dv.getUint32(0, true),
    dv.getFloat32(4, true),
  )

  const dvSub = new DataView(src.buffer, 2, 4)
  console.log(dvSub.byteOffset, dvSub.byteLength, dvSub.getUint16(0, false))

  try {
    dv.getInt32(6, false)
    console.log('missed-oob')
  } catch (e: any) {
    console.log(e instanceof Error, e.name)
  }

  const i8 = Int8Array.of(127, 128, -129, 0)
  const u8c = Uint8ClampedArray.of(-5, 0.5, 1.5, 2.5, 300)
  const i16 = Int16Array.from([-32768, 32767, 40000])
  const u16 = Uint16Array.of(0, 65535, -1)
  const i32 = Int32Array.of(-1, 0, 2147483647)
  const u32 = Uint32Array.of(0, -1, 42)
  const f32 = Float32Array.of(1.5, -2.25)
  const f64 = Float64Array.from([3.25, -0.5], (x: number) => x * 2)

  console.log(
    Int8Array.BYTES_PER_ELEMENT,
    Uint8Array.BYTES_PER_ELEMENT,
    Int16Array.BYTES_PER_ELEMENT,
    Int32Array.BYTES_PER_ELEMENT,
    Float64Array.BYTES_PER_ELEMENT,
    i8.BYTES_PER_ELEMENT,
    f64.BYTES_PER_ELEMENT,
  )
  console.log(
    i8 instanceof Int8Array,
    u8c instanceof Uint8ClampedArray,
    i16 instanceof Int16Array,
    u16 instanceof Uint16Array,
    i32 instanceof Int32Array,
    u32 instanceof Uint32Array,
    f32 instanceof Float32Array,
    f64 instanceof Float64Array,
    Array.isArray(i32),
  )
  console.log(i8.join(','), u8c.join(','), i16.join(','), u16.join(','))
  console.log(i32.join(','), u32.join(','), f32.join(','), f64.join(','))
  console.log(
    i32.length,
    i32.byteLength,
    i32.byteOffset,
    i32.at(-1),
    i32.indexOf(0),
    i32.includes(2147483647),
    i32.slice(1).join(','),
    i32.subarray(1, 3).byteOffset,
  )

  const spread: number[] = [...i8]
  let sum = 0
  for (const n of i32) sum += n
  console.log(
    spread.join('|'),
    sum,
    Object.keys(i8).join(','),
    JSON.stringify(u8c),
    util.types.isTypedArray(i32),
    util.types.isArrayBufferView(dv),
    util.types.isUint8Array(i32),
    util.isDeepStrictEqual(Int16Array.of(1, 2), new Int16Array([1, 2])),
    util.isDeepStrictEqual(Int16Array.of(1, 2), Uint16Array.of(1, 2)),
  )

  const clonedAb = structuredClone(src.buffer)
  const clonedTa = structuredClone(i32)
  const clonedDv = structuredClone(dvSub)
  console.log(
    clonedAb instanceof ArrayBuffer,
    clonedAb.byteLength,
    clonedTa instanceof Int32Array,
    clonedTa.join(','),
    clonedDv instanceof DataView,
    clonedDv.getUint16(0, false),
  )

  const fromAb = new Uint8Array(src.buffer, 1, 3)
  const bufFromAb = Buffer.from(src.buffer, 1, 3)
  const bufFromTa = Buffer.from(i8)
  console.log(fromAb.join(','), bufFromAb.toString('hex'), bufFromTa.length)

  try {
    new Int32Array(ab, 2)
    console.log('missed-align')
  } catch (e: any) {
    console.log(e instanceof Error, e.name)
  }
}

function testBlobAndBufferMod() {
  const b = new Blob(['hello ', new Uint8Array([119, 111, 114, 108, 100])], {
    type: 'TEXT/PLAIN',
  })
  const b2 = b.slice(0, 5, 'text/x')
  const f = new File(['abc'], 'note.txt', { type: 'text/plain', lastModified: 1700000000000 })
  const clonedBlob = structuredClone(b)
  console.log(
    b instanceof Blob,
    b instanceof File,
    b.size,
    b.type,
    b2.size,
    b2.type,
    clonedBlob instanceof Blob,
    clonedBlob.size,
    f instanceof File,
    f instanceof Blob,
    f.name,
    f.lastModified,
    f.size,
  )
  const nb = new NBlob(['ok'])
  const nf = new NFile(['x'], 'a.txt', { lastModified: 1 })
  console.log(
    NBuf.from('hi').toString('hex'),
    nb.size,
    nf.name,
    natob(nbtoa('Jex!')),
    kMaxLength > 0,
  )
}

function testZlib() {
  const text = 'Jex native zlib compression test! '.repeat(20)
  const gz = gzipSync(text)
  const def = deflateSync(text)
  const raw = deflateRawSync(text)
  console.log(
    Buffer.isBuffer(gz),
    gz.length < text.length,
    gunzipSync(gz).toString('utf8') === text,
    inflateSync(def).toString('utf8') === text,
    inflateRawSync(raw).toString('utf8') === text,
    unzipSync(gz).toString('utf8') === text,
    unzipSync(def).toString('utf8') === text,
    gunzipSync(gzipSync('')).toString('utf8') === '',
    zlib.inflateSync(zlib.deflateSync(text, { level: 9 })).toString('utf8') === text,
  )

  const c1 = crc32('hello world')
  const c2 = crc32(Buffer.from('hello world'))
  const c3 = crc32('world', crc32('hello '))
  console.log(c1, c1 === c2, c1 === c3, crc32(''))

  try {
    gunzipSync(Buffer.from('not-valid-gzip'))
    console.log('missed-zlib-err')
  } catch (e: any) {
    console.log(e instanceof Error, e.name)
  }
}

function testChildSyncAndPerf() {
  const cmd =
    process.platform === 'win32'
      ? join(process.env.SystemRoot ?? 'C:\\Windows', 'System32', 'cmd.exe')
      : '/bin/sh'
  const echoArgs =
    process.platform === 'win32' ? ['/d', '/c', 'echo', 'cp-sync-ok'] : ['-c', 'echo cp-sync-ok']
  const outBuf = execFileSync(cmd, echoArgs)
  const outStr = execFileSync(cmd, echoArgs, { encoding: 'utf8' })
  const res = spawnSync(cmd, echoArgs, { encoding: 'utf8' })
  const failArgs = process.platform === 'win32' ? ['/d', '/c', 'exit', '7'] : ['-c', 'exit 7']
  const failRes = spawnSync(cmd, failArgs, { encoding: 'utf8' })
  const exOut = execSync('echo exec-sync-ok', { encoding: 'utf8' })
  console.log(
    Buffer.isBuffer(outBuf),
    outBuf.toString('utf8').trim(),
    outStr.trim(),
    res.status,
    res.signal,
    res.pid > 0,
    res.stdout.trim(),
    failRes.status,
    exOut.trim(),
  )

  try {
    execFileSync(cmd, failArgs, { encoding: 'utf8' })
    console.log('missed-exit')
  } catch (e: any) {
    console.log(e instanceof Error, e.status)
  }

  const missing = spawnSync('jex_definitely_missing_binary_xyz_999', [])
  console.log(missing.status, missing.error !== undefined && missing.error !== null)

  console.log(
    performance.timeOrigin > 1600000000000,
    performance.now() >= 0,
    performance.timeOrigin === perfMod.timeOrigin,
    perfMod.now() >= 0,
  )
}

if (process.argv[2] === 'unbound-ab') {
  const f = new ArrayBuffer(4).slice
  console.log(f)
} else if (process.argv[2] === 'unbound-dv') {
  const f = new DataView(new ArrayBuffer(4)).getInt8
  console.log(f)
} else if (process.argv[2] === 'unbound-blob') {
  const f = new Blob(['a']).slice
  console.log(f)
} else if (process.argv[2] === 'long') {
  let acc = 0
  for (let i = 0; i < 2000; i++) {
    const a = Int32Array.of(i, i + 1)
    const dv = new DataView(a.buffer)
    acc += dv.getInt32(0, true)
    const gz = gzipSync('abc' + (i % 10))
    const plain = gunzipSync(gz)
    acc += plain.length + (crc32(plain) & 0xff)
    const b = new Blob(['a', 'b'])
    acc += b.size
  }
  console.log('long', acc)
} else {
  testBinaryViews()
  testBlobAndBufferMod()
  testZlib()
  testChildSyncAndPerf()
}
