import {
  DH_CHECK_P_NOT_PRIME,
  EBADMSG,
  O_RDONLY,
  POINT_CONVERSION_UNCOMPRESSED,
  RSA_PSS_SALTLEN_AUTO,
  S_IFCHR,
  UV_FS_O_RANDOM,
  WSAECONNREFUSED,
} from 'node:constants'
import dns from 'node:dns'
import events, {
  captureRejections,
  captureRejectionSymbol,
  EventEmitter,
  errorMonitor,
  getEventListeners,
  getMaxListeners,
  listenerCount,
  setMaxListeners,
} from 'node:events'
import {
  destroy,
  duplexPair,
  getDefaultHighWaterMark,
  isDestroyed,
  setDefaultHighWaterMark,
} from 'node:stream'
import { bytes as streamBytes } from 'node:stream/consumers'
import { scheduler } from 'node:timers/promises'
import url from 'node:url'

class BaseBus extends EventEmitter {
  label: string
  constructor(label: string) {
    super()
    this.label = label
  }
  pushMsg(v: string) {
    return this.emit('data', `${this.label}:${v}`)
  }
}

class SubBus extends BaseBus {
  pushUpper(v: string) {
    return this.pushMsg(v.toUpperCase())
  }
}

function testBufferJsonProto() {
  const b = Buffer.alloc(10)
  b.writeUIntLE(0x010203, 0, 3)
  b.writeIntBE(-1000, 3, 3)
  b.writeUint16LE(0xabcd, 6)
  b.writeUint16BE(0x1234, 8)
  const b2 = Buffer.alloc(10)
  const n1 = b2.utf8Write('hello', 0)
  const n2 = b2.hexWrite('6162', n1)
  const raw = JSON.rawJSON('900719925474099312345')
  let badRaw = ''
  try {
    JSON.rawJSON('{}')
  } catch (e: any) {
    badRaw = e.name
  }
  const p = { k: 1 }
  const c = Object.create(p)
  const n = Object.create(null)
  const m: any = { a: 1 }
  Object.setPrototypeOf(m, p)
  const rOk = Reflect.setPrototypeOf(m, null)
  return [
    Buffer.isEncoding('utf8'),
    Buffer.isEncoding('UTF-16LE'),
    Buffer.isEncoding('nope'),
    Buffer.of(74, 69, 88).toString(),
    Buffer.poolSize,
    b.readUIntLE(0, 3).toString(16),
    b.readIntBE(3, 3),
    b.readUint16LE(6).toString(16),
    b.readUint16BE(8).toString(16),
    b.hexSlice(0, 6),
    b2.utf8Slice(0, n1 + n2),
    JSON.isRawJSON(raw),
    Object.getPrototypeOf(raw) === null,
    JSON.stringify({ x: raw, y: JSON.rawJSON('true') }),
    badRaw,
    Object.getPrototypeOf(n) === null,
    Object.getPrototypeOf(c) === p,
    rOk,
    Reflect.getPrototypeOf(m) === null,
  ].join('|')
}

async function testEventsSubclass() {
  const bus = new SubBus('net')
  const log: string[] = []
  const cb = (s: string) => log.push(s)
  const self = bus.on('data', cb)
  bus.pushUpper('ok')
  setMaxListeners(25, bus)
  const ml = getMaxListeners(bus)
  const lc = listenerCount(bus, 'data')
  const gl = getEventListeners(bus, 'data').length
  bus.off('data', cb)
  const p = events.once(bus, 'fin')
  bus.emit('fin', 7)
  const got = await p
  return [
    bus instanceof SubBus,
    bus instanceof BaseBus,
    bus instanceof EventEmitter,
    self === bus,
    log.join(','),
    ml,
    lc,
    gl,
    listenerCount(bus, 'data'),
    got[0],
    EventEmitter.defaultMaxListeners,
    typeof errorMonitor,
    Symbol.keyFor(errorMonitor) === undefined,
    Symbol.keyFor(captureRejectionSymbol),
    captureRejections,
  ].join('|')
}

function testUrlConstantsDns() {
  const p1 = url.parse('https://u:p@example.com:8080/a/b?x=1&y=2#h', true)
  const p2 = url.parse('/foo/bar?a=1')
  const r1 = url.resolve('https://a.com/x/y', '../z')
  const r2 = url.resolve('/one/two/three', 'four')
  const pb = url.fileURLToPathBuffer('file:///C:/demo/a.txt')
  return [
    `${p1.protocol}|${p1.slashes}|${p1.auth}|${p1.host}|${p1.port}|${(p1.query as any).y}|${p1.hash}`,
    `${p2.protocol}|${p2.pathname}|${p2.query}|${p2.path}`,
    r1,
    r2,
    Buffer.isBuffer(pb),
    pb.toString(),
    `${dns.NODATA}:${dns.NOTFOUND}:${dns.SERVFAIL}:${dns.TIMEOUT}:${dns.EOF}:${dns.CANCELLED}`,
    `${O_RDONLY}:${S_IFCHR}:${UV_FS_O_RANDOM}:${EBADMSG}:${WSAECONNREFUSED}:${DH_CHECK_P_NOT_PRIME}:${POINT_CONVERSION_UNCOMPRESSED}:${RSA_PSS_SALTLEN_AUTO}`,
  ].join('|')
}

async function testStreamScheduler() {
  const defB = getDefaultHighWaterMark(false)
  const defO = getDefaultHighWaterMark(true)
  setDefaultHighWaterMark(false, 4096)
  const modB = getDefaultHighWaterMark(false)
  setDefaultHighWaterMark(false, defB)
  const [a, b] = duplexPair()
  let destroyCode = ''
  a.on('error', (e: any) => {
    destroyCode = e.code
  })
  b.on('error', () => {})
  a.write('hello-')
  a.write('pair')
  a.end()
  const got = await streamBytes(b)
  destroy(a)
  destroy(b)
  await scheduler.wait(5)
  await scheduler.yield()
  console.clear()
  return [
    defB,
    defO,
    modB,
    got instanceof Uint8Array,
    Buffer.from(got).toString(),
    isDestroyed(a),
    isDestroyed(b),
    destroyCode,
  ].join('|')
}

async function runOnce() {
  const s1 = testBufferJsonProto()
  const s2 = await testEventsSubclass()
  const s3 = testUrlConstantsDns()
  const s4 = await testStreamScheduler()
  return `${s1}\n${s2}\n${s3}\n${s4}`
}

const rounds = process.argv[2] === 'long' ? 4 : 1
let out = ''
for (let i = 0; i < rounds; i++) out = await runOnce()
console.log(out)
