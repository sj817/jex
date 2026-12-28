import assert, { AssertionError } from 'node:assert'
import { AsyncLocalStorage } from 'node:async_hooks'
import { argon2, argon2Sync } from 'node:crypto'
import dns, { Resolver } from 'node:dns'
import fs from 'node:fs'
import fsp from 'node:fs/promises'
import os from 'node:os'
import path from 'node:path'
import { Duplex, isDestroyed, isDisturbed, isErrored, isReadable, isWritable, PassThrough, Readable } from 'node:stream'
import { text as streamText } from 'node:stream/consumers'
import { pipeline } from 'node:stream/promises'
import { urlToHttpOptions } from 'node:url'
import { debug, debuglog } from 'node:util'
import { createZstdCompress, createZstdDecompress } from 'node:zlib'

async function main() {
  // 1. node:crypto argon2Sync & argon2 callback
  const a2id = argon2Sync('argon2id', {
    message: 'password',
    nonce: Buffer.from('somesalt12345678'),
    parallelism: 1,
    tagLength: 32,
    memory: 64,
    passes: 2,
  })
  const a2cb = await new Promise<string>((resolve, reject) => {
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
  console.log('argon2:', a2id.toString('hex'), a2cb)

  // 2. node:fs mkdtempDisposableSync, fsp.mkdtempDisposable, readvSync/writevSync, openAsBlob, watchFile
  let disposedSyncPath = ''
  {
    using dir = fs.mkdtempDisposableSync(path.join(os.tmpdir(), 'jex-ex37-'))
    disposedSyncPath = dir.path
    const file = path.join(dir.path, 'vec.bin')
    const wfd = fs.openSync(file, 'w')
    const wn = fs.writevSync(wfd, [Buffer.from('hel'), Buffer.from('lo!')])
    fs.closeSync(wfd)
    const rfd = fs.openSync(file, 'r')
    const b1 = Buffer.alloc(3)
    const b2 = Buffer.alloc(3)
    const rn = fs.readvSync(rfd, [b1, b2])
    fs.closeSync(rfd)
    const blob = await fs.openAsBlob(file, { type: 'text/plain' })
    const btxt = await blob.text()
    console.log('fs:', wn, rn, b1.toString() + b2.toString(), blob.size, blob.type, btxt)
  }
  let disposedAsyncPath = ''
  {
    await using adir = await fsp.mkdtempDisposable(path.join(os.tmpdir(), 'jex-ex37a-'))
    disposedAsyncPath = adir.path
  }
  console.log('disposed:', fs.existsSync(disposedSyncPath), fs.existsSync(disposedAsyncPath))

  // 3. node:zlib streaming Zstd
  const zout = new PassThrough()
  await pipeline(Readable.from([Buffer.from('zstd-stream-payload-1234567890')]), createZstdCompress(), createZstdDecompress(), zout)
  console.log('zstd:', await streamText(zout))

  // 4. node:stream predicates & Duplex.from / toWeb / fromWeb
  const r = Readable.from(['hello'])
  const pt = new PassThrough()
  console.log('stream:', isReadable(r), isWritable(r), isWritable(pt), isErrored(r), isDestroyed(r), isDisturbed(r))
  const d1 = Duplex.from('duplex-data')
  const pair = Duplex.toWeb(new PassThrough())
  const d2 = Duplex.fromWeb(pair)
  d2.write('web-duplex')
  d2.end()
  console.log('duplex:', d1 instanceof Duplex, await streamText(d1), await streamText(d2))

  // 5. node:url, node:util, node:dns, node:async_hooks, node:assert, process
  const opts = urlToHttpOptions(new URL('https://u:p@example.com:8443/a?x=1#h'))
  const dl = debuglog('jex_example_off')
  const dl2 = debug('jex_example_off')
  const res = new Resolver()
  res.setServers(['8.8.8.8'])
  const als = new AsyncLocalStorage()
  const snap = als.run(42, () => AsyncLocalStorage.snapshot())
  const bound = als.run(77, () => AsyncLocalStorage.bind((n: number) => `${als.getStore()}:${n}`))
  const ae = new AssertionError({ message: 'bad', actual: 1, expected: 2, operator: '===' })
  let caughtAe = false
  try {
    assert.strictEqual(1, 2)
  } catch (e: any) {
    caughtAe = e instanceof AssertionError && e.code === 'ERR_ASSERTION'
  }
  const warns: string[] = []
  const onWarn = (w: any) => warns.push(`${w.name}:${w.code}:${w.message}`)
  process.on('warning', onWarn)
  process.emitWarning('careful', 'CustomWarning', 'JEX001')
  await new Promise<void>((r) => process.nextTick(r))
  process.off('warning', onWarn)
  process.env.JEX_EX37_TMP = 'ok'
  const hadBefore = 'JEX_EX37_TMP' in process.env
  delete process.env.JEX_EX37_TMP
  const hadAfter = 'JEX_EX37_TMP' in process.env
  console.log(
    'extras:',
    opts.protocol,
    opts.port,
    opts.auth,
    opts.path,
    typeof dl,
    dl.enabled,
    dl2.enabled,
    dns.getDefaultResultOrder(),
    dns.ADDRCONFIG,
    dns.V4MAPPED,
    dns.ALL,
    res instanceof Resolver,
    res.getServers().join(','),
    snap(() => als.getStore()),
    bound(5),
    ae instanceof AssertionError,
    ae.generatedMessage,
    caughtAe,
    warns.join(','),
    hadBefore,
    hadAfter,
    typeof process.argv0,
    Array.isArray(process.execArgv),
    typeof process.ppid === 'number' && process.ppid > 0,
    process.release.name,
    typeof process.availableMemory() === 'number',
    typeof process.constrainedMemory() === 'number',
    typeof process.memoryUsage.rss() === 'number',
  )
}

await main()
