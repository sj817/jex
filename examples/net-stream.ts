import dgram from 'node:dgram'
import { lookup } from 'node:dns/promises'
import net from 'node:net'
import { PassThrough, Readable, Transform, Writable } from 'node:stream'
import { pipeline } from 'node:stream/promises'

async function main() {
  const label = process.argv[2] ?? 'Jex'

  const chunks: string[] = []
  const src = Readable.from(['hello:', label], { objectMode: false })
  const upper = new Transform({
    transform: (chunk: Buffer, _enc: string, cb: (err?: Error | null, data?: string) => void) => {
      cb(null, chunk.toString('utf8').toUpperCase())
    },
  })
  const pass = new PassThrough()
  const sink = new Writable({
    write: (chunk: Buffer, _enc: string, cb: () => void) => {
      chunks.push(chunk.toString('utf8'))
      cb()
    },
  })
  await pipeline(src, upper, pass, sink)

  const tcpReply = await new Promise<string>((resolve, reject) => {
    const srv = net.createServer((sock) => {
      let data = ''
      sock.setEncoding('utf8')
      sock.on('data', (d: string) => {
        data += d
      })
      sock.on('end', () => {
        sock.end(`echo:${data}`)
      })
    })
    srv.on('error', reject)
    srv.listen(0, '127.0.0.1', () => {
      const addr = srv.address() as { port: number }
      const client = net.connect(addr.port, '127.0.0.1')
      let out = ''
      client.setEncoding('utf8')
      client.on('data', (d: string) => {
        out += d
      })
      client.on('end', () => {
        srv.close(() => resolve(out))
      })
      client.on('error', reject)
      client.end(`tcp-${label}`)
    })
  })

  const udpReply = await new Promise<string>((resolve, reject) => {
    const server = dgram.createSocket('udp4')
    const client = dgram.createSocket('udp4')
    server.on('error', reject)
    client.on('error', reject)
    server.on('message', (msg: Buffer, rinfo: { port: number; address: string }) => {
      server.send(`pong:${msg.toString('utf8')}`, rinfo.port, rinfo.address)
    })
    client.on('message', (msg: Buffer) => {
      const text = msg.toString('utf8')
      client.close(() => server.close(() => resolve(text)))
    })
    server.bind(0, '127.0.0.1', () => {
      const addr = server.address()
      client.send(`udp-${label}`, addr.port, '127.0.0.1')
    })
  })

  const resolved = await lookup('127.0.0.1')
  console.log(
    chunks.join(''),
    tcpReply,
    udpReply,
    net.isIP('127.0.0.1'),
    net.isIP('::1'),
    resolved.address,
    resolved.family,
  )
}

main()
