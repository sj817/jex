import assert from 'node:assert/strict'
import dns from 'node:dns'
import { BlockList, SocketAddress } from 'node:net'
import readline from 'node:readline'
import stream, { Readable, Transform, Writable } from 'node:stream'
import { text as streamText } from 'node:stream/consumers'
import { mock } from 'node:test'
import { BroadcastChannel as WorkerBC } from 'node:worker_threads'

function testTextDecoderStream() {
  const dec = new TextDecoder()
  const zh = new Uint8Array([0xe4, 0xbd, 0xa0, 0xe5, 0xa5, 0xbd])
  const c1 = dec.decode(zh.subarray(0, 2), { stream: true })
  const c2 = dec.decode(zh.subarray(2, 4), { stream: true })
  const c3 = dec.decode(zh.subarray(4, 6), { stream: true })
  const c4 = dec.decode()
  const emoji = new Uint8Array([0xf0, 0x9f, 0x98, 0x80])
  let em = ''
  for (let i = 0; i < emoji.length; i++) {
    em += dec.decode(emoji.subarray(i, i + 1), { stream: true })
  }
  em += dec.decode()
  const bomDec = new TextDecoder('utf-8')
  const b1 = bomDec.decode(new Uint8Array([0xef, 0xbb]), { stream: true })
  const b2 = bomDec.decode(new Uint8Array([0xbf, 0x41]), { stream: true }) + bomDec.decode()
  const trunc = new TextDecoder()
  const t1 = trunc.decode(new Uint8Array([0xe4, 0xbd]), { stream: true })
  const t2 = trunc.decode()
  let fatalErr = ''
  try {
    const fdec = new TextDecoder('utf-8', { fatal: true })
    fdec.decode(new Uint8Array([0xe4, 0xbd]), { stream: true })
    fdec.decode()
  } catch (e: any) {
    fatalErr = e.name
  }
  return [c1, c2, c3, c4, em, b1, b2, t1, t2.charCodeAt(0), fatalErr].join('|')
}

function testUrlIdnaAndDate() {
  const u1 = new URL('https://mañana.example:443/a')
  const u2 = new URL('http://bücher.example/x')
  const u3 = new URL('https://中文.example/p')
  const nowStr = Date()
  const d = new Date(Date.UTC(2024, 0, 15, 12, 30, 0))
  const inv = new Date(NaN)
  return [
    u1.hostname,
    u1.href,
    u2.hostname,
    u3.hostname,
    typeof nowStr === 'string' && nowStr.includes('GMT'),
    d.toDateString(),
    d.toTimeString().slice(0, 17),
    d.toString().slice(0, 33),
    inv.toString(),
    inv.toDateString(),
    inv.toTimeString(),
  ].join('|')
}

function testPartialDeepStrictEqual() {
  assert.partialDeepStrictEqual({ a: 1, b: { c: 2, d: 3 }, e: 4 }, { a: 1, b: { c: 2 } })
  assert.partialDeepStrictEqual([1, 2, 3, 4], [2, 4])
  assert.partialDeepStrictEqual(
    new Map<any, any>([
      ['k1', { x: 1, y: 2 }],
      ['k2', 9],
    ]),
    new Map<any, any>([['k1', { x: 1 }]]),
  )
  assert.partialDeepStrictEqual(new Set([1, 2, 3]), new Set([1, 3]))
  let orderFail = ''
  try {
    assert.partialDeepStrictEqual([1, 2], [2, 1])
  } catch (e: any) {
    orderFail = e.code
  }
  let missingFail = ''
  try {
    assert.partialDeepStrictEqual({ a: 1 }, { a: 1, b: 2 })
  } catch (e: any) {
    missingFail = e.code
  }
  return `${orderFail}|${missingFail}`
}

