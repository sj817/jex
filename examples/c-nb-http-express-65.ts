import { Buffer } from 'node:buffer'
import http from 'node:http'
import net from 'node:net'

const LARGE_BODY = `${'A'.repeat(2 * 1024 * 1024)}:END`
const CRLF2 = Buffer.from('\r\n\r\n')
const CRLF = Buffer.from('\r\n')

function parseHttp(buf: Buffer, isHead = false): { head: string; body: Buffer; consumed: number } | null {
  const hdrEnd = buf.indexOf(CRLF2)
  if (hdrEnd === -1) return null
  const head = buf.subarray(0, hdrEnd).toString('latin1')
  const lower = head.toLowerCase()
  const bodyStart = hdrEnd + 4
  if (isHead) return { head, body: Buffer.alloc(0), consumed: bodyStart }
  const clIdx = lower.indexOf('\r\ncontent-length:')
  if (clIdx !== -1) {
    const valEnd = lower.indexOf('\r\n', clIdx + 17)
    const len = Number.parseInt(
      lower.slice(clIdx + 17, valEnd === -1 ? lower.length : valEnd).trim(),
      10,
    )
    if (buf.length < bodyStart + len) return null
    return { head, body: buf.subarray(bodyStart, bodyStart + len), consumed: bodyStart + len }
  }
  if (lower.includes('\r\ntransfer-encoding:') && lower.includes('chunked')) {
    let pos = bodyStart
    const parts: Buffer[] = []
    while (pos < buf.length) {
      const lineEnd = buf.indexOf(CRLF, pos)
      if (lineEnd === -1) return null
      const sizeStr = buf.subarray(pos, lineEnd).toString('ascii')
      const semi = sizeStr.indexOf(';')
      const size = Number.parseInt((semi === -1 ? sizeStr : sizeStr.slice(0, semi)).trim(), 16)
      const dataStart = lineEnd + 2
      if (size === 0) {
        if (buf.length < dataStart + 2) return null
        return { head, body: Buffer.concat(parts), consumed: dataStart + 2 }
      }
      if (buf.length < dataStart + size + 2) return null
      parts.push(buf.subarray(dataStart, dataStart + size))
      pos = dataStart + size + 2
    }
    return null
  }
  return null
}

function peekNeedBytes(first: Buffer, isHead: boolean): number {
  const hdrEnd = first.indexOf(CRLF2)
  if (hdrEnd === -1 || isHead) return 0
  const lower = first.subarray(0, hdrEnd).toString('latin1').toLowerCase()
  const clIdx = lower.indexOf('\r\ncontent-length:')
  if (clIdx === -1) return 0
  const valEnd = lower.indexOf('\r\n', clIdx + 17)
  const len = Number.parseInt(
    lower.slice(clIdx + 17, valEnd === -1 ? lower.length : valEnd).trim(),
    10,
  )
  return Number.isFinite(len) && len > 0 ? hdrEnd + 4 + len : 0
}
interface ParsedResp {
  head: string
  body: Buffer
}

class RawClient {
  sock: net.Socket
  chunks: Buffer[] = []
  totalBytes = 0
  closed = false
  waiterCount = 0
  waiterClose = false
  waiterHead = false
  waiterOut: ParsedResp[] = []
  waiterResolve: ((res: ParsedResp[]) => void) | null = null

  constructor(sock: net.Socket) {
    this.sock = sock
    sock.on('data', (c: Buffer) => {
      this.chunks.push(c)
      this.totalBytes += c.length
      this.drain()
    })
    sock.on('close', () => {
      this.closed = true
      this.drain()
    })
  }

  flat(): Buffer {
    if (this.chunks.length === 0) return Buffer.alloc(0)
    if (this.chunks.length === 1) return this.chunks[0]
    const merged = Buffer.concat(this.chunks)
    this.chunks = [merged]
    return merged
  }

  setBuf(b: Buffer): void {
    this.chunks = b.length > 0 ? [b] : []
    this.totalBytes = b.length
  }

