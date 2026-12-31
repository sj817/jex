import assert from 'node:assert/strict'
import { existsSync, mkdirSync, mkdtempSync, rmSync, writeFileSync } from 'node:fs'
import { join, resolve } from 'node:path'
import { cli, type RunnerHooks, runOk, spawnAsync, win } from '../runner/runner.ts'

const EXPRESS_PARITY_SRC = `import express from 'express'
const app = express()
app.set('query parser', 'extended')
app.use((req, res, next) => {
  res.setHeader('x-mw-global', '1')
  if (req.url?.startsWith('/boom')) { next(new Error('boom-err')); return }
  next()
})
app.use(express.json())
app.use('/static', (_req, res) => { res.setHeader('content-type', 'text/plain'); res.end('static-hit') })
app.get('/items', (req, res) => {
  const q1 = req.query as Record<string, unknown>
  const q2 = req.query as Record<string, unknown>
  const sameRef = q1 === q2
  const lang = String(q1.lang ?? 'en')
  q1.lang = 'mutated'
  res.json({ ok: true, sameLang: sameRef || q2.lang === lang, lang, body: req.body ?? null })
})
app.get('/users/:id/books/:bookId', (req, res) => {
  res.json({ id: req.params.id, book: req.params.bookId })
})
app.post('/echo', (req, res) => {
  res.status(201).json({ echoed: req.body })
})
const api = express.Router()
api.get('/ping', (_req, res) => { res.json({ pong: true }) })
app.use('/api/v1', api)
app.use((err: Error, _req: express.Request, res: express.Response, _next: express.NextFunction) => {
  res.status(500).json({ err: err.message })
})
let server: ReturnType<typeof app.listen>
await new Promise<void>((r) => { server = app.listen(0, '127.0.0.1', () => r()) })
const port = (server.address() as { port: number }).port
const base = \`http://127.0.0.1:\${port}\`
try {
  const r1 = await fetch(\`\${base}/items?lang=zh\`)
  const r2 = await fetch(\`\${base}/items?lang=zh\`)
  const r3 = await fetch(\`\${base}/users/42/books/%E4%B8%AD%E6%96%87\`)
  const r4 = await fetch(\`\${base}/static/hello.txt\`)
  const r5 = await fetch(\`\${base}/api/v1/ping\`)
  const r6 = await fetch(\`\${base}/echo\`, {
    method: 'POST',
    headers: { 'content-type': 'application/json' },
    body: JSON.stringify({ msg: 'hi', n: 65 }),
  })
  const r7 = await fetch(\`\${base}/missing\`)
  const r8 = await fetch(\`\${base}/boom\`)
  console.log('R1:', r1.status, r1.headers.get('etag'), await r1.text())
  console.log('R2:', r2.status, r2.headers.get('etag'), await r2.text())
  console.log('R3:', r3.status, r3.headers.get('etag'), await r3.text())
  console.log('R4:', r4.status, await r4.text())
  console.log('R5:', r5.status, await r5.text())
  console.log('R6:', r6.status, r6.headers.get('etag'), await r6.text())
  console.log('R7:', r7.status)
  console.log('R8:', r8.status, await r8.text())
} finally {
  await new Promise<void>((r) => server.close(() => r()))
}
`

async function verifyHttp65ZeroLeak(tmp: string, pass: (label: string) => void) {
  const dir = join(tmp, 'nb-http-65-mem')
  mkdirSync(dir, { recursive: true })

  const exe = join(dir, `http-65${win ? '.exe' : ''}`)
  await runOk(process.execPath, [
    cli,
    'build',
    'examples/c-nb-http-express-65.ts',
    '--memory-stats',
    '-o',
    exe,
  ])

  const [expected, actual] = await Promise.all([
    runOk(process.execPath, ['examples/c-nb-http-express-65.ts']),
    spawnAsync(exe, [], { timeout: 60000 }),
  ])
  assert.equal(actual.status, 0, actual.stderr)
  assert.equal(actual.stdout, expected)
  assert.match(actual.stderr, /live_bytes=0 /)

  const col = /JEX_COLLECTIONS created=(\d+) destroyed=(\d+) /.exec(actual.stderr)
  assert.ok(col && col[1] === col[2], actual.stderr)
  pass('examples/c-nb-http-express-65.ts zero-leak memory & collections parity')
}

async function verifySingleExpressVersion(
  label: string,
  cacheDir: string,
  pass: (label: string) => void,
) {
  if (!existsSync(join(cacheDir, 'node_modules', 'express'))) {
    pass(`${label} skipped (cache not installed)`)
    return
  }

  const workDir = mkdtempSync(join(cacheDir, 'tmp-test-65-'))
  try {
    const entry = join(workDir, 'express-parity-65.ts')
    const exe = join(workDir, `express-parity-65${win ? '.exe' : ''}`)
    writeFileSync(entry, EXPRESS_PARITY_SRC, 'utf8')
    const expected = await runOk(process.execPath, [entry], { cwd: workDir })
    await runOk(process.execPath, [cli, 'build', entry, '--memory-stats', '-o', exe])
    const actual = await spawnAsync(exe, [], { cwd: workDir, timeout: 60000 })
    assert.equal(actual.status, 0, actual.stderr)
    assert.equal(actual.stdout, expected)
    assert.match(actual.stderr, /live_bytes=0 /)
    const col = /JEX_COLLECTIONS created=(\d+) destroyed=(\d+) /.exec(actual.stderr)
    assert.ok(col && col[1] === col[2], actual.stderr)
    pass(`${label} fast-paths parity & zero-leak verified`)
  } finally {
    rmSync(workDir, { recursive: true, force: true })
  }
}

export function stage35CNbHttpExpress65Tests({
  tmp,
  add,
  pass,
  compare,
  checkCollections,
}: RunnerHooks) {
  const root = resolve(import.meta.dirname, '../..')
  compare('examples/c-nb-http-express-65.ts', [])

  for (const flags of [[], ['--no-arc']]) {
    checkCollections('tests/fixtures/c-nb-http-65-noarc.ts', flags, [[]])
  }

  add(() => verifyHttp65ZeroLeak(tmp, pass))
  add(() =>
    verifySingleExpressVersion(
      'Express 4',
      join(root, '.jex', 'cache', 'npm-bench-web-express4'),
      pass,
    ),
  )
  add(() => verifySingleExpressVersion('Express 5', join(root, '.jex', 'cache', 'npm-web'), pass))
}
