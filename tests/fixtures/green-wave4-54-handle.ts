import { fork } from 'node:child_process'
import net from 'node:net'

if (process.argv[2] === 'child-sock') {
  process.on('message', (msg: any, handle: any) => {
    if (msg === 'socket' && handle) {
      handle.on('data', (chunk: Buffer) => {
        handle.end(`child-echo:${chunk.toString('utf8')}`)
      })
      process.send!('sock-ready')
    }
  })
} else if (process.argv[2] === 'child-srv') {
  let sharedSrv: any = null
  process.on('message', (msg: any, handle: any) => {
    if (msg === 'server' && handle) {
      sharedSrv = handle
      handle.on('connection', (sock: any) => {
        sock.on('data', (chunk: Buffer) => {
          sock.end(`srv-child:${chunk.toString('utf8')}`)
          process.send!('srv-done')
        })
      })
      process.send!('srv-ready')
    } else if (msg === 'close-srv') {
      if (sharedSrv) {
        sharedSrv.close()
        sharedSrv = null
      }
      process.disconnect()
    }
  })
} else if (process.argv[2] === 'dlopen') {
  const addonPath = process.argv[3]
  const mod: any = { exports: {} }
  ;(process as any).dlopen(mod, addonPath)
  const sum = mod.exports.add(20, 22)
  const greeted = mod.exports.greet('Jex')
  const bufSum = mod.exports.sumBuf(Buffer.from([1, 2, 3, 4]))
  let badCode = ''
  try {
    ;(process as any).dlopen({ exports: {} }, `${addonPath}.missing`)
  } catch (e: any) {
    badCode = e.code
  }
  const uv = (process as any).binding('uv')
  const mapped = uv.getErrorMap().get(uv.UV_ENOENT)
  console.log('dlopen:', [sum, greeted, bufSum, badCode, Array.isArray(mapped) && mapped[0]].join('|'))
} else {
  async function testSocketHandlePass(): Promise<string> {
    const child = fork(import.meta.filename, ['child-sock'])
    const srv = net.createServer((sock) => {
      child.send('socket', sock)
    })
    await new Promise<void>((r) => srv.listen(0, '127.0.0.1', r))
    const addr = srv.address() as any
    const reply = await new Promise<string>((resolve, reject) => {
      const cli = net.connect(addr.port, '127.0.0.1')
      let data = ''
      cli.on('data', (c: Buffer) => {
        data += c.toString('utf8')
      })
      cli.on('end', () => resolve(data))
      cli.on('error', reject)
      child.on('message', (m: any) => {
        if (m === 'sock-ready') cli.write('hi-sock')
      })
    })
    child.disconnect()
    await new Promise<void>((r) => srv.close(() => r()))
    await new Promise<void>((r) => child.on('exit', () => r()))
    return reply
  }

  async function testServerHandlePass(): Promise<string> {
    const child = fork(import.meta.filename, ['child-srv'])
    const srv = net.createServer()
    await new Promise<void>((r) => srv.listen(0, '127.0.0.1', r))
    const addr = srv.address() as any
    const ready = new Promise<void>((resolve) => {
      child.on('message', (m: any) => {
        if (m === 'srv-ready') resolve()
        if (m === 'srv-done') child.send('close-srv')
      })
    })
    child.send('server', srv)
    await ready
    srv.close()
    const reply = await new Promise<string>((resolve, reject) => {
      const cli = net.connect(addr.port, '127.0.0.1')
      cli.write('hi-srv')
      let data = ''
      cli.on('data', (c: Buffer) => {
        data += c.toString('utf8')
      })
      cli.on('end', () => resolve(data))
      cli.on('error', reject)
    })
    await new Promise<void>((r) => child.on('exit', () => r()))
    return reply
  }

  const s1 = await testSocketHandlePass()
  const s2 = await testServerHandlePass()
  console.log('handle:', `${s1}|${s2}`)
}
