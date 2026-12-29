// Stage 23 Wave-1 API completion test: node:events Symbol+meta, RegExp d/v, WebCrypto RSA, node:dgram multicast/broadcast, node:stream cork/uncork + BYOB reader.
import { webcrypto } from 'node:crypto'
import dgram from 'node:dgram'
import { EventEmitter, errorMonitor } from 'node:events'
import { Writable } from 'node:stream'
import { ReadableStream } from 'node:stream/web'

function testEventsComplete(): string {
  const ee = new EventEmitter()
  const sym = Symbol('ev')
  const symFor = Symbol.for('jex.stage23.ev')
  const log: string[] = []
  ee.on('newListener', (ev: any) => {
    log.push(`+:${typeof ev === 'symbol' ? ev.description : ev}`)
  })
  ee.on('removeListener', (ev: any) => {
    log.push(`-:${typeof ev === 'symbol' ? ev.description : ev}`)
  })
  const onSym = (v: number) => {
    log.push(`sym:${v}`)
  }
  const onStr = (v: number) => {
    log.push(`str:${v}`)
  }
  ee.on(sym, onSym)
  ee.on('ev', onStr)
  ee.once(symFor, (v: string) => {
    log.push(`once:${v}`)
  })
  const names = ee.eventNames()
  const hasSym = names.includes(sym) && names.includes('ev') && names.includes(symFor)
  ee.emit(sym, 1)
  ee.emit('ev', 2)
  ee.emit(symFor, 'ok')
  ee.off(sym, onSym)
  let monErr = ''
  ee.on(errorMonitor, (e: any) => {
    monErr = e.message
  })
  ee.on('error', () => {})
  ee.emit('error', new Error('mon'))
  ee.removeAllListeners()
  return `${hasSym}|${monErr}|${log.join(',')}`
}

function testRegExpDV(): string {
  const rd = /(?<word>[a-z]+)-(\d+)?/d
  const m = rd.exec('!!abc-!')!
  const idx0 = m.indices?.[0]?.join(':')
  const idx1 = m.indices?.[1]?.join(':')
  const idx2 = m.indices?.[2] === undefined
  const grpEq = m.indices?.groups?.word?.[0] === m.indices?.[1]?.[0]
  const rvSub = /^[[a-z]--[aeiou]]+$/v
  const rvInt = /^[\p{ASCII}&&\p{Letter}]+$/v
  const rvQ = /^[\q{ab|cd}]+$/v
  let uvErr = ''
  try {
    new RegExp('a', 'uv')
  } catch (e: any) {
    uvErr = e.name
  }
  return [
    rd.hasIndices,
    rd.flags,
    idx0,
    idx1,
    idx2,
    grpEq,
    rvSub.unicodeSets,
    rvSub.unicode,
    rvSub.test('bcdfg'),
    rvSub.test('abc'),
    rvInt.test('Hello'),
    rvInt.test('123'),
    rvQ.test('abcd'),
    rvQ.test('ac'),
    uvErr,
  ].join('|')
}

async function testWebCryptoRsa(): Promise<string> {
  const subtle = webcrypto.subtle
  const data = new TextEncoder().encode('jex-rsa-51')

  // RSASSA-PKCS1-v1_5 generate, export/import spki+jwk, sign/verify
  const pkcs = await subtle.generateKey(
    {
      name: 'RSASSA-PKCS1-v1_5',
      modulusLength: 1024,
      publicExponent: new Uint8Array([1, 0, 1]),
      hash: 'SHA-256',
    },
    true,
    ['sign', 'verify'],
  )
  const spki = await subtle.exportKey('spki', pkcs.publicKey)
  const jwkPub = await subtle.exportKey('jwk', pkcs.publicKey)
  const impPub = await subtle.importKey(
    'spki',
    spki,
    { name: 'RSASSA-PKCS1-v1_5', hash: 'SHA-256' },
    true,
    ['verify'],
  )
  const sig1 = await subtle.sign('RSASSA-PKCS1-v1_5', pkcs.privateKey, data)
  const ok1 = await subtle.verify('RSASSA-PKCS1-v1_5', impPub, sig1, data)

  // RSA-PSS sign/verify
  const pss = await subtle.generateKey(
    {
      name: 'RSA-PSS',
      modulusLength: 1024,
      publicExponent: new Uint8Array([1, 0, 1]),
      hash: 'SHA-256',
    },
    true,
    ['sign', 'verify'],
  )
  const sig2 = await subtle.sign({ name: 'RSA-PSS', saltLength: 32 }, pss.privateKey, data)
  const ok2 = await subtle.verify({ name: 'RSA-PSS', saltLength: 32 }, pss.publicKey, sig2, data)

  // RSA-OAEP encrypt/decrypt with label
  const oaep = await subtle.generateKey(
    {
      name: 'RSA-OAEP',
      modulusLength: 1024,
      publicExponent: new Uint8Array([1, 0, 1]),
      hash: 'SHA-256',
    },
    true,
    ['encrypt', 'decrypt'],
  )
  const label = new TextEncoder().encode('lbl')
  const ct = await subtle.encrypt({ name: 'RSA-OAEP', label }, oaep.publicKey, data)
  const pt = await subtle.decrypt({ name: 'RSA-OAEP', label }, oaep.privateKey, ct)
  const text = new TextDecoder().decode(pt)

  return [
    (pkcs.publicKey.algorithm as any).name,
    (pkcs.publicKey.algorithm as any).modulusLength,
    jwkPub.kty,
    jwkPub.alg,
    ok1,
    ok2,
    (oaep.publicKey.algorithm as any).name,
    text,
  ].join('|')
}

