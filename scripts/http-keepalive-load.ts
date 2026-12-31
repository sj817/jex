import { Buffer } from 'node:buffer'
import net from 'node:net'

export interface KeepAliveOptions {
  readonly warmupReqs?: number
  readonly seqReqs?: number
  readonly concConns?: number
  readonly concWarmupPerConn?: number
  readonly concPerConn?: number
}

export interface KeepAliveResult {
  readonly rps: number
  readonly concRps: number
}

export const DEFAULT_WARMUP_REQS = 100
export const DEFAULT_SEQ_REQS = 1500
export const DEFAULT_CONC_CONNS = 32
export const DEFAULT_CONC_WARMUP = 2
export const DEFAULT_CONC_PER_CONN = 250

const HEADER_END = Buffer.from('\r\n\r\n')
const CHUNK_END = Buffer.from('\r\n')

class KeepAliveClient {
  private readonly socket: net.Socket
  private readonly reqBuf: Buffer
  private buf: Buffer = Buffer.alloc(0)
  private waiters: Array<{ resolve: () => void; reject: (err: Error) => void }> = []
  private closed = false
  private fatalErr: Error | null = null

  private constructor(socket: net.Socket, reqBuf: Buffer) {
    this.socket = socket
    this.reqBuf = reqBuf
    socket.setNoDelay(true)
    socket.on('data', (chunk: Buffer) => this.onData(chunk))
    socket.on('error', (err: Error) => this.fail(err))
    socket.on('close', () => {
      this.closed = true
      if (this.waiters.length > 0) {
        this.fail(new Error('socket closed unexpectedly'))
      }
    })
  }

  static connect(port: number, reqBuf: Buffer): Promise<KeepAliveClient> {
    return new Promise<KeepAliveClient>((resolve, reject) => {
      const socket = net.connect({ host: '127.0.0.1', port })
      const onError = (err: Error) => reject(err)
      socket.once('error', onError)
      socket.once('connect', () => {
        socket.removeListener('error', onError)
        resolve(new KeepAliveClient(socket, reqBuf))
      })
    })
  }

  private fail(err: Error): void {
    this.fatalErr = this.fatalErr ?? err
    while (this.waiters.length > 0) {
      this.waiters.shift()?.reject(this.fatalErr)
    }
  }

  private onData(chunk: Buffer): void {
    this.buf = this.buf.length === 0 ? chunk : Buffer.concat([this.buf, chunk])
    this.drainResponses()
  }

  private drainResponses(): void {
    while (this.waiters.length > 0) {
      const consumed = parseHttpResponse(this.buf)
      if (consumed === -1) {
        return
      }
      if (typeof consumed === 'string') {
        this.fail(new Error(consumed))
        this.socket.destroy()
        return
      }
      this.buf = consumed === this.buf.length ? Buffer.alloc(0) : this.buf.subarray(consumed)
      this.waiters.shift()?.resolve()
    }
  }

  sendMany(count: number): Promise<void> {
    if (count <= 0) {
      return Promise.resolve()
    }
    return new Promise<void>((resolve, reject) => {
      let remaining = count
      const step = (): void => {
        if (this.fatalErr || this.closed) {
          reject(this.fatalErr ?? new Error('socket closed'))
          return
        }
        this.waiters.push({
          resolve: () => {
            remaining--
            if (remaining === 0) {
              resolve()
            } else {
              step()
            }
          },
          reject,
        })
        this.socket.write(this.reqBuf)
      }
      step()
    })
  }

  close(): Promise<void> {
    if (this.closed) {
      return Promise.resolve()
    }
    return new Promise<void>((resolve) => {
      this.socket.once('close', () => resolve())
      this.socket.end()
      this.socket.destroy()
    })
  }
}

