import crypto from 'node:crypto'
import events from 'node:events'
import os from 'node:os'
import path from 'node:path'
import { performance } from 'node:perf_hooks'
import url from 'node:url'
import util from 'node:util'

const label = process.argv[2] ?? 'Jex'
const ui = os.userInfo()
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
  typeof ui.username === 'string',
  typeof ui.homedir === 'string',
)
console.log(
  'path',
  path.win32.toNamespacedPath('C:\\work\\app.ts'),
  path.posix.matchesGlob(`src/${label}/index.ts`, 'src/**/*.ts'),
  path.win32.matchesGlob(`C:\\${label}\\main.js`, `C:/${label}/*.{ts,js}`),
)
console.log(
  'url',
  url.domainToASCII('español.com'),
  url.domainToUnicode('xn--espaol-zwa.com'),
  url.format(new URL(`https://u:p@example.com:8080/${label}?a=1#frag`), {
    auth: false,
    fragment: false,
  }),
)
const sk = crypto.createSecretKey(Buffer.from(`secret-${label}`))
const gk = crypto.generateKeySync('aes', { length: 128 })
const rbuf = Buffer.alloc(6)
const same = crypto.randomFillSync(rbuf, 1, 4) === rbuf
const pair = crypto.generateKeyPairSync('ec', { namedCurve: 'P-256' })
const signer = crypto.createSign('SHA256')
signer.update('msg:').update(label)
const sig = signer.sign(pair.privateKey, 'hex')
const verifier = crypto.createVerify('SHA256')
verifier.update(`msg:${label}`)
console.log(
  'crypto',
  sk.type,
  sk.symmetricKeySize,
  gk.symmetricKeySize,
  same,
  rbuf[0],
  rbuf[5],
  verifier.verify(pair.publicKey, sig, 'hex'),
  crypto.getCurves().includes('prime256v1'),
)
console.log(
  'util',
  JSON.stringify(util.styleText(['bold', 'green'], label, { validateStream: false })),
  util.getSystemErrorName(process.platform === 'win32' ? -4058 : -2),
)
const ee = new events.EventEmitter()
const et = new EventTarget()
const noop = () => {}
ee.on('ping', noop)
et.addEventListener('pong', noop)
events.setMaxListeners(25, ee, et)
const ac = new AbortController()
let aborted = 0
events.addAbortListener(ac.signal, () => {
  aborted++
})
ac.abort('done')
console.log(
  'events',
  events.getEventListeners(ee, 'ping').length,
  events.getEventListeners(et, 'pong').length,
  ee.getMaxListeners(),
  aborted,
)
performance.mark('p-start', { detail: label })
performance.mark('p-end')
const m = performance.measure('p-total', 'p-start', 'p-end')
console.log(
  'perf',
  m.name,
  m.entryType,
  m.duration >= 0,
  performance.getEntriesByName('p-start', 'mark')[0].detail,
  performance.getEntriesByType('measure').length,
)
performance.clearMarks()
performance.clearMeasures()
