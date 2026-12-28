import fs from 'node:fs'
import https from 'node:https'
import os from 'node:os'
import path from 'node:path'
import readline from 'node:readline'
import readlinePromises from 'node:readline/promises'
import { PassThrough, Readable, Transform, Writable } from 'node:stream'
import { pipeline } from 'node:stream/promises'
import { ReadableStream as WebRS } from 'node:stream/web'
import zlib from 'node:zlib'

async function testFsAndZlibStreams(dir: string) {
  const f1 = path.join(dir, 'sample.txt')
  const fEmpty = path.join(dir, 'empty.txt')
  const fGz = path.join(dir, 'sample.gz')
  const fOut = path.join(dir, 'sample.out')

  const ws = fs.createWriteStream(f1)
  console.log(ws instanceof Writable)
  await new Promise<void>((resolve, reject) => {
    ws.on('error', reject)
    ws.on('finish', () => resolve())
    ws.write('01234')
    ws.end('56789')
  })
  const wsAppend = fs.createWriteStream(f1, { flags: 'a' })
  await new Promise<void>((resolve, reject) => {
    wsAppend.on('error', reject)
    wsAppend.on('finish', () => resolve())
    wsAppend.end('ABC')
  })
  const wsEmpty = fs.createWriteStream(fEmpty)
  await new Promise<void>((resolve) => {
    wsEmpty.on('finish', () => resolve())
    wsEmpty.end()
  })

  const rs = fs.createReadStream(f1, { encoding: 'utf8', start: 2, end: 6 })
  console.log(rs instanceof Readable)
  let sliceText = ''
  await new Promise<void>((resolve, reject) => {
    rs.on('data', (c: string) => {
      sliceText += c
    })
    rs.on('end', () => resolve())
    rs.on('error', reject)
  })
  console.log(sliceText, fs.readFileSync(f1, 'utf8'), fs.readFileSync(fEmpty, 'utf8').length)

  const missingCode = await new Promise<string>((resolve) => {
    const bad = fs.createReadStream(path.join(dir, 'nope.txt'))
    bad.on('error', (e: any) => resolve(e.code))
  })
  console.log('fs-err', missingCode)

  const gz = zlib.createGzip()
  console.log(gz instanceof Transform)
  await pipeline(fs.createReadStream(f1), gz, fs.createWriteStream(fGz))
  await pipeline(fs.createReadStream(fGz), zlib.createGunzip(), fs.createWriteStream(fOut))
  const roundtrip = fs.readFileSync(fOut, 'utf8')

  const defOut: Buffer[] = []
  await pipeline(
    Readable.from(['deflate-stream-data'], { objectMode: false }),
    zlib.createDeflate(),
    zlib.createUnzip(),
    new Writable({
      write: (c: Buffer, _e: string, cb: () => void) => {
        defOut.push(c)
        cb()
      },
    }),
  )
  const rawOut: Buffer[] = []
  await pipeline(
    Readable.from(['raw-stream-data'], { objectMode: false }),
    zlib.createDeflateRaw(),
    zlib.createInflateRaw(),
    new Writable({
      write: (c: Buffer, _e: string, cb: () => void) => {
        rawOut.push(c)
        cb()
      },
    }),
  )
  console.log(
    roundtrip === '0123456789ABC',
    Buffer.concat(defOut).toString('utf8'),
    Buffer.concat(rawOut).toString('utf8'),
  )

  try {
    await pipeline(
      Readable.from(['not-gzip'], { objectMode: false }),
      zlib.createGunzip(),
      new Writable({ write: (_c: Buffer, _e: string, cb: () => void) => cb() }),
    )
    console.log('missed-zerr')
  } catch (e: any) {
    console.log('zlib-err', e instanceof Error, e.code)
  }
}

async function testReadline() {
  const input = new PassThrough()
  const rl = readline.createInterface({ input })
  const lines: string[] = []
  const done = new Promise<void>((resolve) => {
    rl.on('line', (l: string) => lines.push(l))
    rl.on('close', () => resolve())
  })
  input.write('first\nsecond\r')
  input.write('\nthird\r\nlast')
  input.end()
  await done
  console.log('rl', lines.join('|'))

  const qIn = new PassThrough()
  const qOut = new PassThrough()
  const prompts: string[] = []
  qOut.setEncoding('utf8')
  qOut.on('data', (s: string) => prompts.push(s))
  const rlp = readlinePromises.createInterface({ input: qIn, output: qOut })
  const ansP = rlp.question('who? ')
  qIn.write('Ada\n')
  const ans = await ansP
  rlp.close()
  qIn.end()
  qOut.end()
  console.log('rlp', ans, prompts.join(''))
}

