import { AsyncLocalStorage } from 'node:async_hooks'
import crypto, { webcrypto } from 'node:crypto'
import dc from 'node:diagnostics_channel'
import net from 'node:net'
import { Readable } from 'node:stream'
import consumers from 'node:stream/consumers'

async function testSubtleDigestAndHmac() {
  const enc = new TextEncoder()
  const d256 = await crypto.subtle.digest('SHA-256', enc.encode('abc'))
  const d1 = await webcrypto.subtle.digest({ name: 'SHA-1' }, enc.encode('abc'))
  console.log(
    'digest',
    d256 instanceof ArrayBuffer,
    Buffer.from(d256).toString('hex').slice(0, 16),
    Buffer.from(d1).toString('hex').slice(0, 16),
  )

  const hmacKey = await crypto.subtle.generateKey({ name: 'HMAC', hash: 'SHA-256' }, true, [
    'sign',
    'verify',
  ])
  const raw = await crypto.subtle.exportKey('raw', hmacKey)
  const jwk = (await crypto.subtle.exportKey('jwk', hmacKey)) as { kty: string; k: string }
  const reKey = await crypto.subtle.importKey('jwk', jwk, { name: 'HMAC', hash: 'SHA-256' }, true, [
    'sign',
    'verify',
  ])
  const sig = await crypto.subtle.sign('HMAC', hmacKey, enc.encode('hello-hmac'))
  const ok1 = await crypto.subtle.verify('HMAC', reKey, sig, enc.encode('hello-hmac'))
  const ok2 = await crypto.subtle.verify('HMAC', reKey, sig, enc.encode('bad-hmac'))
  console.log(
    'hmac',
    hmacKey instanceof CryptoKey,
    hmacKey.type,
    hmacKey.extractable,
    raw instanceof ArrayBuffer,
    jwk.kty,
    ok1,
    ok2,
  )
}

async function testSubtleAesAndEd25519() {
  const enc = new TextEncoder()
  const dec = new TextDecoder()

  const gcmKey = await crypto.subtle.generateKey({ name: 'AES-GCM', length: 256 }, true, [
    'encrypt',
    'decrypt',
  ])
  const iv12 = new Uint8Array([1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12])
  const aad = enc.encode('aad-meta')
  const gcmCt = await crypto.subtle.encrypt(
    { name: 'AES-GCM', iv: iv12, additionalData: aad, tagLength: 128 },
    gcmKey,
    enc.encode('secret-gcm'),
  )
  const gcmPt = await crypto.subtle.decrypt(
    { name: 'AES-GCM', iv: iv12, additionalData: aad, tagLength: 128 },
    gcmKey,
    gcmCt,
  )
  let gcmBad = false
  try {
    await crypto.subtle.decrypt(
      { name: 'AES-GCM', iv: iv12, additionalData: enc.encode('wrong'), tagLength: 128 },
      gcmKey,
      gcmCt,
    )
  } catch (e: any) {
    gcmBad = e.name === 'OperationError'
  }

  const cbcRaw = new Uint8Array(16)
  for (let i = 0; i < 16; i++) cbcRaw[i] = i + 1
  const cbcKey = await crypto.subtle.importKey('raw', cbcRaw, { name: 'AES-CBC' }, true, [
    'encrypt',
    'decrypt',
  ])
  const iv16 = new Uint8Array(16)
  for (let i = 0; i < 16; i++) iv16[i] = 16 - i
  const cbcCt = await crypto.subtle.encrypt({ name: 'AES-CBC', iv: iv16 }, cbcKey, enc.encode('cbc-msg'))
  const cbcPt = await crypto.subtle.decrypt({ name: 'AES-CBC', iv: iv16 }, cbcKey, cbcCt)

  const ctrKey = await crypto.subtle.importKey('raw', cbcRaw, { name: 'AES-CTR' }, false, [
    'encrypt',
    'decrypt',
  ])
  const ctrCt = await crypto.subtle.encrypt(
    { name: 'AES-CTR', counter: iv16, length: 64 },
    ctrKey,
    enc.encode('ctr-msg-1234567890'),
  )
  const ctrPt = await crypto.subtle.decrypt(
    { name: 'AES-CTR', counter: iv16, length: 64 },
    ctrKey,
    ctrCt,
  )

  let nonExtErr = false
  try {
    await crypto.subtle.exportKey('raw', ctrKey)
  } catch (e: any) {
    nonExtErr = e.name === 'InvalidAccessError'
  }

  const kp = (await crypto.subtle.generateKey({ name: 'Ed25519' }, true, ['sign', 'verify'])) as {
    publicKey: CryptoKey
    privateKey: CryptoKey
  }
  const spki = await crypto.subtle.exportKey('spki', kp.publicKey)
  const pkcs8 = await crypto.subtle.exportKey('pkcs8', kp.privateKey)
  const edPub = await crypto.subtle.importKey('spki', spki, { name: 'Ed25519' }, true, ['verify'])
  const edPriv = await crypto.subtle.importKey('pkcs8', pkcs8, { name: 'Ed25519' }, true, ['sign'])
  const edSig = await crypto.subtle.sign({ name: 'Ed25519' }, edPriv, enc.encode('ed-web'))
  const edOk = await crypto.subtle.verify({ name: 'Ed25519' }, edPub, edSig, enc.encode('ed-web'))

  console.log(
    'aes-ed',
    dec.decode(gcmPt),
    gcmBad,
    dec.decode(cbcPt),
    dec.decode(ctrPt),
    nonExtErr,
    spki.byteLength,
    pkcs8.byteLength,
    edOk,
  )
}