function parseHttpResponse(buf: Buffer): number | -1 | string {
  const headerEnd = buf.indexOf(HEADER_END)
  if (headerEnd === -1) {
    return -1
  }
  const headerText = buf.subarray(0, headerEnd).toString('latin1')
  const firstLineEnd = headerText.indexOf('\r\n')
  const statusLine = firstLineEnd === -1 ? headerText : headerText.slice(0, firstLineEnd)
  const sp1 = statusLine.indexOf(' ')
  const status = sp1 === -1 ? 0 : Number.parseInt(statusLine.slice(sp1 + 1, sp1 + 4), 10)
  if (status !== 200) {
    return `unexpected HTTP status ${status || statusLine}`
  }
  const bodyStart = headerEnd + 4
  const lower = headerText.toLowerCase()
  const clIdx = lower.indexOf('\r\ncontent-length:')
  if (clIdx !== -1) {
    const valStart = clIdx + 17
    const valEnd = lower.indexOf('\r\n', valStart)
    const contentLen = Number.parseInt(
      lower.slice(valStart, valEnd === -1 ? lower.length : valEnd).trim(),
      10,
    )
    if (!Number.isFinite(contentLen) || contentLen < 0) {
      return 'invalid Content-Length'
    }
    const total = bodyStart + contentLen
    return buf.length >= total ? total : -1
  }
  if (lower.includes('\r\ntransfer-encoding:') && lower.includes('chunked')) {
    return parseChunkedBody(buf, bodyStart)
  }
  return 'missing Content-Length or chunked Transfer-Encoding'
}

function parseChunkedBody(buf: Buffer, start: number): number | -1 | string {
  let pos = start
  while (pos < buf.length) {
    const lineEnd = buf.indexOf(CHUNK_END, pos)
    if (lineEnd === -1) {
      return -1
    }
    const sizeRaw = buf.subarray(pos, lineEnd).toString('ascii')
    const semi = sizeRaw.indexOf(';')
    const size = Number.parseInt((semi === -1 ? sizeRaw : sizeRaw.slice(0, semi)).trim(), 16)
    if (!Number.isFinite(size) || size < 0) {
      return 'invalid chunk size'
    }
    const dataStart = lineEnd + 2
    if (size === 0) {
      const end = dataStart + 2
      return buf.length >= end ? end : -1
    }
    const nextPos = dataStart + size + 2
    if (buf.length < nextPos) {
      return -1
    }
    pos = nextPos
  }
  return -1
}

export async function runKeepAliveBench(
  port: number,
  benchPath: string,
  opts: KeepAliveOptions = {},
): Promise<KeepAliveResult> {
  const warmupReqs = opts.warmupReqs ?? DEFAULT_WARMUP_REQS
  const seqReqs = opts.seqReqs ?? DEFAULT_SEQ_REQS
  const concConns = opts.concConns ?? DEFAULT_CONC_CONNS
  const concWarmup = opts.concWarmupPerConn ?? DEFAULT_CONC_WARMUP
  const concPerConn = opts.concPerConn ?? DEFAULT_CONC_PER_CONN
  const reqBuf = Buffer.from(
    `GET ${benchPath} HTTP/1.1\r\nHost: 127.0.0.1:${port}\r\nConnection: keep-alive\r\n\r\n`,
  )

  const seqClient = await KeepAliveClient.connect(port, reqBuf)
  let rps = 0
  try {
    await seqClient.sendMany(warmupReqs)
    const t0 = performance.now()
    await seqClient.sendMany(seqReqs)
    rps = seqReqs / ((performance.now() - t0) / 1000)
  } finally {
    await seqClient.close()
  }

  const pool = await Promise.all(
    Array.from({ length: concConns }, () => KeepAliveClient.connect(port, reqBuf)),
  )
  let concRps = 0
  try {
    await Promise.all(pool.map((c) => c.sendMany(concWarmup)))
    const t1 = performance.now()
    await Promise.all(pool.map((c) => c.sendMany(concPerConn)))
    concRps = (concConns * concPerConn) / ((performance.now() - t1) / 1000)
  } finally {
    await Promise.all(pool.map((c) => c.close()))
  }
  return { rps, concRps }
}
