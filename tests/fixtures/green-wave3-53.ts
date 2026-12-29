// Stage 25 Wave-3 parity test (Node 24 vs Jex, ARC):
// node:http keep-alive pool + streaming upload + pipe(req),
// node:http2 Server Push (pushAllowed / pushStream / client stream+push),
// node:stream & node:stream/web fine-grained backpressure,
// node:crypto parsePKCS12 (real OpenSSL PBES2 AES-256-CBC + HMAC-SHA256 Ed25519 bundle).
import crypto, { X509Certificate } from 'node:crypto'
import http from 'node:http'
import http2 from 'node:http2'
import { Readable, Writable } from 'node:stream'
import {
  CountQueuingStrategy,
  ReadableStream,
  TransformStream,
  WritableStream,
} from 'node:stream/web'

const P12_B64 =
  'MIIDhgIBAzCCAzwGCSqGSIb3DQEHAaCCAy0EggMpMIIDJTCCAioGCSqGSIb3DQEHBqCCAhswggIXAgEAMIICEAYJKoZIhvcNAQcBMF8GCSqGSIb3DQEFDTBSMDEGCSqGSIb3DQEFDDAkBBDh1Zio7hW32+sprHEnkaHBAgIIADAMBggqhkiG9w0CCQUAMB0GCWCGSAFlAwQBKgQQRJKOJhjlqHLnh1VJbhr4s4CCAaCsWtOpYoe+Vi0J/EvC539b4r2/O2uWtYwxqyhSetK5P1PRrbo3cJgKcBguN/FZKibtJRCFKAidezGFHH9brsXGCVJAhNQHCEezO2sHZ7bVGJv87bPAwBWHRl8fZNXotzC0UopCiuTl3bMaus2ij8Ge4NQHRaQ/UMTiHp3/LEhR4A+Fh7ilLk5X2i/cYurTvUcyc5zqla8inWWQB45vTwAh5/H01dOK5vgA4twz0ehCuP9uvKc8PRy+4QO3R13j3678dz1fsJrThL9isK6+u+ryp23amXr3PaRV/lvZw+hfZfP177oIdkPD6yQmVwIE6H/VWEbuhuc450ESwl1Uvp/dA0OgdTANa0s6u8I0S8+ZSKWYEQdC6ZH83Af84baClwnUyx+n9dsw+Bwq05h0FSdZKeL4eFz5uZPXBNJrjlXIV/bhjZhlbLqUKj7TYLUjRqghg54yzqiLBYDtOTPo//6I1HdgX23/KNznNCr8u0c1vfCIjv7ZHWUVulOrPIej512S7YoEmBe9Yi0iCtNlcuDLssvBBsyHNF1uiVKuWxkwIjCB9AYJKoZIhvcNAQcBoIHmBIHjMIHgMIHdBgsqhkiG9w0BDAoBAqCBpjCBozBfBgkqhkiG9w0BBQ0wUjAxBgkqhkiG9w0BBQwwJAQQtKgyQERBd6+NFFzsDyZ3bAICCAAwDAYIKoZIhvcNAgkFADAdBglghkgBZQMEASoEEG94XSo7E1DNXtkfoTLi0iUEQNxxTLr3b7WRuI0+i3vFmrsSXQCSACXAnIC29mzoZkte8WlldjOwVIp4BbybOKp5WaI6vUoy7jd9J96kb6a1VWoxJTAjBgkqhkiG9w0BCRUxFgQUa7Xjq0V0w9xMBQ3nFQs0RWNG/LgwQTAxMA0GCWCGSAFlAwQCAQUABCBMxi0UnbgZq8A2pN6b5KwJg5ELHzvkxPvjXYCZsIKvzAQIeKXFuR6+QKACAggA'

function httpReq(
  port: number,
  agent: any,
  method: string,
  sendBody?: (req: any) => void,
): Promise<{ body: string; reused: boolean; sent: boolean }> {
  return new Promise((resolve, reject) => {
    const req: any = http.request({ hostname: '127.0.0.1', port, path: '/echo', method, agent }, (res) => {
      let body = ''
      res.on('data', (c: Buffer) => {
        body += c.toString('utf8')
      })
      res.on('end', () => resolve({ body, reused: Boolean(req.reusedSocket), sent: Boolean(req.headersSent) }))
    })
    req.on('error', reject)
    if (sendBody) sendBody(req)
    else req.end()
  })
}

