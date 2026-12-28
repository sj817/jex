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

async function main() {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'jex-ex39-'))
  try {
    // 1. node:fs extras + instanceof classes
    const file = path.join(dir, 'sample.txt')
    fs.writeFileSync(file, 'hello')
    const fd = fs.openSync(file, 'r+')
    fs.fchmodSync(fd, 0o644)
    fs.fdatasyncSync(fd)
    fs.fchownSync(fd, 0, 0)
    fs.closeSync(fd)
    fs.chownSync(file, 0, 0)
    fs.lchownSync(file, 0, 0)
    fs.lutimesSync(file, 1700000000, 1700000000)
    await fsp.chown(file, 0, 0)
    await fsp.lutimes(file, 1700000000, 1700000000)
    const st = fs.statSync(file)
    const entries = fs.readdirSync(dir, { withFileTypes: true })
    const dirHandle = fs.opendirSync(dir)
    const isDir = dirHandle instanceof fs.Dir
    dirHandle.closeSync()
    const rs = fs.createReadStream(file)
    const isRs = rs instanceof fs.ReadStream
    rs.destroy()
    const exExists = await new Promise<boolean>((resolve) => fs.exists(file, resolve))
    console.log(
      'fs:',
      st instanceof fs.Stats,
      entries[0] instanceof fs.Dirent,
      isDir,
      isRs,
      exExists,
    )

    // 2. process extras + loadEnvFile + getBuiltinModule
    const envFile = path.join(dir, 'test.env')
    fs.writeFileSync(envFile, '# comment\nJEX_STAGE11_VAR=loaded39\n')
    process.loadEnvFile(envFile)
    const dynPath: any = process.getBuiltinModule('node:path')
    console.log(
      'proc:',
      process.env.JEX_STAGE11_VAR,
      process.kill(process.pid, 0),
      typeof process.umask(),
      process.allowedNodeEnvironmentFlags instanceof Set,
      process.allowedNodeEnvironmentFlags.has('--no-warnings'),
      Array.isArray(process.getActiveResourcesInfo()),
      process.hasUncaughtExceptionCaptureCallback(),
      dynPath.join('a', 'b'),
      process.getBuiltinModule('not-a-module') === undefined,
    )

    // 3. node:util extras
    let debCalls = 0
    const deb = util.debounce((x: number) => {
      debCalls++
      return x * 2
    }, 10)
    const dp1 = deb(2)
    const dp2 = deb(5)
    let thrCalls = 0
    const thr = util.throttle(
      (x: number) => {
        thrCalls++
        return x + 10
      },
      1,
      10,
    )
    const rej = Promise.reject(new Error('silenced'))
    util.markPromiseAsHandled(rej)
    console.log(
      'util:',
      util.isArray([1, 2]),
      util.isArray('no'),
      util.convertProcessSignalToExitCode('SIGINT'),
      util.convertProcessSignalToExitCode('SIGTERM'),
      JSON.stringify(util.diff(['a', 'b', 'c'], ['a', 'x', 'c'])),
      await dp1,
      await dp2,
      debCalls,
      await thr(1),
      await thr(2),
      thrCalls,
    )

    // 4. http/https Agent & classes + net + worker_threads
    const ha = new http.Agent({ keepAlive: true, maxSockets: 8 })
    const hsa = new https.Agent({ maxSockets: 4 })
    const ce = new http.CloseEvent('close', { code: 1000 })
    const prevAuto = net.getDefaultAutoSelectFamily()
    const prevTmo = net.getDefaultAutoSelectFamilyAttemptTimeout()
    net.setDefaultAutoSelectFamily(false)
    net.setDefaultAutoSelectFamilyAttemptTimeout(300)
    const nextAuto = net.getDefaultAutoSelectFamily()
    const nextTmo = net.getDefaultAutoSelectFamilyAttemptTimeout()
    net.setDefaultAutoSelectFamily(prevAuto)
    net.setDefaultAutoSelectFamilyAttemptTimeout(prevTmo)
    wt.setEnvironmentData('stage11', 'ready')
    const { port1, port2 } = new wt.MessageChannel()
    port1.postMessage({ ok: 42 })
    const gotMsg: any = wt.receiveMessageOnPort(port2)
    const emptyMsg = wt.receiveMessageOnPort(port2)
    port1.close()
    port2.close()
    const tagObj = { a: 1 }
    wt.markAsUntransferable(tagObj)
    console.log(
      'netWtHttp:',
      http.globalAgent instanceof http.Agent,
      https.globalAgent instanceof https.Agent,
      hsa instanceof http.Agent,
      ha.keepAlive,
      ha.maxSockets,
      ce instanceof http.CloseEvent,
      prevAuto,
      prevTmo,
      nextAuto,
      nextTmo,
      wt.getEnvironmentData('stage11'),
      gotMsg.message.ok,
      emptyMsg === undefined,
      wt.isMarkedAsUntransferable(tagObj),
    )

    // 5. perf_hooks Histogram + ELU + timerify
    const h = perf.createHistogram()
    h.record(10)
    h.record(20)
    h.record(30)
    const eld = perf.monitorEventLoopDelay({ resolution: 10 })
    const en1 = eld.enable()
    const dis1 = eld.disable()
    const elu = perf.eventLoopUtilization()
    const timed = perf.timerify((a: number, b: number) => a + b)
    console.log(
      'perf:',
      h.count,
      h.min,
      h.max,
      h.mean,
      h.percentile(50),
      en1,
      dis1,
      typeof elu.active,
      timed(3, 4),
    )

    // 6. crypto ML-KEM + UUIDv7 + getCipherInfo + FIPS + secureHeap
    const u7 = crypto.randomUUIDv7()
    const ci = crypto.getCipherInfo('aes-256-gcm')
    const dhg = crypto.createDiffieHellmanGroup('modp1')
    const kp = crypto.generateKeyPairSync('ml-kem-768')
    const enc = crypto.encapsulate(kp.publicKey)
    const dec = crypto.decapsulate(kp.privateKey, enc.ciphertext)
    console.log(
      'crypto:',
      u7.length,
      u7[14],
      ci?.name,
      ci?.keyLength,
      dhg.getPrime().length,
      crypto.getFips(),
      crypto.secureHeapUsed().min,
      kp.publicKey.asymmetricKeyType,
      enc.ciphertext.length,
      enc.sharedKey.length,
      Buffer.compare(enc.sharedKey, dec),
    )
  } finally {
    fs.rmSync(dir, { recursive: true, force: true })
  }
}

await main()
