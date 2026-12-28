import crypto from 'node:crypto'
import fs from 'node:fs'
import fsp from 'node:fs/promises'
import http from 'node:http'
import https from 'node:https'
import net from 'node:net'
import os from 'node:os'
import path from 'node:path'
import perf from 'node:perf_hooks'
import util from 'node:util'
import wt from 'node:worker_threads'

async function testFsOps(dir: string) {
  const f = path.join(dir, 'io.txt')
  fs.writeFileSync(f, 'abcd')
  const fd = fs.openSync(f, 'r+')
  fs.fchmodSync(fd, 0o644)
  fs.fdatasyncSync(fd)
  fs.fchownSync(fd, 0, 0)
  const wv = await new Promise<number>((res, rej) =>
    fs.writev(fd, [Buffer.from('XY')], 0, (e: any, n: number) => (e ? rej(e) : res(n))),
  )
  const rb = Buffer.alloc(4)
  const rv = await new Promise<number>((res, rej) =>
    fs.readv(fd, [rb], 0, (e: any, n: number) => (e ? rej(e) : res(n))),
  )
  await new Promise<void>((res, rej) => fs.fdatasync(fd, (e: any) => (e ? rej(e) : res())))
  await new Promise<void>((res, rej) => fs.fchmod(fd, 0o644, (e: any) => (e ? rej(e) : res())))
  await new Promise<void>((res, rej) => fs.fchown(fd, 0, 0, (e: any) => (e ? rej(e) : res())))
  fs.closeSync(fd)
  await new Promise<void>((res, rej) => fs.chown(f, 0, 0, (e: any) => (e ? rej(e) : res())))
  await new Promise<void>((res, rej) => fs.lchown(f, 0, 0, (e: any) => (e ? rej(e) : res())))
  await new Promise<void>((res, rej) =>
    fs.lutimes(f, 1700000000, 1700000000, (e: any) => (e ? rej(e) : res())),
  )
  const fh = await fsp.open(f, 'r+')
  await fh.datasync()
  await fh.chmod(0o644)
  await fh.chown(0, 0)
  await fh.close()
  const gMatches = await new Promise<string[]>((res, rej) =>
    fs.glob('*.txt', { cwd: dir }, (e: any, m: string[]) => (e ? rej(e) : res(m))),
  )
  const ex1 = await new Promise<boolean>((res) => fs.exists(f, res))
  const ex2 = await new Promise<boolean>((res) => fs.exists(path.join(dir, 'nope'), res))
  const isSt = fs.statSync(f) instanceof fs.Stats
  const isDe = fs.readdirSync(dir, { withFileTypes: true })[0] instanceof fs.Dirent
  const d = fs.opendirSync(dir)
  const isD = d instanceof fs.Dir
  d.closeSync()
  const ws = fs.createWriteStream(path.join(dir, 'w.txt'))
  const isWs = ws instanceof fs.WriteStream
  ws.end('ok')
  await new Promise<void>((res) => ws.on('close', res))
  return [wv, rv, rb.toString(), gMatches.length, ex1, ex2, isSt, isDe, isD, isWs].join('|')
}

function testProcOps(dir: string) {
  const envPath = path.join(dir, 'cfg.env')
  fs.writeFileSync(envPath, 'JEX_T39_K1=alpha\nJEX_T39_K2="beta"\n')
  process.env.JEX_T39_K1 = 'keep'
  process.loadEnvFile(envPath)
  const keepVal = process.env.JEX_T39_K1
  const loadVal = process.env.JEX_T39_K2
  delete process.env.JEX_T39_K1
  delete process.env.JEX_T39_K2
  const prevMask = process.umask(0o022)
  process.umask(prevMask)
  const hasFlag = process.allowedNodeEnvironmentFlags.has('--no-warnings')
  const pb: any = process.getBuiltinModule('node:path')
  return [
    keepVal,
    loadVal,
    process.kill(process.pid, 0),
    hasFlag,
    Array.isArray(process.getActiveResourcesInfo()),
    process.hasUncaughtExceptionCaptureCallback(),
    pb.basename('/x/y.ts'),
    process.getBuiltinModule('missing-mod') === undefined,
  ].join('|')
}

async function testUtilOps() {
  let dc = 0
  const deb = util.debounce((n: number) => {
    dc++
    return n * 3
  }, 8)
  const p1 = deb(1)
  const p2 = deb(4)
  const d1 = await p1
  const d2 = await p2
  let tc = 0
  const thr = util.throttle(
    (n: number) => {
      tc++
      return n + 5
    },
    1,
    8,
  )
  const t1 = await thr(1)
  const t2 = await thr(2)
  const rej = Promise.reject(new Error('handled-39'))
  util.markPromiseAsHandled(rej)
  return [
    util.isArray([]),
    util.isArray({}),
    util.convertProcessSignalToExitCode('SIGHUP'),
    util.convertProcessSignalToExitCode('SIGKILL'),
    JSON.stringify(util.diff(['a', 'b'], ['b', 'c'])),
    d1,
    d2,
    dc,
    t1,
    t2,
    tc,
  ].join('|')
}