async function testHttpPoolAndStreaming(): Promise<string> {
  const srv = http.createServer((req, res) => {
    let body = ''
    req.on('data', (c: Buffer) => {
      body += c.toString('utf8')
    })
    req.on('end', () => {
      res.writeHead(200, { 'content-type': 'text/plain' })
      res.end(`${req.method}:${body}`)
    })
  })
  await new Promise<void>((r) => srv.listen(0, '127.0.0.1', () => r()))
  const port = (srv.address() as any).port
  const agent = new http.Agent({ keepAlive: true, maxSockets: 2, maxFreeSockets: 2 })
  try {
    const r1 = await httpReq(port, agent, 'GET')
    const r2 = await httpReq(port, agent, 'GET')
    const r3 = await httpReq(port, agent, 'POST', (req) => {
      req.flushHeaders()
      req.write('chunk-1-')
      setTimeout(() => {
        req.write(Buffer.from('chunk-2'))
        req.end()
      }, 5)
    })
    const r4 = await httpReq(port, agent, 'POST', (req) => {
      Readable.from(['pipe-', 'ok']).pipe(req)
    })
    agent.destroy()
    const r5 = await httpReq(port, agent, 'GET')
    agent.destroy()
    return [r1.reused, r2.reused, r3.reused, r3.sent, r3.body, r4.body, r5.reused].join('|')
  } finally {
    await new Promise<void>((r) => srv.close(() => r()))
  }
}

async function testHttp2ServerPush(): Promise<string> {
  let allowed1 = false
  let allowed2 = true
  const srv = http2.createServer()
  srv.on('stream', (stream: any, headers: any) => {
    const p = headers[':path']
    if (p === '/with-push') {
      allowed1 = Boolean(stream.pushAllowed)
      stream.pushStream({ ':path': '/app.css' }, (err: any, push: any) => {
        if (err) return
        push.respond({ ':status': 200 })
        push.end('body{}')
      })
      stream.respond({ ':status': 200 })
      stream.end('main-ok')
    } else {
      allowed2 = Boolean(stream.pushAllowed)
      stream.respond({ ':status': 200 })
      stream.end('no-push')
    }
  })
  await new Promise<void>((r) => srv.listen(0, '127.0.0.1', () => r()))
  const port = (srv.address() as any).port
  try {
    const c1 = http2.connect(`http://127.0.0.1:${port}`)
    let pushPath = ''
    let pushStatus = 0
    let pushBody = ''
    const pushDone = new Promise<void>((resolve) => {
      c1.on('stream', (ps: any, reqHdrs: any) => {
        pushPath = reqHdrs[':path']
        ps.on('push', (resHdrs: any) => {
          pushStatus = Number(resHdrs[':status'])
        })
        ps.on('data', (d: Buffer) => {
          pushBody += d.toString('utf8')
        })
        ps.on('end', () => resolve())
      })
    })
    const mainBody = await new Promise<string>((resolve) => {
      const req = c1.request({ ':path': '/with-push' })
      let out = ''
      req.on('data', (d: Buffer) => {
        out += d.toString('utf8')
      })
      req.on('end', () => resolve(out))
      req.end()
    })
    await pushDone
    c1.close()

    const c2 = http2.connect(`http://127.0.0.1:${port}`, { settings: { enablePush: false } })
    const body2 = await new Promise<string>((resolve) => {
      const req = c2.request({ ':path': '/no-push' })
      let out = ''
      req.on('data', (d: Buffer) => {
        out += d.toString('utf8')
      })
      req.on('end', () => resolve(out))
      req.end()
    })
    c2.close()
    return [allowed1, mainBody, pushPath, pushStatus, pushBody, allowed2, body2].join('|')
  } finally {
    await new Promise<void>((r) => srv.close(() => r()))
  }
}

