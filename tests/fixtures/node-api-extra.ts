import crypto from 'node:crypto'
import events from 'node:events'
import fs from 'node:fs'
import fsp from 'node:fs/promises'
import os from 'node:os'
import path from 'node:path'
import { performance } from 'node:perf_hooks'
import url from 'node:url'
import util from 'node:util'

const isLong = process.argv[2] === 'long'

function checkOsPathUrl() {
  const ui = os.userInfo()
  const uiBuf = os.userInfo({ encoding: 'buffer' })
  console.log(
    'os',
    os.machine(),
    os.devNull,
    os.loadavg().join(','),
    os.totalmem() > 0,
    os.freemem() > 0 && os.freemem() <= os.totalmem(),
    os.uptime() >= 0,
    os.release().includes('.'),
    os.version().length > 0,
    ui.uid,
    ui.gid,
    ui.shell === null || typeof ui.shell === 'string',
    Buffer.isBuffer(uiBuf.username),
    Buffer.isBuffer(uiBuf.homedir),
  )
  console.log(
    'path',
    path.win32.toNamespacedPath('C:\\a\\b.txt'),
    path.win32.toNamespacedPath('\\\\srv\\share\\f'),
    path.win32.toNamespacedPath('\\\\?\\C:\\raw'),
    path.win32.toNamespacedPath(''),
    path.posix.toNamespacedPath('/a/b'),
    path.posix.matchesGlob('/a/b/c.ts', '/a/**/*.ts'),
    path.posix.matchesGlob('/a/c.ts', '/a/**/*.ts'),
    path.posix.matchesGlob('x1.js', 'x[0-9].{ts,js}'),
    path.posix.matchesGlob('x/y', 'x/*'),
    path.posix.matchesGlob('x/y', 'x/?'),
    path.posix.matchesGlob('foo.txt', 'foo.?xt'),
    path.win32.matchesGlob('C:\\Dir\\Sub\\a.ts', 'C:/Dir/**/*.ts'),
  )
  console.log(
    'url',
    url.domainToASCII('español.com'),
    url.domainToASCII('中文.com'),
    url.domainToASCII('EXAMPLE.COM'),
    url.domainToASCII(''),
    url.domainToUnicode('xn--espaol-zwa.com'),
    url.domainToUnicode('xn--fiq228c.com'),
    url.domainToUnicode(''),
    url.format(new URL('https://u:p@example.com:8080/p?q=1#h'), {
      auth: false,
      fragment: false,
      search: true,
    }),
    url.format({
      protocol: 'https',
      hostname: 'example.com',
      port: '8443',
      pathname: '/a/b',
      query: { x: '1', y: '2' },
      hash: 'top',
    }),
  )
}

async function checkFsExtra() {
  const base = fs.mkdtempSync(path.join(os.tmpdir(), 'jex-fse-'))
  const base2 = await fsp.mkdtemp(path.join(os.tmpdir(), 'jex-fsp-'))
  try {
    const f1 = path.join(base, 'data.txt')
    fs.writeFileSync(f1, '0123456789')
    fs.truncateSync(f1, 4)
    const afterTrunc = fs.readFileSync(f1, 'utf8')
    await fsp.truncate(f1, 2)
    const afterAsyncTrunc = await fsp.readFile(f1, 'utf8')

    fs.chmodSync(f1, 0o444)
    fs.chmodSync(f1, 0o666)
    await fsp.chmod(f1, 0o666)

    const t = new Date('2024-01-15T12:00:00.000Z')
    fs.utimesSync(f1, t, t)
    const st1 = fs.lstatSync(f1)
    await fsp.utimes(f1, 1705320000, 1705320000)
    const st2 = await fsp.lstat(f1)

    const link1 = path.join(base, 'link1.txt')
    fs.symlinkSync(f1, link1, 'file')
    const lst = fs.lstatSync(link1)
    const target1 = fs.readlinkSync(link1)
    const link2 = path.join(base2, 'link2.txt')
    await fsp.symlink(f1, link2, 'file')
    const target2 = await fsp.readlink(link2)
    const lst2 = await fsp.lstat(link2)

    console.log(
      'fs',
      afterTrunc,
      afterAsyncTrunc,
      st1.isFile(),
      st1.isSymbolicLink(),
      Math.floor(st1.mtimeMs / 1000),
      Math.floor(st2.mtimeMs / 1000),
      lst.isSymbolicLink(),
      lst2.isSymbolicLink(),
      target1 === f1,
      target2 === f1,
    )
  } finally {
    fs.rmSync(base, { recursive: true, force: true })
    await fsp.rm(base2, { recursive: true, force: true })
  }
}