  drain(): void {
    const done = this.waiterResolve
    if (!done) return
    while (this.waiterOut.length < this.waiterCount) {
      if (this.totalBytes < 16 && !this.closed) break
      if (!this.closed && this.chunks.length > 1) {
        const need = peekNeedBytes(this.chunks[0], this.waiterHead)
        if (need > this.totalBytes) break
      }
      const buf = this.flat()
      if (buf.length >= 12 && buf.subarray(0, 12).toString('latin1') === 'HTTP/1.1 100') {
        const cEnd = buf.indexOf(CRLF2)
        if (cEnd === -1) break
        this.setBuf(buf.subarray(cEnd + 4))
        continue
      }
      const parsed = parseHttp(buf, this.waiterHead)
      if (!parsed) {
        if (this.closed && this.waiterClose && this.waiterOut.length < this.waiterCount) {
          const hdrEnd = buf.indexOf(CRLF2)
          if (hdrEnd !== -1) {
            this.waiterOut.push({
              head: buf.subarray(0, hdrEnd).toString('latin1'),
              body: buf.subarray(hdrEnd + 4),
            })
            this.setBuf(Buffer.alloc(0))
          }
        }
        break
      }
      this.waiterOut.push({ head: parsed.head, body: parsed.body })
      this.setBuf(buf.subarray(parsed.consumed))
    }
    if (this.waiterOut.length >= this.waiterCount || (this.closed && this.waiterOut.length > 0)) {
      const result = this.waiterOut
      this.waiterOut = []
      this.waiterResolve = null
      done(result)
    }
  }

  readResp(count = 1, waitClose = false, isHead = false): Promise<ParsedResp[]> {
    return new Promise((resDone) => {
      this.waiterCount = count
      this.waiterClose = waitClose
      this.waiterHead = isHead
      this.waiterOut = []
      this.waiterResolve = resDone
      this.drain()
    })
  }

  close(): Promise<void> {
    if (this.closed) return Promise.resolve()
    return new Promise((done) => {
      this.sock.once('close', () => done())
      this.sock.end()
      this.sock.destroy()
    })
  }
}

function connectClient(port: number): Promise<RawClient> {
  return new Promise((resolve, reject) => {
    const sock = net.connect({ host: '127.0.0.1', port })
    const onErr = (err: Error) => reject(err)
    sock.once('error', onErr)
    sock.once('connect', () => {
      sock.removeListener('error', onErr)
      resolve(new RawClient(sock))
    })
  })
}

const savedReqs: http.IncomingMessage[] = []
const server = http.createServer((req, res) => {
  const url = req.url ?? '/'
  if (url === '/ka-first') {
    savedReqs.push(req)
    res.setHeader('content-type', 'text/plain')
    res.end('first')
    return
  }
  if (url === '/ka-second') {
    const prev = savedReqs[0]
    res.setHeader('content-type', 'text/plain')
    res.end(`${prev?.method}:${prev?.url}:${prev?.headers['x-tag']}`)
    return
  }
  if (url === '/pipe-1') {
    setTimeout(() => {
      res.setHeader('content-type', 'text/plain')
      res.end('p1')
    }, 15)
    return
  }
  if (url === '/pipe-2' || url === '/pipe-3') {
    res.setHeader('content-type', 'text/plain')
    res.end(url === '/pipe-2' ? 'p2' : 'p3')
    return
  }
  if (url === '/chunked') {
    const parts: Buffer[] = []
    req.on('data', (c: Buffer) => parts.push(c))
    req.on('end', () => {
      const body = Buffer.concat(parts).toString('utf8')
      res.setHeader('content-type', 'text/plain')
      res.write(`echo:${body.slice(0, 5)}`)
      res.end(body.slice(5))
    })
    return
  }
  if (url === '/head-check') {
    res.setHeader('content-type', 'text/plain')
    res.setHeader('x-head-ok', 'yes')
    res.end('head-body')
    return
  }
  if (url === '/v10-ka' || url === '/v11-close' || url === '/relisten') { const b = `ok:${url}`; res.setHeader('content-type', 'text/plain'); res.setHeader('content-length', String(b.length)); res.end(b); return }
  if (url === '/large') {
    res.setHeader('content-type', 'text/plain')
    res.setHeader('content-length', String(LARGE_BODY.length))
    res.end(LARGE_BODY)
    return
  }
  if (url === '/slow-close') {
    setTimeout(() => {
      res.setHeader('content-type', 'text/plain')
      res.end('slow-done')
    }, 25)
    return
  }
  res.setHeader('content-type', 'text/plain')
  res.end(`ok:${url}`)
})

const listen = () =>
  new Promise<number>((r) => {
    server.listen(0, '127.0.0.1', () => r((server.address() as { port: number }).port))
  })
const closeSrv = () => new Promise<void>((r) => server.close(() => r()))