async function testStreamBackpressure(): Promise<string> {
  // 1. Node Writable async backpressure + drain
  const seen: string[] = []
  let drained = false
  const w = new Writable({
    highWaterMark: 4,
    write(chunk: Buffer, _enc: string, cb: () => void) {
      seen.push(chunk.toString('utf8'))
      setTimeout(cb, 5)
    },
  })
  const w1 = w.write('12345')
  const needDrain = (w as any).writableNeedDrain
  await new Promise<void>((resolve) => {
    w.once('drain', () => {
      drained = true
      resolve()
    })
  })
  await new Promise<void>((resolve) => w.end('67', () => resolve()))

  // 2. Node Readable.pipe(slowWritable) backpressure
  const piped: string[] = []
  const slow = new Writable({
    highWaterMark: 4,
    write(chunk: Buffer, _enc: string, cb: () => void) {
      piped.push(chunk.toString('utf8'))
      setTimeout(cb, 3)
    },
  })
  const src = Readable.from(['AAAA', 'BBBB', 'CCCC'])
  src.pipe(slow)
  await new Promise<void>((resolve) => slow.on('finish', () => resolve()))

  // 3. Web Streams WritableStream ready + desiredSize
  const wSeen: string[] = []
  const ws = new WritableStream(
    {
      write(chunk: string) {
        wSeen.push(chunk)
        return new Promise<void>((r) => setTimeout(r, 5))
      },
    },
    new CountQueuingStrategy({ highWaterMark: 1 }),
  )
  const writer = ws.getWriter()
  const ds0 = writer.desiredSize
  const pWrite = writer.write('x')
  const ds1 = writer.desiredSize
  await writer.ready
  await pWrite
  const ds2 = writer.desiredSize
  await writer.close()

  // 4. Web ReadableStream pull gating at HWM
  let pulls = 0
  const rs = new ReadableStream(
    {
      pull(ctrl: any) {
        pulls += 1
        ctrl.enqueue(`p${pulls}`)
        if (pulls >= 3) ctrl.close()
      },
    },
    new CountQueuingStrategy({ highWaterMark: 1 }),
  )
  await new Promise((r) => setTimeout(r, 10))
  const pullsBeforeRead = pulls
  const reader = rs.getReader()
  const got: string[] = []
  while (true) {
    const step = await reader.read()
    if (step.done) break
    got.push(step.value)
  }

  // 5. Web TransformStream backpressure
  const ts = new TransformStream(
    {
      transform(chunk: string, ctrl: any) {
        ctrl.enqueue(chunk.toUpperCase())
      },
    },
    new CountQueuingStrategy({ highWaterMark: 1 }),
    new CountQueuingStrategy({ highWaterMark: 1 }),
  )
  const tw = ts.writable.getWriter()
  const tr = ts.readable.getReader()
  const twp = tw.write('hi')
  const tr1 = await tr.read()
  await twp
  await tw.close()

  return [
    w1,
    needDrain,
    drained,
    seen.join('+'),
    piped.join(''),
    ds0,
    ds1,
    ds2,
    wSeen.join(','),
    pullsBeforeRead,
    got.join(','),
    tr1.value,
  ].join('|')
}

function testParsePkcs12(): string {
  const buf = Buffer.from(P12_B64, 'base64')
  const parsed = (crypto as any).parsePKCS12(buf, { passphrase: 'jex53' })
  const data = Buffer.from('p12-sig-53')
  const sig = crypto.sign(null, data, parsed.privateKey)
  const ok = crypto.verify(null, data, parsed.certificate.publicKey, sig)
  let badMac = ''
  try {
    ;(crypto as any).parsePKCS12(buf, { passphrase: 'wrong' })
  } catch (e: any) {
    badMac = e.code
  }
  let badDer = ''
  try {
    ;(crypto as any).parsePKCS12(Buffer.from([0x30, 0x01]))
  } catch (e: any) {
    badDer = e.code
  }
  return [
    parsed.privateKey.asymmetricKeyType,
    parsed.certificate instanceof X509Certificate,
    parsed.certificate.subject.includes('jex-p12-53'),
    parsed.additionalCertificates.length,
    ok,
    badMac,
    badDer,
  ].join('|')
}

async function main() {
  const rounds = process.argv[2] === 'long' ? 3 : 1
  let hOut = ''
  let h2Out = ''
  let sOut = ''
  let p12Out = ''
  for (let i = 0; i < rounds; i++) {
    hOut = await testHttpPoolAndStreaming()
    h2Out = await testHttp2ServerPush()
    sOut = await testStreamBackpressure()
    p12Out = testParsePkcs12()
  }
  console.log('http:', hOut)
  console.log('http2:', h2Out)
  console.log('stream:', sOut)
  console.log('pkcs12:', p12Out)
}

await main()
