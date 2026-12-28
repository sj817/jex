import crypto from 'node:crypto'
import fs from 'node:fs'
import http from 'node:http'
import https from 'node:https'
import net from 'node:net'
import os from 'node:os'
import path from 'node:path'
import perf from 'node:perf_hooks'
import util from 'node:util'
import wt from 'node:worker_threads'

function runOnce() {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'jex-noarc39-'))
  try {
    const file = path.join(dir, 'a.txt')
    fs.writeFileSync(file, 'hi')
    const fd = fs.openSync(file, 'r+')
    fs.fchmodSync(fd, 0o644)
    fs.fdatasyncSync(fd)
    fs.fchownSync(fd, 0, 0)
    fs.closeSync(fd)
    fs.chownSync(file, 0, 0)
    fs.lchownSync(file, 0, 0)
    fs.lutimesSync(file, 1700000000, 1700000000)
    const st = fs.statSync(file)
    const ents = fs.readdirSync(dir, { withFileTypes: true })

    const u7 = crypto.randomUUIDv7()
    const ci = crypto.getCipherInfo('aes-128-cbc')
    const kp = crypto.generateKeyPairSync('ml-kem-768')
    const enc = crypto.encapsulate(kp.publicKey)
    const dec = crypto.decapsulate(kp.privateKey, enc.ciphertext)
    const ha = new http.Agent({ maxSockets: 5 })
    const hsa = new https.Agent()
    const elu = perf.eventLoopUtilization()
    const obj = { k: 1 }
    wt.markAsUntransferable(obj)
    const dynPath: any = process.getBuiltinModule('node:path')
    return [
      st instanceof fs.Stats,
      ents[0] instanceof fs.Dirent,
      process.kill(process.pid, 0),
      typeof process.umask(),
      process.allowedNodeEnvironmentFlags.has('--no-warnings'),
      Array.isArray(process.getActiveResourcesInfo()),
      process.hasUncaughtExceptionCaptureCallback(),
      dynPath.extname('a.ts'),
      util.isArray([1]),
      util.convertProcessSignalToExitCode('SIGTERM'),
      JSON.stringify(util.diff(['x', 'y'], ['x', 'z'])),
      net.getDefaultAutoSelectFamily(),
      net.getDefaultAutoSelectFamilyAttemptTimeout(),
      ha instanceof http.Agent,
      hsa instanceof https.Agent,
      hsa instanceof http.Agent,
      http.globalAgent instanceof http.Agent,
      typeof elu.idle,
      wt.isMarkedAsUntransferable(obj),
      u7.length,
      u7[14],
      ci?.name,
      ci?.ivLength,
      crypto.getFips(),
      crypto.secureHeapUsed().min,
      kp.publicKey.asymmetricKeyType,
      enc.ciphertext.length,
      Buffer.compare(enc.sharedKey, dec),
    ].join('|')
  } finally {
    fs.rmSync(dir, { recursive: true, force: true })
  }
}

const rounds = process.argv[2] === 'long' ? 4 : 1
let out = ''
for (let i = 0; i < rounds; i++) out = runOnce()
console.log(out)
