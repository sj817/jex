import dgram from 'node:dgram'
import dns from 'node:dns'
import dnsPromises from 'node:dns/promises'
import net, { Server, Socket } from 'node:net'
import stream, { Duplex, PassThrough, Readable, Transform, Writable } from 'node:stream'
import streamPromises from 'node:stream/promises'

async function testStreams() {
  const r = Readable.from(['a', 'b', 'c'])
  const items: string[] = []
  const rDone = new Promise<void>((resolve) => {
    r.on('data', (x: string) => items.push(x))
    r.on('end', () => resolve())
  })
  await rDone
  console.log(
    r instanceof Readable,
    r instanceof Writable,
    r.readableEnded,
    items.join('-'),
  )

  const manual = new Readable({
    read: () => {},
  })
  manual.setEncoding('utf8')
  manual.push('hi ')
  manual.push(Buffer.from('there'))
  manual.push(null)
  const p1 = manual.read()
  const p2 = manual.read()
  const p3 = manual.read()
  console.log(p1, p2, p3 === null)

  let finalCalled = false
  const collected: string[] = []
  const tx = new Transform({
    transform: (chunk: Buffer, _enc: string, cb: (err?: Error | null, data?: string) => void) => {
      cb(null, `[${chunk.toString('utf8')}]`)
    },
    flush: (cb: (err?: Error | null, data?: string) => void) => {
      cb(null, '!')
    },
  })
  const pass = new PassThrough()
  const w = new Writable({
    write: (chunk: Buffer, _enc: string, cb: () => void) => {
      collected.push(chunk.toString('utf8'))
      cb()
    },
    final: (cb: () => void) => {
      finalCalled = true
      cb()
    },
  })
  console.log(
    tx instanceof Transform,
    tx instanceof Duplex,
    tx instanceof Readable,
    tx instanceof Writable,
    pass instanceof PassThrough,
    pass instanceof Transform,
    w instanceof Writable,
    w instanceof Readable,
  )
  const src = Readable.from(['one', 'two'], { objectMode: false })
  await streamPromises.pipeline(src, tx, pass, w)
  console.log(collected.join(''), finalCalled, w.writableEnded, w.writableFinished)

  const cbOut: string[] = []
  await new Promise<void>((resolve, reject) => {
    const s1 = Readable.from(['x', 'y'], { objectMode: false })
    const s2 = new PassThrough()
    const s3 = new Writable({
      write: (c: Buffer, _e: string, cb: () => void) => {
        cbOut.push(c.toString('utf8'))
        cb()
      },
    })
    stream.pipeline(s1, s2, s3, (err: Error | null) => {
      if (err) reject(err)
      else resolve()
    })
  })
  console.log('cb-pipe', cbOut.join(','))

  const failTx = new Transform({
    transform: (_c: Buffer, _e: string, cb: (err?: Error | null) => void) => {
      cb(new Error('tx-boom'))
    },
  })
  const failSink = new Writable({
    write: (_c: Buffer, _e: string, cb: () => void) => cb(),
  })
  try {
    await stream.promises.pipeline(Readable.from(['go'], { objectMode: false }), failTx, failSink)
    console.log('missed-pipe-err')
  } catch (e: any) {
    console.log(e instanceof Error, e.message)
  }

  const finW = new Writable({
    write: (_c: Buffer, _e: string, cb: () => void) => cb(),
  })
  const finP = streamPromises.finished(finW)
  finW.end('done')
  await finP
  console.log('finished', finW.writableFinished)
}

