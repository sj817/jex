import assert, { AssertionError } from 'node:assert'
import { AsyncLocalStorage } from 'node:async_hooks'
import { argon2, argon2Sync } from 'node:crypto'
import dns, { Resolver } from 'node:dns'
import { Resolver as PromiseResolver } from 'node:dns/promises'
import fs from 'node:fs'
import fsp from 'node:fs/promises'
import os from 'node:os'
import path from 'node:path'
import {
  Duplex,
  isDestroyed,
  isDisturbed,
  isErrored,
  isReadable,
  isWritable,
  PassThrough,
  Readable,
} from 'node:stream'
import { text as streamText } from 'node:stream/consumers'
import { pipeline } from 'node:stream/promises'
import { urlToHttpOptions } from 'node:url'
import { debug, debuglog } from 'node:util'
import { createZstdCompress, createZstdDecompress } from 'node:zlib'

async function testCryptoZlib() {
  const a2id = argon2Sync('argon2id', {
    message: 'password',
    nonce: Buffer.from('somesalt12345678'),
    parallelism: 1,
    tagLength: 32,
    memory: 64,
    passes: 2,
  })
  const a2i = argon2Sync('argon2i', {
    message: 'password',
    nonce: 'somesalt12345678',
    parallelism: 1,
    tagLength: 16,
    memory: 64,
    passes: 1,
  })
  const a2d = await new Promise<string>((resolve, reject) => {
    argon2(
      'argon2d',
      {
        message: 'password',
        nonce: 'somesalt12345678',
        parallelism: 1,
        tagLength: 16,
        memory: 64,
        passes: 1,
        secret: 'k',
        associatedData: 'ad',
      },
      (err: any, buf: Buffer) => {
        if (err) reject(err)
        else resolve(buf.toString('hex'))
      },
    )
  })
  const zout = new PassThrough()
  await pipeline(
    Readable.from([Buffer.from('zstd-a'), Buffer.from('-zstd-b')]),
    createZstdCompress(),
    createZstdDecompress(),
    zout,
  )
  const ztxt = await streamText(zout)
  return `${a2id.toString('hex')}|${a2i.toString('hex')}|${a2d}|${ztxt}`
}

async function testFs37() {
  let p1 = ''
  let ioRes = ''
  {
    using dir = fs.mkdtempDisposableSync(path.join(os.tmpdir(), 'jex-f37-'))
    p1 = dir.path
    const file = path.join(dir.path, 'vec.txt')
    const wfd = fs.openSync(file, 'w')
    const wn = fs.writevSync(wfd, [Buffer.from('ab'), Buffer.from('cde')])
    fs.closeSync(wfd)
    const rfd = fs.openSync(file, 'r')
    const b1 = Buffer.alloc(2)
    const b2 = Buffer.alloc(3)
    const rn = fs.readvSync(rfd, [b1, b2], 0)
    fs.closeSync(rfd)
    const blob = await fs.openAsBlob(file, { type: 'text/plain' })
    const btxt = await blob.text()
    let watchedSize = -1
    let doneWatch: any = null
    const onWatch = (curr: any) => {
      watchedSize = curr.size
      if (curr.size === 9 && doneWatch) doneWatch()
    }
    fs.watchFile(file, { interval: 25 }, onWatch)
    await new Promise<void>((resolve) => {
      doneWatch = resolve
      setTimeout(() => {
        fs.writeFileSync(file, 'abcdefghi')
      }, 30)
    })
    fs.unwatchFile(file, onWatch)
    ioRes = `${wn}:${rn}:${b1.toString()}${b2.toString()}:${blob.size}:${blob.type}:${btxt}:${watchedSize}`
  }
  let p2 = ''
  {
    await using adir = await fsp.mkdtempDisposable(path.join(os.tmpdir(), 'jex-f37a-'))
    p2 = adir.path
  }
  return `${ioRes}|${fs.existsSync(p1)}:${fs.existsSync(p2)}`
}

