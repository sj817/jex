import crypto from 'node:crypto'
import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'
import { performance } from 'node:perf_hooks'
import url from 'node:url'
import util from 'node:util'

const isLong = process.argv[2] === 'long'

const ui = os.userInfo()
console.log(
  'os',
  os.machine(),
  os.devNull,
  os.loadavg().join(','),
  os.totalmem() > 0,
  os.uptime() >= 0,
  ui.uid,
)
console.log(
  'path',
  path.win32.toNamespacedPath('C:\\a\\b.ts'),
  path.posix.matchesGlob('a/b/c.ts', 'a/**/*.ts'),
  path.win32.matchesGlob('C:\\A\\b.js', 'C:/A/*.{ts,js}'),
)
console.log(
  'url',
  url.domainToASCII('español.com'),
  url.domainToUnicode('xn--espaol-zwa.com'),
  url.format({ protocol: 'https', hostname: 'jex.dev', pathname: '/docs', query: { v: '1' } }),
)

const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'jex-noarc-'))
try {
  const fp = path.join(dir, 'f.txt')
  fs.writeFileSync(fp, 'abcdef')
  fs.truncateSync(fp, 3)
  fs.chmodSync(fp, 0o666)
  fs.utimesSync(fp, 1705320000, 1705320000)
  const st = fs.lstatSync(fp)
  console.log('fs', fs.readFileSync(fp, 'utf8'), st.isFile(), Math.floor(st.mtimeMs / 1000))
} finally {
  fs.rmSync(dir, { recursive: true, force: true })
}

const sk = crypto.createSecretKey(Buffer.from('0123456789abcdef'))
const gk = crypto.generateKeySync('aes', { length: 128 })
console.log(
  'crypto',
  sk.type,
  sk.symmetricKeySize,
  gk.symmetricKeySize,
  crypto.getCurves().includes('prime256v1'),
)
console.log(
  'util',
  JSON.stringify(util.styleText('green', 'ok', { validateStream: false })),
  util.getSystemErrorName(process.platform === 'win32' ? -4058 : -2),
)

performance.mark('s')
performance.mark('e')
const ms = performance.measure('m', 's', 'e')
console.log('perf', ms.name, ms.duration >= 0, performance.getEntries().length)
performance.clearMarks()
performance.clearMeasures()

const n = isLong ? 200 : 5
let sum = 0
for (let i = 0; i < n; i++) {
  if (path.posix.matchesGlob(`a/${i}.ts`, 'a/*.ts')) sum++
  if (util.styleText('bold', 'x', { validateStream: false }).length > 1) sum++
  if (crypto.generateKeySync('hmac', { length: 128 }).symmetricKeySize === 16) sum++
}
console.log('stress', sum)