async function testSubtleDerive() {
  const enc = new TextEncoder()
  const baseHkdf = await crypto.subtle.importKey('raw', enc.encode('ikm-secret'), 'HKDF', false, [
    'deriveBits',
    'deriveKey',
  ])
  const bits = await crypto.subtle.deriveBits(
    { name: 'HKDF', hash: 'SHA-256', salt: enc.encode('salt'), info: enc.encode('info') },
    baseHkdf,
    256,
  )
  const basePbkdf = await crypto.subtle.importKey('raw', enc.encode('pass'), 'PBKDF2', false, [
    'deriveKey',
  ])
  const derivedAes = await crypto.subtle.deriveKey(
    { name: 'PBKDF2', hash: 'SHA-256', salt: enc.encode('salt'), iterations: 1000 },
    basePbkdf,
    { name: 'AES-GCM', length: 128 },
    true,
    ['encrypt', 'decrypt'],
  )
  const rawDerived = await crypto.subtle.exportKey('raw', derivedAes)
  console.log(
    'derive',
    Buffer.from(bits).toString('hex').slice(0, 16),
    rawDerived.byteLength,
    Buffer.from(rawDerived).toString('hex').slice(0, 16),
  )
}

async function testConsumersDiagAls() {
  const mkNode = (s: string) => Readable.from([s.slice(0, 3), s.slice(3)], { objectMode: false })
  const mkWeb = (s: string) =>
    new ReadableStream({
      start: (ctrl) => {
        ctrl.enqueue(new TextEncoder().encode(s))
        ctrl.close()
      },
    })
  const t1 = await consumers.text(mkNode('hello-node'))
  const j1 = (await consumers.json(mkWeb('{"k":42}'))) as { k: number }
  const b1 = await consumers.buffer(mkNode('buf'))
  const ab1 = await consumers.arrayBuffer(mkWeb('ab'))
  const bl1 = await consumers.blob(mkNode('blob'))
  console.log('cons', t1, j1.k, Buffer.isBuffer(b1), b1.toString('utf8'), ab1.byteLength, bl1.size)

  const ch1 = dc.channel('jex.bus')
  const ch2 = dc.channel('jex.bus')
  const log: string[] = []
  const h = (m: any, name: string) => log.push(`${name}=${m}`)
  dc.subscribe('jex.bus', h)
  ch1.publish('one')
  const hasBefore = dc.hasSubscribers('jex.bus')
  const removed = dc.unsubscribe('jex.bus', h)
  const hasAfter = ch2.hasSubscribers
  ch1.publish('two')
  console.log('diag', ch1 === ch2, ch1.name, hasBefore, removed, hasAfter, log.join(','))

  const als = new AsyncLocalStorage()
  const traced: string[] = []
  const res = await als.run('outer', async () => {
    traced.push(`s:${als.getStore()}`)
    await Promise.resolve()
    traced.push(`p:${als.getStore()}`)
    await new Promise<void>((resolve) => {
      process.nextTick(() => {
        traced.push(`nt:${als.getStore()}`)
        setTimeout(() => {
          traced.push(`tm:${als.getStore()}`)
          setImmediate(() => {
            traced.push(`im:${als.getStore()}`)
            resolve()
          })
        }, 5)
      })
    })
    const innerVal = als.run('inner', () => `${als.getStore()}:${als.exit(() => `${als.getStore()}`)}`)
    traced.push(`in:${innerVal}`)
    return als.getStore()
  })
  console.log('als', als instanceof AsyncLocalStorage, res, als.getStore(), traced.join('|'))
}

