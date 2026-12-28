import { EBADMSG, O_RDONLY, RSA_PSS_SALTLEN_AUTO, S_IFCHR, WSAECONNREFUSED } from 'node:constants'
import dns from 'node:dns'
import events, {
  captureRejections,
  captureRejectionSymbol,
  EventEmitter,
  errorMonitor,
  getMaxListeners,
  listenerCount,
} from 'node:events'
import {
  destroy,
  duplexPair,
  getDefaultHighWaterMark,
  setDefaultHighWaterMark,
} from 'node:stream'
import { bytes as streamBytes } from 'node:stream/consumers'
import { scheduler } from 'node:timers/promises'
import url from 'node:url'

class MsgBus extends EventEmitter {
  prefix: string
  constructor(prefix: string) {
    super()
    this.prefix = prefix
  }
  send(text: string) {
    return this.emit('msg', `${this.prefix}:${text}`)
  }
}

class PriorityBus extends MsgBus {
  sendUrgent(text: string) {
    return this.send(`!${text}`)
  }
}

async function main() {
  // 1. Buffer full numeric/encoding extras
  const b = Buffer.alloc(6)
  b.writeUIntLE(0x010203, 0, 3)
  b.writeIntBE(-1000, 3, 3)
  const b2 = Buffer.alloc(6)
  b2.writeUint16BE(0x1234, 0)
  b2.writeUint32LE(0x56789abc, 2)
  const b3 = Buffer.alloc(8)
  const wlen = b3.utf8Write('hello', 0)
  console.log(
    'buf:',
    Buffer.isEncoding('utf8'),
    Buffer.isEncoding('base64url'),
    Buffer.isEncoding('bogus'),
    Buffer.of(65, 66, 67).toString(),
    Buffer.poolSize,
    b.readUIntLE(0, 3).toString(16),
    b.readIntBE(3, 3),
    b.hexSlice(0, 6),
    b2.readUint16BE(0).toString(16),
    b2.readUint32LE(2).toString(16),
    wlen,
    b3.utf8Slice(0, wlen),
  )

  // 2. JSON.rawJSON / isRawJSON & Object/Reflect.getPrototypeOf/setPrototypeOf
  const bigRaw = JSON.rawJSON('900719925474099312345')
  const protoBase = { kind: 'base' }
  const child = Object.create(protoBase)
  const nullObj = Object.create(null)
  const target: any = {}
  Reflect.setPrototypeOf(target, protoBase)
  console.log(
    'jsonProto:',
    JSON.isRawJSON(bigRaw),
    JSON.isRawJSON({}),
    Object.isFrozen(bigRaw),
    JSON.stringify({ id: bigRaw, tag: JSON.rawJSON('"ok"') }),
    Object.getPrototypeOf(nullObj) === null,
    Object.getPrototypeOf(child) === protoBase,
    Reflect.getPrototypeOf(target) === protoBase,
  )

  // 3. extends EventEmitter & node:events extras
  const bus = new PriorityBus('jex')
  const seen: string[] = []
  const chained = bus.on('msg', (m: string) => seen.push(m))
  bus.sendUrgent('go')
  const onceP = events.once(bus, 'done')
  bus.emit('done', 99)
  const onceRes = await onceP
  console.log(
    'events:',
    bus instanceof PriorityBus,
    bus instanceof MsgBus,
    bus instanceof EventEmitter,
    chained === bus,
    seen.join(','),
    onceRes[0],
    EventEmitter.defaultMaxListeners,
    getMaxListeners(bus),
    listenerCount(bus, 'msg'),
    typeof errorMonitor,
    Symbol.keyFor(captureRejectionSymbol),
    captureRejections,
  )

  // 4. node:url legacy parse/resolve/fileURLToPathBuffer
  const parsed = url.parse('https://u:p@example.com:8080/a/b?x=1&y=2#h', true)
  const rel = url.parse('/foo/bar?k=v')
  const resolved = url.resolve('https://a.com/x/y', '../z')
  const resolvedRel = url.resolve('/one/two/three', 'four')
  const pbuf = url.fileURLToPathBuffer('file:///C:/demo/test.txt')
  console.log(
    'url:',
    parsed.protocol,
    parsed.host,
    parsed.auth,
    (parsed.query as any).x,
    rel.protocol,
    rel.pathname,
    rel.query,
    resolved,
    resolvedRel,
    Buffer.isBuffer(pbuf),
    pbuf.toString(),
  )

  // 5. stream.duplexPair, destroy, HWM, stream/consumers.bytes, timers/promises.scheduler, console, constants, dns
  const prevHwm = getDefaultHighWaterMark(false)
  setDefaultHighWaterMark(false, 32768)
  const nextHwm = getDefaultHighWaterMark(false)
  setDefaultHighWaterMark(false, prevHwm)
  const [sa, sb] = duplexPair()
  let destroyErr = ''
  sa.on('error', (e: any) => {
    destroyErr = e.code
  })
  sb.on('error', () => {})
  sa.write('pair-msg')
  sa.end()
  const rawBytes = await streamBytes(sb)
  destroy(sa)
  await scheduler.wait(5)
  await scheduler.yield()
  console.clear()
  console.dirxml('dirxml-ok')
  console.log(
    'misc:',
    prevHwm,
    nextHwm,
    getDefaultHighWaterMark(true),
    rawBytes instanceof Uint8Array,
    Buffer.from(rawBytes).toString(),
    destroyErr,
    dns.NODATA,
    dns.NOTFOUND,
    dns.EOF,
    dns.CANCELLED,
    O_RDONLY,
    S_IFCHR,
    EBADMSG,
    WSAECONNREFUSED,
    RSA_PSS_SALTLEN_AUTO,
  )
}

await main()