function testPerfHist() {
  const h = perf.createHistogram()
  h.record(10)
  h.record(20)
  h.record(30)
  const h2 = perf.createHistogram()
  h2.record(40)
  h.add(h2)
  return [h.count, h.min, h.max, h.mean, h.percentile(50)].join('|')
}

function testPerfRest() {
  const eld = perf.monitorEventLoopDelay({ resolution: 10 })
  const e1 = eld.enable()
  const e2 = eld.disable()
  const u1 = perf.eventLoopUtilization()
  const u2 = perf.eventLoopUtilization(u1)
  const fn = perf.timerify((a: number, b: number) => a * b)
  return [e1, e2, typeof u2.utilization, fn(6, 7)].join('|')
}

function testHttpNetWt() {
  const ha = new http.Agent({ keepAlive: true, maxSockets: 12 })
  const hsa = new https.Agent({ maxSockets: 6 })
  const srv = http.createServer((_req: any, res: any) => {
    res.end('ok')
  })
  const pAuto = net.getDefaultAutoSelectFamily()
  const pTmo = net.getDefaultAutoSelectFamilyAttemptTimeout()
  net.setDefaultAutoSelectFamily(!pAuto)
  net.setDefaultAutoSelectFamilyAttemptTimeout(180)
  const cAuto = net.getDefaultAutoSelectFamily()
  const cTmo = net.getDefaultAutoSelectFamilyAttemptTimeout()
  net.setDefaultAutoSelectFamily(pAuto)
  net.setDefaultAutoSelectFamilyAttemptTimeout(pTmo)
  wt.setEnvironmentData('k39', { v: 9 })
  const envGot: any = wt.getEnvironmentData('k39')
  wt.setEnvironmentData('k39', undefined)
  const envDel = wt.getEnvironmentData('k39')
  const { port1, port2 } = new wt.MessageChannel()
  port1.postMessage('hello-port')
  const r1: any = wt.receiveMessageOnPort(port2)
  const r2 = wt.receiveMessageOnPort(port2)
  port1.close()
  port2.close()
  const unclone = { secret: 1 }
  wt.markAsUncloneable(unclone)
  let cloneErr = ''
  try {
    structuredClone(unclone)
  } catch (e: any) {
    cloneErr = e.name
  }
  const untrans = { x: 2 }
  const b1 = wt.isMarkedAsUntransferable(untrans)
  wt.markAsUntransferable(untrans)
  const b2 = wt.isMarkedAsUntransferable(untrans)
  return [
    ha instanceof http.Agent,
    hsa instanceof https.Agent,
    hsa instanceof http.Agent,
    http.globalAgent instanceof http.Agent,
    https.globalAgent instanceof https.Agent,
    ha.getName({ host: 'localhost', port: 80 }),
    srv instanceof http.Server,
    srv instanceof https.Server,
    pAuto,
    pTmo,
    cAuto,
    cTmo,
    envGot.v,
    envDel === undefined,
    r1.message,
    r2 === undefined,
    cloneErr,
    b1,
    b2,
  ].join('|')
}

async function testCryptoMlKem() {
  const u7 = crypto.randomUUIDv7()
  const c1 = crypto.getCipherInfo('aes-256-gcm')
  const c2 = crypto.getCipherInfo(419)
  const c3 = crypto.getCipherInfo('unknown-cipher')
  const kp512 = crypto.generateKeyPairSync('ml-kem-512')
  const e512 = crypto.encapsulate(kp512.publicKey)
  const d512 = crypto.decapsulate(kp512.privateKey, e512.ciphertext)
  const kp1024 = crypto.generateKeyPairSync('ml-kem-1024')
  const e1024 = await new Promise<any>((res, rej) =>
    crypto.encapsulate(kp1024.publicKey, (err: any, r: any) => (err ? rej(err) : res(r))),
  )
  const d1024 = await new Promise<Buffer>((res, rej) =>
    crypto.decapsulate(kp1024.privateKey, e1024.ciphertext, (err: any, r: any) =>
      err ? rej(err) : res(r),
    ),
  )
  return [
    u7.length,
    u7[14],
    c1?.name,
    c1?.nid,
    c2?.name,
    c3 === undefined,
    crypto.getFips(),
    crypto.secureHeapUsed().total,
    kp512.publicKey.asymmetricKeyType,
    e512.ciphertext.length,
    Buffer.compare(e512.sharedKey, d512),
    kp1024.privateKey.asymmetricKeyType,
    e1024.ciphertext.length,
    Buffer.compare(e1024.sharedKey, d1024),
  ].join('|')
}

async function runOnce() {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'jex-t39-'))
  try {
    const s1 = await testFsOps(dir)
    const s2 = testProcOps(dir)
    const s3 = await testUtilOps()
    const s4 = testPerfHist()
    const s5 = testPerfRest()
    const s6 = testHttpNetWt()
    const s7 = await testCryptoMlKem()
    return `${s1}|${s2}\n${s3}|${s4}|${s5}\n${s6}|${s7}`
  } finally {
    fs.rmSync(dir, { recursive: true, force: true })
  }
}

const rounds = process.argv[2] === 'long' ? 4 : 1
let out = ''
for (let i = 0; i < rounds; i++) out = await runOnce()
console.log(out)