function testNetExtra() {
  const bl = new BlockList()
  bl.addAddress('127.0.0.1')
  bl.addSubnet('192.168.0.0', 16)
  bl.addRange('10.0.0.1', '10.0.0.10')
  bl.addAddress('::1', 'ipv6')
  bl.addSubnet('2001:db8::', 32, 'ipv6')
  const saDef = new SocketAddress()
  const saV6 = new SocketAddress({ address: '::1', family: 'ipv6', port: 8080, flowlabel: 12 })
  const saP4 = SocketAddress.parse('127.0.0.1:3000')
  const saP6 = SocketAddress.parse('[::1]:443')
  const saBad = SocketAddress.parse('not-an-ip')
  return [
    bl instanceof BlockList,
    BlockList.isBlockList(bl),
    BlockList.isBlockList({}),
    bl.rules.join(';'),
    bl.check('127.0.0.1'),
    bl.check('192.168.9.9'),
    bl.check('10.0.0.5'),
    bl.check('10.0.0.11'),
    bl.check('::1', 'ipv6'),
    bl.check('::ffff:127.0.0.1', 'ipv6'),
    bl.check('2001:db8::42', 'ipv6'),
    saDef instanceof SocketAddress,
    `${saDef.address}/${saDef.family}/${saDef.port}/${saDef.flowlabel}`,
    `${saV6.address}/${saV6.family}/${saV6.port}/${saV6.flowlabel}`,
    `${saP4?.address}:${saP4?.port}`,
    `${saP6?.address}:${saP6?.port}/${saP6?.family}`,
    saBad === undefined,
  ].join('|')
}

async function testDnsExtra() {
  const initOk = Array.isArray(dns.getServers()) && dns.getServers().length > 0
  dns.setServers(['1.1.1.1', '[::1]:5353', '8.8.8.8:53'])
  const custom = dns.getServers().join(',')
  let badCode = ''
  try {
    dns.setServers(['bad-ip'])
  } catch (e: any) {
    badCode = e.code
  }
  const cbRes = await new Promise<string>((resolve) => {
    dns.lookupService('127.0.0.1', 80, (err: any, host: any, svc: any) => {
      resolve(`${err === null}|${typeof host === 'string' && host.length > 0}|${svc}`)
    })
  })
  const prRes = await dns.promises.lookupService('127.0.0.1', 443)
  return [
    initOk,
    custom,
    badCode,
    cbRes,
    typeof prRes.hostname === 'string' && prRes.hostname.length > 0,
    prRes.service,
  ].join('|')
}

async function testStreamAndReadlineExtra() {
  const upper = new Transform({
    transform: (chunk: any, _enc: any, cb: any) => {
      cb(null, String(chunk).toUpperCase())
    },
  })
  const bang = new Transform({
    transform: (chunk: any, _enc: any, cb: any) => {
      cb(null, `${String(chunk)}!`)
    },
  })
  const composed = stream.compose(Readable.from(['a', 'b']), upper, bang)
  const out = await streamText(composed)

  const ac = new AbortController()
  const r = new Readable({ read: () => {} })
  let abortName = ''
  r.on('error', (err: any) => {
    abortName = err.name
  })
  const ret = stream.addAbortSignal(ac.signal, r)
  ac.abort()
  await new Promise((resolve) => setTimeout(resolve, 10))

  let ansi = ''
  const ws = new Writable({
    write: (chunk: any, _enc: any, cb: any) => {
      ansi += String(chunk)
      cb()
    },
  })
  let cbHits = 0
  readline.cursorTo(ws, 4, 2, () => {
    cbHits++
  })
  readline.cursorTo(ws, 0)
  readline.moveCursor(ws, -2, 3)
  readline.clearLine(ws, 0)
  readline.clearLine(ws, -1)
  readline.clearLine(ws, 1)
  readline.clearScreenDown(ws)
  readline.emitKeypressEvents(r)
  await new Promise((resolve) => setTimeout(resolve, 5))
  return [out, ret === r, abortName, r.destroyed, cbHits, JSON.stringify(ansi)].join('|')
}

async function testBroadcastChannel() {
  const bc1 = new BroadcastChannel('room-a')
  const bc2 = new WorkerBC('room-a')
  const bc3 = new BroadcastChannel('room-a')
  const other = new BroadcastChannel('room-b')
  let selfHit = false
  let otherHit = false
  const got: string[] = []
  bc1.onmessage = () => {
    selfHit = true
  }
  other.onmessage = () => {
    otherHit = true
  }
  const done = new Promise<void>((resolve) => {
    bc2.onmessage = (ev: any) => {
      got.push(`m2:${ev.data.v}`)
      if (got.length === 2) resolve()
    }
    bc3.addEventListener(
      'message',
      (ev: any) => {
        got.push(`m3:${ev.data.v}`)
        if (got.length === 2) resolve()
      },
      { once: true },
    )
  })
  const payload = { v: 42 }
  bc1.postMessage(payload)
  payload.v = 999
  await done
  const meta = `${bc1.name}|${bc1 instanceof BroadcastChannel}|${bc1 instanceof EventTarget}`
  bc1.close()
  let closedErr = ''
  try {
    bc1.postMessage('fail')
  } catch (e: any) {
    closedErr = e.name
  }
  bc2.close()
  bc3.close()
  other.close()
  return [meta, got.toSorted().join(','), selfHit, otherHit, closedErr].join('|')
}