const port1 = await listen()
try {
  // 1. Keep-Alive + cross-response req lifetime (防 UAF)
  const c1 = await connectClient(port1)
  c1.sock.write(
    `GET /ka-first HTTP/1.1\r\nHost: 127.0.0.1:${port1}\r\nX-Tag: alpha65\r\nConnection: keep-alive\r\n\r\n`,
  )
  const [ka1] = await c1.readResp(1)
  c1.sock.write(
    `GET /ka-second HTTP/1.1\r\nHost: 127.0.0.1:${port1}\r\nConnection: keep-alive\r\n\r\n`,
  )
  const [ka2] = await c1.readResp(1)
  console.log('KA:', ka1.body.toString('utf8'), ka2.body.toString('utf8'))

  // 2. TCP Pipeline strict ordering
  c1.sock.write(
    `GET /pipe-1 HTTP/1.1\r\nHost: 127.0.0.1:${port1}\r\n\r\n` +
      `GET /pipe-2 HTTP/1.1\r\nHost: 127.0.0.1:${port1}\r\n\r\n` +
      `GET /pipe-3 HTTP/1.1\r\nHost: 127.0.0.1:${port1}\r\n\r\n`,
  )
  const pipeRes = await c1.readResp(3)
  console.log('PIPE:', pipeRes.map((r) => r.body.toString('utf8')).join(','))

  // 3. Chunked request (with ;ext=alpha & delayed chunks) + streamed response + Expect: 100-continue + HEAD
  c1.sock.write(
    `POST /chunked HTTP/1.1\r\nHost: 127.0.0.1:${port1}\r\nTransfer-Encoding: chunked\r\nExpect: 100-continue\r\n\r\n`,
  )
  await new Promise<void>((r) => setTimeout(r, 10))
  c1.sock.write('5;ext=alpha\r\nhello\r\n')
  await new Promise<void>((r) => setTimeout(r, 10))
  c1.sock.write('6\r\n world\r\n0\r\n\r\n')
  const [chkRes] = await c1.readResp(1)
  c1.sock.write(`HEAD /head-check HTTP/1.1\r\nHost: 127.0.0.1:${port1}\r\n\r\n`)
  const [headRes] = await c1.readResp(1, false, true)
  const headOk = headRes.head.toLowerCase().includes('x-head-ok: yes')
  console.log('CHUNK:', chkRes.body.toString('utf8'), 'HEAD:', headOk, headRes.body.length)
  await c1.close()

  // 4. Large 2MB+ response on keep-alive & Connection: close
  const cLargeKa = await connectClient(port1)
  cLargeKa.sock.write(
    `GET /large HTTP/1.1\r\nHost: 127.0.0.1:${port1}\r\nConnection: keep-alive\r\n\r\n`,
  )
  const [lk] = await cLargeKa.readResp(1)
  const lkBody = lk.body.toString('utf8')
  console.log('LARGE_KA:', lkBody.length, lkBody.startsWith('AAAA'), lkBody.endsWith(':END'))
  await cLargeKa.close()

  const cLargeClose = await connectClient(port1)
  cLargeClose.sock.write(
    `GET /large HTTP/1.1\r\nHost: 127.0.0.1:${port1}\r\nConnection: close\r\n\r\n`,
  )
  const [lc] = await cLargeClose.readResp(1)
  const lcBody = lc.body.toString('utf8')
  console.log('LARGE_CLOSE:', lcBody.length, lcBody.startsWith('AAAA'), lcBody.endsWith(':END'))
  await cLargeClose.close()

  // 5. Connection: close & HTTP/1.0 negotiation
  const c10 = await connectClient(port1)
  c10.sock.write(
    `GET /v10-ka HTTP/1.0\r\nHost: 127.0.0.1:${port1}\r\nConnection: keep-alive\r\n\r\n`,
  )
  const [r10a] = await c10.readResp(1)
  await c10.close()
  const c11c = await connectClient(port1)
  c11c.sock.write(
    `GET /v11-close HTTP/1.1\r\nHost: 127.0.0.1:${port1}\r\nConnection: close\r\n\r\n`,
  )
  const [r10b] = await c11c.readResp(1)
  await c11c.close()
  console.log('HTTP10:', r10a.body.toString('utf8'), r10b.body.toString('utf8'))

  // 6. Graceful server.close() waiting in-flight async + relisten reusing listener
  const cSlow = await connectClient(port1)
  cSlow.sock.write(`GET /slow-close HTTP/1.1\r\nHost: 127.0.0.1:${port1}\r\n\r\n`)
  await new Promise<void>((r) => setTimeout(r, 5))
  const closing = closeSrv()
  const [slowRes] = await cSlow.readResp(1)
  await closing
  await cSlow.close()
  const port2 = await listen()
  const cRe = await connectClient(port2)
  cRe.sock.write(`GET /relisten HTTP/1.1\r\nHost: 127.0.0.1:${port2}\r\nConnection: close\r\n\r\n`)
  const [reRes] = await cRe.readResp(1)
  console.log('RELISTEN:', slowRes.body.toString('utf8'), reRes.body.toString('utf8'))
  await cRe.close()
} finally {
  if (server.listening) await closeSrv()
}