async function testDgramOptions(): Promise<string> {
  const sock = dgram.createSocket('udp4')
  await new Promise<void>((resolve) => {
    sock.bind(0, '127.0.0.1', () => resolve())
  })
  try {
    sock.setBroadcast(true)
    const ttl = sock.setTTL(64)
    const mttl = sock.setMulticastTTL(2)
    const mloop = sock.setMulticastLoopback(true)
    sock.addMembership('224.0.0.251', '127.0.0.1')
    sock.dropMembership('224.0.0.251', '127.0.0.1')
    sock.setRecvBufferSize(65536)
    sock.setSendBufferSize(65536)
    const rbuf = sock.getRecvBufferSize()
    const sbuf = sock.getSendBufferSize()
    return `${ttl}|${mttl}|${mloop}|${rbuf > 0}|${sbuf > 0}`
  } finally {
    await new Promise<void>((resolve) => sock.close(() => resolve()))
  }
}

async function testStreamCorkAndByob(): Promise<string> {
  const seen: string[] = []
  const w = new Writable({
    write(chunk: Buffer, _enc: string, cb: () => void) {
      seen.push(`w:${chunk.toString('utf8')}`)
      cb()
    },
    writev(chunks: { chunk: Buffer }[], cb: () => void) {
      seen.push(`v:${chunks.map((c) => c.chunk.toString('utf8')).join('+')}`)
      cb()
    },
  })
  w.cork()
  const cork1 = (w as any).writableCorked
  w.write('aa')
  w.write('bb')
  const beforeUncork = seen.length
  w.uncork()
  await new Promise<void>((resolve) => w.end(() => resolve()))
  const cork0 = (w as any).writableCorked

  // Web Streams BYOB reader
  let sent = false
  const rs = new ReadableStream({
    type: 'bytes',
    pull(controller: any) {
      if (!sent) {
        sent = true
        const req = controller.byobRequest
        if (req?.view) {
          const out = new Uint8Array(req.view.buffer, req.view.byteOffset, req.view.byteLength)
          out[0] = 65
          out[1] = 66
          out[2] = 67
          req.respond(3)
        } else {
          controller.enqueue(new Uint8Array([65, 66, 67]))
        }
      } else {
        controller.close()
        controller.byobRequest?.respond(0)
      }
    },
  })
  const reader = rs.getReader({ mode: 'byob' })
  const r1 = await reader.read(new Uint8Array(4))
  const r2 = await reader.read(new Uint8Array(4))
  reader.releaseLock()
  const got = r1.value ? new TextDecoder().decode(r1.value) : ''
  return `${cork1}|${beforeUncork}|${cork0}|${seen.join(',')}|${got}|${r1.done}|${r2.done}`
}

async function main() {
  const isLong = process.argv[2] === 'long'
  const rounds = isLong ? 20 : 1
  let ev = ''
  let re = ''
  let st = ''
  for (let i = 0; i < rounds; i++) {
    ev = testEventsComplete()
    re = testRegExpDV()
    st = await testStreamCorkAndByob()
  }
  const rsa = await testWebCryptoRsa()
  const dg = await testDgramOptions()
  console.log('events:', ev)
  console.log('regex-dv:', re)
  console.log('rsa:', rsa)
  console.log('dgram:', dg)
  console.log('stream-byob:', st)
}

await main()