function checkCryptoUtilEventsPerf() {
  const sk = crypto.createSecretKey(Buffer.from('0123456789abcdef'))
  const skStr = crypto.createSecretKey('abcd', 'utf8')
  const hmacK = crypto.generateKeySync('hmac', { length: 256 })
  const aesK = crypto.generateKeySync('aes', { length: 256 })
  const buf = Buffer.alloc(10)
  const same = crypto.randomFillSync(buf, 2, 6) === buf
  const pair256 = crypto.generateKeyPairSync('ec', { namedCurve: 'P-256' })
  const pair384 = crypto.generateKeyPairSync('ec', { namedCurve: 'P-384' })
  const s1 = crypto.createSign('SHA256')
  s1.update('hello ').update('jex')
  const sig1 = s1.sign(pair256.privateKey)
  const v1 = crypto.createVerify('SHA256')
  v1.update('hello jex')
  const ok1 = v1.verify(pair256.publicKey, sig1)
  const v1Bad = crypto.createVerify('SHA256')
  v1Bad.update('tampered')
  const bad1 = v1Bad.verify(pair256.publicKey, sig1)
  const s2 = crypto.createSign('SHA384')
  s2.update('p384-data')
  const sig2 = s2.sign(pair384.privateKey, 'base64')
  const v2 = crypto.createVerify('SHA384')
  v2.update('p384-data')
  const ok2 = v2.verify(pair384.publicKey, sig2, 'base64')
  const curves = crypto.getCurves()
  console.log(
    'crypto',
    sk.type,
    sk.symmetricKeySize,
    sk.export().toString('utf8'),
    skStr.symmetricKeySize,
    hmacK.symmetricKeySize,
    aesK.symmetricKeySize,
    same,
    buf[0],
    buf[1],
    buf[8],
    buf[9],
    ok1,
    bad1,
    ok2,
    curves.includes('prime256v1'),
    curves.includes('secp384r1'),
  )

  const styled1 = util.styleText('red', 'hi', { validateStream: false })
  const styled2 = util.styleText(['bold', 'yellow', 'bgBlue'], 'ok', { validateStream: false })
  let badStyle = false
  try {
    util.styleText('not-a-color' as any, 'x', { validateStream: false })
  } catch {
    badStyle = true
  }
  let badErrno = false
  try {
    util.getSystemErrorName(0)
  } catch {
    badErrno = true
  }
  const win = process.platform === 'win32'
  const dep = util.deprecate((a: number, b: number) => a * b, 'use mul2', 'DEP9001')
  console.log(
    'util',
    JSON.stringify(styled1),
    JSON.stringify(styled2),
    badStyle,
    badErrno,
    util.getSystemErrorName(win ? -4058 : -2),
    util.getSystemErrorName(win ? -4092 : -13),
    util.getSystemErrorName(-999999),
    dep(3, 4),
    dep(5, 6),
  )

  const ee = new events.EventEmitter()
  const et = new EventTarget()
  const fn1 = () => {}
  const fn2 = () => {}
  ee.on('ev', fn1)
  ee.on('ev', fn2)
  et.addEventListener('ev', fn1)
  events.setMaxListeners(33, ee, et)
  const ac = new AbortController()
  let hits = 0
  const disp = events.addAbortListener(ac.signal, () => {
    hits++
  })
  const preAborted = AbortSignal.abort('already')
  let preHits = 0
  events.addAbortListener(preAborted, () => {
    preHits++
  })
  ac.abort('go')
  console.log(
    'events',
    events.getEventListeners(ee, 'ev').length,
    events.getEventListeners(et, 'ev').length,
    events.getEventListeners(ac.signal, 'abort').length,
    ee.getMaxListeners(),
    hits,
    typeof disp,
  )

  const m1 = performance.mark('a', { detail: { n: 1 } })
  const m2 = performance.mark('b')
  const ms = performance.measure('span', 'a', 'b')
  const msOpt = performance.measure('custom', { start: 10, duration: 25, detail: 'meta' })
  let badMark = false
  try {
    performance.measure('oops', 'missing-mark')
  } catch {
    badMark = true
  }
  console.log(
    'perf',
    m1.name,
    m1.entryType,
    m1.duration,
    m1.detail.n,
    m2.detail,
    ms.name,
    ms.entryType,
    ms.duration >= 0,
    msOpt.startTime,
    msOpt.duration,
    msOpt.detail,
    performance.getEntries().length,
    performance.getEntriesByName('a', 'mark').length,
    performance.getEntriesByType('measure').length,
    badMark,
  )
  performance.clearMarks('a')
  performance.clearMeasures('custom')
  console.log('perf-after', performance.getEntries().length)
  performance.clearMarks()
  performance.clearMeasures()

  setImmediate(() => {
    console.log('pre-abort', preHits)
  })
}

async function run() {
  checkOsPathUrl()
  await checkFsExtra()
  checkCryptoUtilEventsPerf()

  const n = isLong ? 200 : 5
  let acc = 0
  for (let i = 0; i < n; i++) {
    if (path.posix.matchesGlob(`dir/file${i}.ts`, 'dir/*.{ts,js}')) acc++
    const s = util.styleText(['bold', 'cyan'], `v${i}`, { validateStream: false })
    if (s.length > 0) acc++
    performance.mark('loop-s')
    performance.mark('loop-e')
    const r = performance.measure('loop-m', 'loop-s', 'loop-e')
    if (r.duration >= 0) acc++
    performance.clearMarks()
    performance.clearMeasures()
    const k = crypto.generateKeySync('hmac', { length: 128 })
    if (k.symmetricKeySize === 16) acc++
  }
  console.log('stress', acc)
}

run()