function makeWsFrame(opcode: number, payload: Buffer): Buffer {
  const len = payload.length
  const head = len < 126 ? Buffer.from([0x80 | opcode, len]) : Buffer.from([0x80 | opcode, 126, (len >> 8) & 0xff, len & 0xff])
  return Buffer.concat([head, payload])
}

async function testWebSocket() {
  console.log('ws-c', WebSocket.CONNECTING, WebSocket.OPEN, WebSocket.CLOSING, WebSocket.CLOSED)
  const srv = net.createServer((sock) => {
    let upgraded = false
    let buf: Buffer = Buffer.alloc(0)
    sock.on('data', (chunk: Buffer) => {
      buf = Buffer.concat([buf, chunk])
      if (!upgraded) {
        const s = buf.toString('utf8')
        const idx = s.indexOf('\r\n\r\n')
        if (idx === -1) return
        const m = /Sec-WebSocket-Key:\s*([^\r\n]+)/i.exec(s)
        const key = m ? m[1].trim() : ''
        const accept = crypto
          .createHash('sha1')
          .update(`${key}258EAFA5-E914-47DA-95CA-C5AB0DC85B11`)
          .digest('base64')
        sock.write(
          `HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: ${accept}\r\n\r\n`,
        )
        upgraded = true
        buf = buf.subarray(idx + 4)
        sock.write(makeWsFrame(0x9, Buffer.from('ping')))
      }
      while (buf.length >= 2) {
        const op = buf[0] & 0x0f
        const masked = (buf[1] & 0x80) !== 0
        const plen = buf[1] & 0x7f
        const need = 2 + (masked ? 4 : 0) + plen
        if (buf.length < need) break
        const maskOff = 2
        const dataOff = masked ? 6 : 2
        const body = Buffer.alloc(plen)
        for (let i = 0; i < plen; i++) {
          body[i] = masked ? buf[dataOff + i] ^ buf[maskOff + (i & 3)] : buf[dataOff + i]
        }
        buf = buf.subarray(need)
        if (op === 0x1) sock.write(makeWsFrame(0x1, Buffer.from(`echo:${body.toString('utf8')}`)))
        else if (op === 0x2) sock.write(makeWsFrame(0x2, body))
        else if (op === 0x8) {
          sock.write(makeWsFrame(0x8, body))
          sock.end()
        }
      }
    })
  })
  await new Promise<void>((resolve) => srv.listen(0, '127.0.0.1', () => resolve()))
  const addr = srv.address() as { port: number }
  const got: string[] = []
  let closeInfo = ''
  let isWs = false
  await new Promise<void>((resolve) => {
    const ws = new WebSocket(`ws://127.0.0.1:${addr.port}/chat`)
    isWs = ws instanceof WebSocket
    ws.binaryType = 'arraybuffer'
    ws.onopen = () => {
      ws.send('hello-ws')
      ws.send(new Uint8Array([9, 8, 7]))
    }
    ws.onmessage = (ev: any) => {
      if (typeof ev.data === 'string') {
        got.push(ev.data)
      } else if (ev.data instanceof ArrayBuffer) {
        got.push(`bin:${new Uint8Array(ev.data).join(',')}`)
        ws.close(1000, 'done')
      }
    }
    ws.onclose = (ev: any) => {
      closeInfo = `${ev.code}:${ev.reason}:${ev.wasClean}:${ws.readyState}`
      resolve()
    }
  })
  await new Promise<void>((resolve) => srv.close(() => resolve()))
  console.log('ws-io', isWs, got.join('|'), closeInfo)
}

async function runLong() {
  const enc = new TextEncoder()
  const als = new AsyncLocalStorage()
  const ch = dc.channel('jex.long')
  let total = 0
  const sub = (n: number) => {
    total += n
  }
  ch.subscribe(sub)
  for (let i = 0; i < 80; i++) {
    const d = await crypto.subtle.digest('SHA-256', enc.encode(`k${i}`))
    total += d.byteLength
    const v = await als.run(i, async () => {
      await Promise.resolve()
      return als.getStore() as number
    })
    ch.publish(v)
    const t = await consumers.text(Readable.from([`x${i}`], { objectMode: false }))
    total += t.length
  }
  ch.unsubscribe(sub)
  console.log('long', total)
}

if (process.argv[2] === 'long') {
  runLong()
} else {
  testSubtleDigestAndHmac()
    .then(() => testSubtleAesAndEd25519())
    .then(() => testSubtleDerive())
    .then(() => testConsumersDiagAls())
    .then(() => testWebSocket())
}