function testMockApi() {
  const fn = mock.fn((a: number, b: number) => a + b)
  const r0 = fn(2, 3)
  fn.mock.mockImplementationOnce((a: number, b: number) => a * b)
  const r1 = fn(2, 3)
  const r2 = fn(4, 5)
  fn.mock.mockImplementation((a: number, b: number) => a - b)
  const r3 = fn(10, 3)
  const snap = `${r0}/${r1}/${r2}/${r3}|${fn.mock.callCount()}|${fn.mock.calls[0].arguments.join(',')}|${fn.mock.calls[0].result}`
  fn.mock.resetCalls()
  const afterReset = fn.mock.callCount()

  const obj = { mul: (x: number) => x * 2 }
  const m = mock.method(obj, 'mul', (x: number) => x * 10)
  const m1 = obj['mul'](3)
  mock.restoreAll()
  const m2 = obj['mul'](3)
  const mCount = m.mock.callCount()
  mock.reset()
  return `${snap}|${afterReset}|${m1}/${m2}/${mCount}`
}

function stressLoop(rounds: number) {
  let acc = 0
  for (let i = 0; i < rounds; i++) {
    const dec = new TextDecoder()
    const bytes = new Uint8Array([0xe4, 0xbd, 0xa0])
    const s = dec.decode(bytes.subarray(0, 1), { stream: true }) + dec.decode(bytes.subarray(1))
    const u = new URL('https://mañana.example/x')
    const bl = new BlockList()
    bl.addAddress('127.0.0.1')
    const sa = SocketAddress.parse('127.0.0.1:8080')
    assert.partialDeepStrictEqual({ a: i, b: 2 }, { a: i })
    const f = mock.fn((n: number) => n + 1)
    const ch = new BroadcastChannel('stress')
    ch.close()
    if (s === '你' && u.hostname === 'xn--maana-pta.example' && bl.check('127.0.0.1') && sa?.port === 8080) {
      acc += f(1)
    }
    mock.reset()
  }
  return acc
}

async function run() {
  console.log('TD:', testTextDecoderStream())
  console.log('UD:', testUrlIdnaAndDate())
  console.log('PA:', testPartialDeepStrictEqual())
  console.log('NET:', testNetExtra())
  console.log('DNS:', await testDnsExtra())
  console.log('SR:', await testStreamAndReadlineExtra())
  console.log('BC:', await testBroadcastChannel())
  console.log('MK:', testMockApi())

  const evLog: string[] = []
  const h1 = (x: string) => evLog.push(`h1:${x}`)
  const h2 = (x: string) => evLog.push(`h2:${x}`)
  process.on('jex_custom', h1)
  process.prependListener('jex_custom', h2)
  process.once('jex_custom', (x: string) => evLog.push(`once:${x}`))
  const lc1 = process.listenerCount('jex_custom')
  const ln1 = process.listeners('jex_custom').length
  const hasEv = process.eventNames().includes('jex_custom')
  const emitted = process.emit('jex_custom', 'go')
  process.off('jex_custom', h1)
  process.emit('jex_custom', 'two')
  process.removeAllListeners('jex_custom')
  const lc2 = process.listenerCount('jex_custom')
  console.log('PE:', lc1, ln1, hasEv, emitted, lc2, evLog.join(','))

  const rounds = process.argv[2] === 'long' ? 300 : 10
  console.log('STRESS:', stressLoop(rounds))
}

let beforeHits = 0
process.on('beforeExit', (code: number) => {
  beforeHits++
  console.log('BEFORE_EXIT:', beforeHits, code)
  if (beforeHits === 1) {
    setTimeout(() => {
      console.log('RESCHEDULED:', 'ok')
    }, 5)
  }
})
process.on('exit', (code: number) => {
  console.log('EXIT:', code)
})

run()
