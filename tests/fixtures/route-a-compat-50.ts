// Stage 22 ARC fixture: EventEmitter.prototype mixin (object + function), HTTP POST body chunks, fs.createReadStream({ start, end }).pipe(res).
import EventEmitter from 'node:events'
import fs from 'node:fs'
import http from 'node:http'
import os from 'node:os'
import path from 'node:path'

function testProtoMixin(tag: string) {
  const names = Object.getOwnPropertyNames(EventEmitter.prototype)
  const hasCore =
    names.includes('on') &&
    names.includes('once') &&
    names.includes('off') &&
    names.includes('emit') &&
    names.includes('listeners') &&
    names.includes('listenerCount')

  // Mixin onto a plain object
  const plain: any = {}
  Object.assign(plain, EventEmitter.prototype)
  const plainLog: string[] = []
  const onMsg = (v: string) => {
    plainLog.push(`on:${v}`)
  }
  const onceMsg = (v: string) => {
    plainLog.push(`once:${v}`)
  }
  plain.on('msg', onMsg)
  plain.once('msg', onceMsg)
  const pBefore = plain.listenerCount('msg')
  const pListLen = plain.listeners('msg').length
  const pEmit1 = plain.emit('msg', `${tag}1`)
  const pAfterOnce = plain.listenerCount('msg')
  plain.off('msg', onMsg)
  const pEmit2 = plain.emit('msg', `${tag}2`)
  const pAfterOff = plain.listenerCount('msg')

  // Mixin onto a function (Express/Polka app pattern)
  const fn: any = function handle(x: number) {
    return x * 2
  }
  Object.assign(fn, EventEmitter.prototype)
  const fnLog: string[] = []
  const onMount = (v: string) => {
    fnLog.push(`mount:${v}`)
  }
  const onceReady = (v: string) => {
    fnLog.push(`ready:${v}`)
  }
  fn.on('mount', onMount)
  fn.once('ready', onceReady)
  const fBefore = fn.listenerCount('mount')
  const fListLen = fn.listeners('mount').length
  const fEmit1 = fn.emit('mount', tag)
  const fEmit2 = fn.emit('ready', tag)
  const fEmit3 = fn.emit('ready', 'skip')
  fn.off('mount', onMount)
  const fAfterOff = fn.listenerCount('mount')
  const fEmit4 = fn.emit('mount', 'gone')

  return [
    hasCore,
    pBefore,
    pListLen,
    pEmit1,
    pAfterOnce,
    pEmit2,
    pAfterOff,
    plainLog.join('|'),
    fn(21),
    fBefore,
    fListLen,
    fEmit1,
    fEmit2,
    fEmit3,
    fAfterOff,
    fEmit4,
    fnLog.join('|'),
  ].join(',')
}

async function testHttpPostAndFilePipe(rounds: number) {
  const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), 'jex-routea-50-'))
  const tmpFile = path.join(tmpDir, 'payload.txt')
  fs.writeFileSync(tmpFile, '__Hello-Jex!__tail', 'utf8')

  const server = http.createServer((req, res) => {
    if (req.method === 'POST' && req.url === '/echo') {
      let allBuf = true
      const chunks: Buffer[] = []
      req.on('data', (chunk: Buffer) => {
        if (!Buffer.isBuffer(chunk)) allBuf = false
        chunks.push(chunk)
      })
      req.on('end', () => {
        const raw = Buffer.concat(chunks).toString('utf8')
        const parsed = JSON.parse(raw) as { msg: string; n: number }
        res.writeHead(200, { 'content-type': 'application/json' })
        res.end(JSON.stringify({ ok: true, isBuf: allBuf, msg: parsed.msg, n: parsed.n }))
      })
      return
    }
    if (req.method === 'GET' && req.url === '/slice') {
      res.writeHead(200, { 'content-type': 'text/plain' })
      fs.createReadStream(tmpFile, { start: 2, end: 11 }).pipe(res)
      return
    }
    if (req.method === 'GET' && req.url === '/full') {
      res.writeHead(200, { 'content-type': 'text/plain' })
      fs.createReadStream(tmpFile).pipe(res)
      return
    }
    res.writeHead(404)
    res.end('miss')
  })

  try {
    await new Promise<void>((resolve) => {
      server.listen(0, '127.0.0.1', () => resolve())
    })
    const addr = server.address() as { port: number }
    const base = `http://127.0.0.1:${addr.port}`

    let lastEcho = ''
    let lastSlice = ''
    let lastFull = ''
    let sum = 0
    for (let i = 0; i < rounds; i++) {
      const rPost = await fetch(`${base}/echo`, {
        method: 'POST',
        headers: { 'content-type': 'application/json' },
        body: JSON.stringify({ msg: `m${i}`, n: i + 1 }),
      })
      const postBody = (await rPost.json()) as {
        ok: boolean
        isBuf: boolean
        msg: string
        n: number
      }
      sum += postBody.n
      lastEcho = `${rPost.status}:${postBody.ok}:${postBody.isBuf}:${postBody.msg}:${postBody.n}`

      const rSlice = await fetch(`${base}/slice`)
      lastSlice = `${rSlice.status}:${await rSlice.text()}`

      const rFull = await fetch(`${base}/full`)
      lastFull = `${rFull.status}:${await rFull.text()}`
    }
    return { lastEcho, lastSlice, lastFull, sum }
  } finally {
    await new Promise<void>((resolve) => {
      server.close(() => resolve())
    })
    fs.rmSync(tmpDir, { recursive: true, force: true })
  }
}

async function main() {
  const mode = process.argv[2] ?? ''
  const eeRounds = mode === 'long' ? 200 : 2
  let lastMixin = ''
  for (let i = 0; i < eeRounds; i++) {
    lastMixin = testProtoMixin(`r${i}`)
  }
  const httpRounds = mode === 'long' ? 12 : 2
  const httpRes = await testHttpPostAndFilePipe(httpRounds)
  console.log('mixin:', lastMixin)
  console.log('http-post:', httpRes.lastEcho, 'sum=' + httpRes.sum)
  console.log('http-pipe:', httpRes.lastSlice, httpRes.lastFull)
}

await main()