async function testWebStreams() {
  let pullCount = 0
  const rs = new ReadableStream({
    pull: (ctrl) => {
      pullCount += 1
      if (pullCount <= 3) ctrl.enqueue(`c${pullCount}`)
      else ctrl.close()
    },
  })
  console.log(rs instanceof ReadableStream, rs instanceof WebRS, rs.locked)

  const [b1, b2] = rs.tee()
  const readAll = async (stream: ReadableStream): Promise<string[]> => {
    const r = stream.getReader()
    const out: string[] = []
    while (true) {
      const step = await r.read()
      if (step.done) break
      out.push(step.value)
    }
    r.releaseLock()
    return out
  }
  const [a1, a2] = await Promise.all([readAll(b1), readAll(b2)])
  console.log('tee', a1.join(','), a2.join(','))

  const collected: string[] = []
  const ws = new WritableStream({
    write: (chunk: string) => {
      collected.push(chunk)
    },
    close: () => {
      collected.push('END')
    },
  })
  const ts = new TransformStream({
    transform: (chunk: string, ctrl) => {
      ctrl.enqueue(chunk.toUpperCase())
    },
    flush: (ctrl) => {
      ctrl.enqueue('!')
    },
  })
  console.log(ws instanceof WritableStream, ts instanceof TransformStream)
  const src = new ReadableStream({
    start: (ctrl) => {
      ctrl.enqueue('a')
      ctrl.enqueue('b')
      ctrl.close()
    },
  })
  await src.pipeThrough(ts).pipeTo(ws)
  console.log('pipeTo', collected.join('-'))

  const blob = new Blob(['blob-stream'])
  const bChunks = await readAll(blob.stream())
  const resp = new Response('resp-stream')
  const rChunks = await readAll(resp.body!)
  console.log(
    Buffer.concat(bChunks as unknown as Uint8Array[]).toString('utf8'),
    Buffer.concat(rChunks as unknown as Uint8Array[]).toString('utf8'),
  )
}

async function testFormDataAndHttps() {
  const fd = new FormData()
  fd.append('k', '1')
  fd.append('k', '2')
  fd.append('b', 'keep')
  fd.set('k', 'only')
  fd.append('f', new Blob(['hello-file'], { type: 'text/plain' }), 'hi.txt')
  const pairs: string[] = []
  for (const [k, v] of fd) {
    pairs.push(typeof v === 'string' ? `${k}=${v}` : `${k}@${(v as File).name}`)
  }
  console.log('fd', fd.has('k'), fd.get('k'), fd.getAll('k').length, pairs.join(','))

  const res = new Response(fd)
  const ct = res.headers.get('content-type') ?? ''
  const parsed = await res.formData()
  const pf = parsed.get('f') as File
  console.log(
    ct.startsWith('multipart/form-data; boundary='),
    parsed.get('k'),
    parsed.get('b'),
    pf instanceof File,
    pf.name,
    await pf.text(),
  )

  const urlRes = new Response('a=1&b=hi+there&a=2', {
    headers: { 'content-type': 'application/x-www-form-urlencoded' },
  })
  const ufd = await urlRes.formData()
  console.log('urlfd', ufd.getAll('a').join(','), ufd.get('b'))

  console.log('https', typeof https.request, typeof https.get)
}

async function run() {
  if (process.argv[2] === 'long') {
    let total = 0
    for (let i = 0; i < 300; i++) {
      const rs = new ReadableStream({
        start: (c) => {
          c.enqueue('x')
          c.close()
        },
      })
      const r = rs.getReader()
      const step = await r.read()
      if (!step.done) total += step.value.length
      r.releaseLock()
      const fd = new FormData()
      fd.append('n', 'v')
      if (fd.has('n')) total += 1
    }
    console.log('long', total)
    return
  }
  const dir = path.join(os.tmpdir(), `jex-a22-test-${process.pid}-${Date.now()}`)
  fs.mkdirSync(dir, { recursive: true })
  try {
    await testFsAndZlibStreams(dir)
    await testReadline()
    await testWebStreams()
    await testFormDataAndHttps()
  } finally {
    fs.rmSync(dir, { recursive: true, force: true })
  }
}

run()
