import assert from 'node:assert/strict'
import dns from 'node:dns'
import { BlockList, SocketAddress } from 'node:net'
import readline from 'node:readline'
import stream, { Readable, Transform, Writable } from 'node:stream'
import { text as streamText } from 'node:stream/consumers'
import { mock } from 'node:test'

async function main() {
  // 1. TextDecoder streaming UTF-8
  const dec = new TextDecoder()
  const utf8 = new Uint8Array([0xe4, 0xbd, 0xa0, 0xe5, 0xa5, 0xbd])
  const p1 = dec.decode(utf8.subarray(0, 2), { stream: true })
  const p2 = dec.decode(utf8.subarray(2, 4), { stream: true })
  const p3 = dec.decode(utf8.subarray(4), { stream: true }) + dec.decode()
  console.log('td:', p1 + p2 + p3)

  // 2. URL automatic IDNA Punycode & Date()
  const u = new URL('https://mañana.example:443/path')
  const fixedDate = new Date(Date.UTC(2024, 0, 15, 12, 30, 0))
  console.log('url-date:', u.hostname, u.href, typeof Date(), Date().includes('GMT'), fixedDate.toDateString())

  // 3. assert.partialDeepStrictEqual
  assert.partialDeepStrictEqual({ a: 1, b: [10, 20, 30], extra: true }, { a: 1, b: [10, 30] })
  console.log('partial:', 'ok')

  // 4. net.BlockList & SocketAddress
  const bl = new BlockList()
  bl.addAddress('127.0.0.1')
  bl.addSubnet('192.168.0.0', 16)
  bl.addRange('10.0.0.1', '10.0.0.10')
  const sa = SocketAddress.parse('127.0.0.1:8080')
  console.log(
    'net:',
    BlockList.isBlockList(bl),
    bl.check('127.0.0.1'),
    bl.check('192.168.5.9'),
    bl.check('10.0.0.5'),
    bl.check('8.8.8.8'),
    sa?.address,
    sa?.port,
  )

  // 5. dns.setServers / getServers / lookupService
  dns.setServers(['1.1.1.1', '[::1]:5353'])
  const svc = await dns.promises.lookupService('127.0.0.1', 80)
  console.log('dns:', dns.getServers().join(','), typeof svc.hostname === 'string' && svc.hostname.length > 0, svc.service)

  // 6. stream.compose & readline cursor helpers
  const upper = new Transform({
    transform: (chunk: any, _enc: any, cb: any) => {
      cb(null, String(chunk).toUpperCase())
    },
  })
  const composed = stream.compose(Readable.from(['hi ', 'jex']), upper)
  const outText = await streamText(composed)
  let ansi = ''
  const sink = new Writable({
    write: (chunk: any, _enc: any, cb: any) => {
      ansi += String(chunk)
      cb()
    },
  })
  readline.cursorTo(sink, 4, 2)
  readline.clearLine(sink, 0)
  console.log('stream-rl:', outText, JSON.stringify(ansi))

  // 7. BroadcastChannel
  const ch1 = new BroadcastChannel('demo')
  const ch2 = new BroadcastChannel('demo')
  const got = await new Promise<string>((resolve) => {
    ch2.onmessage = (ev: any) => {
      resolve(String(ev.data.msg))
    }
    ch1.postMessage({ msg: 'hello-bc' })
  })
  ch1.close()
  ch2.close()
  console.log('bc:', got)

  // 8. node:test mock.fn / mock.method
  const calc = { add: (a: number, b: number) => a + b }
  const spy = mock.method(calc, 'add', (a: number, b: number) => (a + b) * 10)
  const r1 = calc.add(2, 3)
  spy.mock.restore()
  const r2 = calc.add(2, 3)
  console.log('mock:', r1, r2, spy.mock.callCount())
  mock.reset()
}

let beforeCount = 0
process.on('beforeExit', (code: number) => {
  beforeCount++
  console.log('beforeExit:', beforeCount, code)
})
process.on('exit', (code: number) => {
  console.log('exit:', code)
})

main()
