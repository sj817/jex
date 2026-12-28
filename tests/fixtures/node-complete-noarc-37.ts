import { AssertionError } from 'node:assert'
import { argon2Sync } from 'node:crypto'
import dns from 'node:dns'
import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'
import { isDestroyed, isDisturbed, isErrored, isReadable, isWritable } from 'node:stream'
import { urlToHttpOptions } from 'node:url'
import { debug, debuglog } from 'node:util'

function runOnce() {
  const a2 = argon2Sync('argon2i', {
    message: 'password',
    nonce: 'somesalt12345678',
    parallelism: 1,
    tagLength: 16,
    memory: 64,
    passes: 1,
  })
  const dir = fs.mkdtempDisposableSync(path.join(os.tmpdir(), 'jex-na37-'))
  const file = path.join(dir.path, 'v.bin')
  const fd = fs.openSync(file, 'w')
  const wn = fs.writevSync(fd, [Buffer.from('hi'), Buffer.from('37')])
  fs.closeSync(fd)
  const content = fs.readFileSync(file, 'utf8')
  dir.remove()
  const opts = urlToHttpOptions(new URL('http://example.com:8080/a?b=1'))
  const dl = debuglog('jex_noarc_off')
  const dl2 = debug('jex_noarc_off')
  const ae = new AssertionError({ message: 'm', actual: 1, expected: 2, operator: '===' })
  return [
    a2.toString('hex'),
    wn,
    content,
    fs.existsSync(dir.path),
    `${opts.protocol}:${opts.hostname}:${opts.port}:${opts.path}`,
    `${typeof dl}:${dl.enabled}:${dl2.enabled}`,
    `${dns.getDefaultResultOrder()}:${dns.ADDRCONFIG}:${dns.V4MAPPED}:${dns.ALL}`,
    `${isErrored({})}:${isDestroyed({})}:${isReadable({})}:${isWritable({})}:${isDisturbed({})}`,
    `${ae instanceof AssertionError}:${ae instanceof Error}:${ae.code}:${ae.generatedMessage}`,
    `${typeof process.argv0}:${Array.isArray(process.execArgv)}:${typeof process.ppid === 'number' && process.ppid > 0}:${process.release.name}:${typeof process.availableMemory() === 'number'}:${typeof process.constrainedMemory() === 'number'}:${typeof process.memoryUsage.rss() === 'number'}:${'PATH' in process.env || 'Path' in process.env}`,
  ].join('|')
}

const rounds = process.argv[2] === 'long' ? 3 : 1
let out = ''
for (let i = 0; i < rounds; i++) out = runOnce()
console.log(out)