async function testNet() {
  const res = await new Promise<string>((resolve, reject) => {
    const srv = net.createServer((sock) => {
      let buf = ''
      sock.setEncoding('utf8')
      sock.on('data', (chunk: string) => {
        buf += chunk
      })
      sock.on('end', () => {
        sock.end(`srv:${buf}`)
      })
    })
    srv.on('error', reject)
    srv.listen(0, '127.0.0.1', () => {
      const addr = srv.address() as { address: string; family: string; port: number }
      const isSrv = srv instanceof Server
      const isListening = srv.listening
      const sock = new Socket()
      const isSock = sock instanceof Socket
      let got = ''
      sock.setEncoding('utf8')
      sock.on('data', (chunk: string) => {
        got += chunk
      })
      sock.on('end', () => {
        const info = `${isSrv}:${isListening}:${isSock}:${addr.address}:${addr.family}:${addr.port > 0}:${sock.remoteAddress}:${sock.remotePort === addr.port}:${sock.remoteFamily}:${sock.bytesRead > 0}:${sock.bytesWritten > 0}:${got}`
        srv.close(() => resolve(info))
      })
      sock.on('error', reject)
      sock.connect(addr.port, '127.0.0.1', () => {
        sock.write('part1+')
        sock.end('part2')
      })
    })
  })
  console.log(res)

  const errMsg = await new Promise<string>((resolve) => {
    const s = new Socket()
    s.on('error', (e: any) => resolve(`${e instanceof Error}:${e.message}:${s.destroyed}`))
    s.destroy(new Error('sock-abort'))
  })
  console.log(errMsg)
}

async function testDgram() {
  try {
    dgram.createSocket('udp9' as 'udp4')
    console.log('missed-dgram-type')
  } catch (e: any) {
    console.log(e instanceof Error, e.code)
  }

  const out = await new Promise<string>((resolve, reject) => {
    const s = dgram.createSocket('udp4')
    const c = dgram.createSocket('udp4')
    s.on('error', reject)
    c.on('error', reject)
    let count = 0
    const replies: string[] = []
    s.on('message', (msg: Buffer, rinfo: { address: string; family: string; port: number; size: number }) => {
      const txt = msg.toString('utf8')
      s.send(`${txt}:${rinfo.size}:${rinfo.family}`, rinfo.port, rinfo.address)
    })
    c.on('message', (msg: Buffer, rinfo: { address: string; port: number }) => {
      replies.push(`${msg.toString('utf8')}@${rinfo.address}`)
      count += 1
      if (count === 2) {
        c.close(() => s.close(() => resolve(replies.join('|'))))
      }
    })
    s.bind(0, '127.0.0.1', () => {
      const a = s.address()
      c.send('hello', a.port, '127.0.0.1', () => {
        c.send(Buffer.from('XXsliceYY'), 2, 5, a.port, '127.0.0.1')
      })
    })
  })
  console.log(out)
}

async function testDns() {
  const cb4 = await new Promise<string>((resolve, reject) => {
    dns.lookup('127.0.0.1', (err: Error | null, addr: string, fam: number) => {
      if (err) reject(err)
      else resolve(`${addr}:${fam}`)
    })
  })
  const cb6 = await new Promise<string>((resolve, reject) => {
    dns.lookup('::1', (err: Error | null, addr: string, fam: number) => {
      if (err) reject(err)
      else resolve(`${addr}:${fam}`)
    })
  })
  const p4 = await dnsPromises.lookup('127.0.0.1')
  const lh = await dns.promises.lookup('localhost', { family: 4 })
  const all = await dnsPromises.lookup('localhost', { all: true })
  console.log(cb4, cb6, p4.address, p4.family, lh.address, lh.family, Array.isArray(all), all.length >= 1)

  try {
    await dnsPromises.lookup('jex-nonexistent-host-xyz.invalid')
    console.log('missed-dns-err')
  } catch (e: any) {
    console.log(e instanceof Error, e.code)
  }
}

async function run() {
  if (process.argv[2] === 'long') {
    let total = 0
    for (let i = 0; i < 300; i++) {
      const src = Readable.from(['ab', 'cd'], { objectMode: false })
      const tx = new Transform({
        transform: (c: Buffer, _e: string, cb: (err?: Error | null, data?: Buffer) => void) =>
          cb(null, c),
      })
      const sink = new Writable({
        write: (c: Buffer, _e: string, cb: () => void) => {
          total += c.length
          cb()
        },
      })
      await streamPromises.pipeline(src, tx, sink)
    }
    console.log('long', total)
    return
  }
  await testStreams()
  await testNet()
  await testDgram()
  await testDns()
}

run()