async function testStreams37() {
  const r = Readable.from(['x'])
  const pt = new PassThrough()
  const s1 = [
    isReadable(r),
    isWritable(r),
    isWritable(pt),
    isErrored(r),
    isDestroyed(r),
    isDisturbed(r),
  ].join(',')
  const d1 = Duplex.from('hi-dup')
  const t1 = await streamText(d1)
  const pair = Duplex.toWeb(new PassThrough())
  const d2 = Duplex.fromWeb(pair)
  d2.write('from-web')
  d2.end()
  const t2 = await streamText(d2)
  return `${s1}|${d1 instanceof Duplex}:${t1}|${t2}`
}

async function testDnsAlsUtilUrlAssertProcess() {
  const opts = urlToHttpOptions(new URL('https://u:p@example.com:8443/p?q=1#f'))
  const dl = debuglog('jex_silent_sec')
  const dl2 = debug('jex_silent_sec')
  const prevOrder = dns.getDefaultResultOrder()
  dns.setDefaultResultOrder('ipv4first')
  const nextOrder = dns.getDefaultResultOrder()
  dns.setDefaultResultOrder(prevOrder)
  const r1 = new Resolver()
  r1.setServers(['1.1.1.1'])
  const r2 = new PromiseResolver()
  r2.setServers(['8.8.4.4'])
  const als = new AsyncLocalStorage()
  const snap = als.run(11, () => AsyncLocalStorage.snapshot())
  const bound = als.run(22, () => AsyncLocalStorage.bind((x: number) => `${als.getStore()}+${x}`))
  const ae = new AssertionError({ message: 'boom', actual: 1, expected: 2, operator: '===' })
  let caughtAe = ''
  try {
    assert.strictEqual(3, 4)
  } catch (e: any) {
    caughtAe = `${e instanceof AssertionError}:${e.code}:${e.generatedMessage}`
  }
  const warns: string[] = []
  const onWarn = (w: any) => warns.push(`${w.name}:${w.code}:${w.message}`)
  process.on('warning', onWarn)
  process.emitWarning('wmsg', 'MyWarn', 'W01')
  await new Promise<void>((r) => process.nextTick(r))
  process.off('warning', onWarn)
  process.env.JEX_37_ENV = 'val'
  const h1 = 'JEX_37_ENV' in process.env
  delete process.env.JEX_37_ENV
  const h2 = 'JEX_37_ENV' in process.env
  return [
    `${opts.protocol}|${opts.hostname}|${opts.port}|${opts.auth}|${opts.path}`,
    `${typeof dl}:${dl.enabled}:${dl2.enabled}`,
    `${prevOrder}:${nextOrder}:${dns.ADDRCONFIG}:${dns.V4MAPPED}:${dns.ALL}`,
    `${r1 instanceof Resolver}:${r1.getServers().join(',')}:${r2.getServers().join(',')}`,
    `${snap(() => als.getStore())}:${bound(8)}`,
    `${ae instanceof AssertionError}:${ae instanceof Error}:${ae.generatedMessage}:${caughtAe}`,
    `${warns.join(',')}:${h1}:${h2}:${typeof process.argv0}:${Array.isArray(process.execArgv)}:${typeof process.ppid === 'number' && process.ppid > 0}:${process.release.name}:${typeof process.features}:${typeof process.availableMemory() === 'number'}:${typeof process.constrainedMemory() === 'number'}:${typeof process.memoryUsage.rss() === 'number'}`,
  ].join('|')
}

async function runOnce() {
  const s1 = await testCryptoZlib()
  const s2 = await testFs37()
  const s3 = await testStreams37()
  const s4 = await testDnsAlsUtilUrlAssertProcess()
  return `${s1}\n${s2}\n${s3}\n${s4}`
}

const rounds = process.argv[2] === 'long' ? 3 : 1
let last = ''
for (let i = 0; i < rounds; i++) last = await runOnce()
console.log(last)
