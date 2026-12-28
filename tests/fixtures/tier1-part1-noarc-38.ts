import { EBADMSG, O_RDONLY, RSA_PSS_SALTLEN_AUTO, S_IFCHR, WSAECONNREFUSED } from 'node:constants'
import dns from 'node:dns'
import {
  captureRejections,
  captureRejectionSymbol,
  EventEmitter,
  errorMonitor,
} from 'node:events'
import { getDefaultHighWaterMark } from 'node:stream'
import url from 'node:url'

function runOnce() {
  const buf = Buffer.of(0x03, 0x02, 0x01, 0xff, 0xfc, 0x18)
  const raw = JSON.rawJSON('12345678901234567890')
  const p = { k: 9 }
  const c = Object.create(p)
  const n = Object.create(null)
  const u1 = url.parse('https://example.com:8080/a?x=1', true)
  const u2 = url.resolve('/one/two/three', 'four')
  const pb = url.fileURLToPathBuffer('file:///C:/demo/noarc.txt')
  return [
    Buffer.isEncoding('utf8'),
    Buffer.isEncoding('bad'),
    Buffer.poolSize,
    buf.readUIntLE(0, 3).toString(16),
    buf.readIntBE(3, 3),
    buf.readUint8(0),
    buf.hexSlice(0, 3),
    JSON.isRawJSON(raw),
    JSON.stringify({ v: raw }),
    Object.getPrototypeOf(n) === null,
    Object.getPrototypeOf(c) === p,
    Reflect.getPrototypeOf(n) === null,
    EventEmitter.defaultMaxListeners,
    typeof errorMonitor,
    Symbol.keyFor(captureRejectionSymbol),
    captureRejections,
    u1.hostname,
    (u1.query as any).x,
    u2,
    Buffer.isBuffer(pb),
    pb.toString(),
    getDefaultHighWaterMark(false),
    getDefaultHighWaterMark(true),
    dns.NODATA,
    dns.EOF,
    O_RDONLY,
    S_IFCHR,
    EBADMSG,
    WSAECONNREFUSED,
    RSA_PSS_SALTLEN_AUTO,
  ].join('|')
}

const rounds = process.argv[2] === 'long' ? 4 : 1
let out = ''
for (let i = 0; i < rounds; i++) out = runOnce()
console.log(out)
