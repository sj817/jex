import { type ChildProcess, spawn, spawnSync } from 'node:child_process'
import { existsSync, mkdirSync, statSync, writeFileSync } from 'node:fs'
import { join, relative, resolve } from 'node:path'
import { fileURLToPath } from 'node:url'

type WebAppSpec = {
  readonly id: string
  readonly label: string
  readonly mode: string
  readonly pkg?: string
  readonly pkgInstallSpec?: string
  readonly cacheDir?: string
  readonly noBuiltinCompat: boolean
  readonly benchPath: string
  readonly entryPath?: string
  readonly source?: string
}

type MemoryCheck = { readonly memOk: boolean; readonly colOk: boolean; readonly summary: string }

const ZERO_METRICS = {
  buildMs: 0,
  exeKb: 0,
  nodeColdMs: 0,
  jexColdMs: 0,
  nodeRps: 0,
  jexRps: 0,
  nodeConcRps: 0,
  jexConcRps: 0,
  memory: '-',
}

type WebBenchRow = typeof ZERO_METRICS & {
  readonly label: string
  readonly mode: string
  readonly status: 'PASS' | 'SKIPPED' | 'BUILD_OK_RUNTIME_LIMIT' | 'COMPILE_LIMIT'
  readonly detail: string
}

type BenchCtx = {
  rootDir: string
  cliPath: string
  webDir: string
  fast: boolean
}

const win = process.platform === 'win32'
const [COLD_RUNS, WARMUP_REQS, BENCH_REQS, CONC_WORKERS, CONC_PER_WORKER] = [3, 20, 300, 10, 30]
const CONC_REQS = CONC_WORKERS * CONC_PER_WORKER

const SHUTDOWN_HEAD = `const serveMode = process.argv[2] === '--serve'
let resolveShutdown: (() => void) | null = null
const shutdownSignal = serveMode ? new Promise<void>((r) => { resolveShutdown = r }) : null
const fireShutdown = () => { if (!resolveShutdown) return; const d = resolveShutdown; resolveShutdown = null; d() }`

function wrapServeFooter(srvExpr: string, selfTest: string): string {
  return `const addr = ${srvExpr}.address() as { port: number }
try {
  if (serveMode && shutdownSignal) { console.log(\`READY \${addr.port}\`); await shutdownSignal; await new Promise<void>((r) => setTimeout(r, 10)) }
  else { const base = \`http://127.0.0.1:\${addr.port}\`\n${selfTest} }
} finally { await new Promise<void>((r) => ${srvExpr}.close(() => r())) }\n`
}

const HONO_SRC = `import http from 'node:http'
import { Hono } from 'hono'
${SHUTDOWN_HEAD}
const app = new Hono()
app.use('*', async (c, next) => { await next(); c.header('x-powered-by', 'jex-hono') })
app.get('/hello/:name', (c) => c.json({ ok: true, greeting: \`hello \${c.req.param('name')}\`, lang: c.req.query('lang') ?? 'en' }))
app.post('/echo', async (c) => c.json({ received: await c.req.json(), method: c.req.method }, 201))
const readBody = (req: http.IncomingMessage) => new Promise<string>((resolve, reject) => {
  const chunks: Buffer[] = []; req.on('data', (c: Buffer) => chunks.push(c))
  req.on('end', () => resolve(Buffer.concat(chunks).toString('utf8'))); req.on('error', reject)
})
const server = http.createServer(async (req, res) => {
  const method = req.method ?? 'GET'
  if (serveMode && method === 'POST' && req.url === '/__shutdown') {
    res.writeHead(200, { 'content-type': 'application/json', connection: 'close' }); res.end('{"ok":true}'); fireShutdown(); return
  }
  const url = \`http://127.0.0.1\${req.url ?? '/'}\`
  const hasBody = method !== 'GET' && method !== 'HEAD'
  const ctIn = String(req.headers['content-type'] ?? 'application/json')
  const webRes = await app.fetch(new Request(url, hasBody ? { method, headers: { 'content-type': ctIn }, body: await readBody(req) } : { method }))
  res.statusCode = webRes.status
  for (const h of ['x-powered-by', 'content-type']) { const v = webRes.headers.get(h); if (v) res.setHeader(h, v) }
  if (!serveMode) res.setHeader('connection', 'close')
  res.end(await webRes.text())
})
await new Promise<void>((r) => server.listen(0, '127.0.0.1', () => r()))
${wrapServeFooter(
  'server',
  `    const r1 = await fetch(\`\${base}/hello/jex?lang=zh\`), r3 = await fetch(\`\${base}/missing\`)
    const r2 = await fetch(\`\${base}/echo\`, { method: 'POST', headers: { 'content-type': 'application/json' }, body: JSON.stringify({ msg: 'native' }) })
    console.log('H1:', r1.status, r1.headers.get('x-powered-by'), await r1.text())
    console.log('H2:', r2.status, r2.headers.get('x-powered-by'), await r2.text())
    console.log('H3:', r3.status, await r3.text())`,
)}`

const POLKA_SRC = `import polka from 'polka'
${SHUTDOWN_HEAD}
const app = polka()
app.use((_req: any, res: any, next: any) => { res.setHeader('x-powered-by', 'jex-polka'); if (!serveMode) res.setHeader('connection', 'close'); next() })
app.get('/users/:id', (req: any, res: any) => {
  res.setHeader('content-type', 'application/json')
  res.end(JSON.stringify({ ok: true, id: req.params.id, role: req.query.role ?? 'guest' }))
})
if (serveMode) app.post('/__shutdown', (_req: any, res: any) => {
  res.writeHead(200, { 'content-type': 'application/json', connection: 'close' }); res.end('{"ok":true}'); fireShutdown()
})
await new Promise<void>((r) => app.listen(0, '127.0.0.1', () => r()))
const srv = (app as any).server
${wrapServeFooter(
  'srv',
  `    const r1 = await fetch(\`\${base}/users/42?role=admin\`), r2 = await fetch(\`\${base}/missing\`)
    console.log('P1:', r1.status, r1.headers.get('x-powered-by'), await r1.text())
    console.log('P2:', r2.status, await r2.text())`,
)}`

const EXPRESS_SRC = `import path from 'node:path'
import express from 'express'
${SHUTDOWN_HEAD}
const app = express()
app.set('query parser', 'extended')
app.use((_req: any, res: any, next: any) => { res.setHeader('x-powered-by', 'jex-express'); if (!serveMode) res.setHeader('connection', 'close'); next() })
app.use(express.json())
app.use('/static', express.static(path.join(import.meta.dirname, 'public')))
app.get('/hello/:name', (req: any, res: any) => {
  const filter = req.query.filter as { role?: string } | undefined
  res.json({ ok: true, greeting: \`hello \${req.params.name}\`, lang: req.query.lang ?? 'en', role: filter?.role ?? 'none' })
})
app.post('/echo', (req: any, res: any) => { res.status(201).json({ echoed: req.body }) })
const api = express.Router()
api.get('/items', (_req: any, res: any) => { res.json({ items: ['alpha', 'beta'] }) })
app.use('/api/v1', api)
if (serveMode) app.post('/__shutdown', (_req: any, res: any) => {
  res.setHeader('connection', 'close'); res.status(200).json({ ok: true }); fireShutdown()
})
let server: any; await new Promise<void>((r) => { server = app.listen(0, '127.0.0.1', () => r()) })
${wrapServeFooter(
  'server',
  `    const r1 = await fetch(\`\${base}/hello/jex?lang=zh&filter[role]=admin\`)
    const r2 = await fetch(\`\${base}/echo\`, { method: 'POST', headers: { 'content-type': 'application/json' }, body: JSON.stringify({ msg: 'native', n: 50 }) })
    const r3 = await fetch(\`\${base}/static/hello.txt\`), r4 = await fetch(\`\${base}/api/v1/items\`), r5 = await fetch(\`\${base}/missing\`)
    console.log('E1:', r1.status, r1.headers.get('x-powered-by'), await r1.text())
    console.log('E2:', r2.status, r2.headers.get('x-powered-by'), await r2.text())
    console.log('E3:', r3.status, (await r3.text()).trim()); console.log('E4:', r4.status, await r4.text()); console.log('E5:', r5.status)`,
)}`

const KOA_SRC = `import Koa from 'koa'
${SHUTDOWN_HEAD}
const readBody = (req: any) => new Promise<string>((resolve, reject) => {
  const chunks: Buffer[] = []; req.on('data', (c: Buffer) => chunks.push(c))
  req.on('end', () => resolve(Buffer.concat(chunks).toString('utf8'))); req.on('error', reject)
})
const app = new Koa()
app.use(async (ctx: any, next: () => Promise<void>) => {
  ctx.set('x-powered-by', 'jex-koa')
  if (!serveMode) ctx.set('connection', 'close')
  await next()
})
app.use(async (ctx: any) => {
  if (serveMode && ctx.method === 'POST' && ctx.path === '/__shutdown') {
    ctx.set('connection', 'close')
    ctx.body = { ok: true }
    fireShutdown()
    return
  }
  if (ctx.method === 'GET' && ctx.path.startsWith('/hello/')) {
    const name = ctx.path.slice('/hello/'.length)
    ctx.body = { ok: true, greeting: \`hello \${name}\`, lang: ctx.query.lang ?? 'en' }
    return
  }
  if (ctx.method === 'POST' && ctx.path === '/echo') {
    ctx.status = 201
    ctx.body = { echoed: JSON.parse(await readBody(ctx.req)) }
    return
  }
})
let server: any; await new Promise<void>((r) => { server = app.listen(0, '127.0.0.1', () => r()) })
${wrapServeFooter(
  'server',
  `    const r1 = await fetch(\`\${base}/hello/jex?lang=zh\`), r3 = await fetch(\`\${base}/missing\`)
    const r2 = await fetch(\`\${base}/echo\`, { method: 'POST', headers: { 'content-type': 'application/json' }, body: JSON.stringify({ msg: 'native', n: 58 }) })
    console.log('K1:', r1.status, r1.headers.get('x-powered-by'), await r1.text())
    console.log('K2:', r2.status, r2.headers.get('x-powered-by'), await r2.text())
    console.log('K3:', r3.status, await r3.text())`,
)}`

const FASTIFY_SRC = `import Fastify from 'fastify'
${SHUTDOWN_HEAD}
const app = Fastify()
app.addHook('onSend', async (_req: any, reply: any, payload: any) => {
  reply.header('x-powered-by', 'jex-fastify')
  if (!serveMode) reply.header('connection', 'close')
  return payload
})
app.get('/hello/:name', async (req: any) => ({
  ok: true,
  greeting: \`hello \${req.params.name}\`,
  lang: req.query.lang ?? 'en',
}))
app.post('/echo', {
  schema: { body: { type: 'object', required: ['msg'], properties: { msg: { type: 'string' }, n: { type: 'number' } } } },
}, async (req: any, reply: any) => {
  reply.code(201)
  return { echoed: req.body }
})
app.register(async (api: any) => {
  api.get('/items', async () => ({ items: ['alpha', 'beta'] }))
}, { prefix: '/api/v1' })
if (serveMode) app.post('/__shutdown', async (_req: any, reply: any) => {
  reply.header('connection', 'close')
  fireShutdown()
  return { ok: true }
})
const addrStr = await app.listen({ port: 0, host: '127.0.0.1' })
const port = Number(addrStr.split(':').pop())
try {
  if (serveMode && shutdownSignal) { console.log(\`READY \${port}\`); await shutdownSignal; await new Promise<void>((r) => setTimeout(r, 10)) }
  else {
    const base = \`http://127.0.0.1:\${port}\`
    const r1 = await fetch(\`\${base}/hello/jex?lang=zh\`), r3 = await fetch(\`\${base}/api/v1/items\`), r4 = await fetch(\`\${base}/missing\`)
    const r2 = await fetch(\`\${base}/echo\`, { method: 'POST', headers: { 'content-type': 'application/json' }, body: JSON.stringify({ msg: 'native', n: 59 }) })
    console.log('F1:', r1.status, r1.headers.get('x-powered-by'), await r1.text())
    console.log('F2:', r2.status, r2.headers.get('x-powered-by'), await r2.text())
    console.log('F3:', r3.status, await r3.text())
    console.log('F4:', r4.status)
  }
} finally { await app.close() }
`

function buildWebSpecs(rootDir: string): readonly WebAppSpec[] {
  const express4Cache = join(rootDir, '.jex', 'cache', 'npm-bench-web-express4')
  const koa2Cache = join(rootDir, '.jex', 'cache', 'npm-bench-web-koa2')
  const koa3Cache = join(rootDir, '.jex', 'cache', 'npm-bench-web-koa3')
  const fastify5Cache = join(rootDir, '.jex', 'cache', 'npm-bench-web-fastify5')
  return [
    {
      id: 'hono',
      label: 'Hono',
      mode: 'zero-mod',
      noBuiltinCompat: true,
      benchPath: '/hello/bench?lang=en',
      pkg: 'hono',
      source: HONO_SRC,
    },
    {
      id: 'polka',
      label: 'Polka',
      mode: 'zero-mod',
      noBuiltinCompat: true,
      benchPath: '/users/42?role=admin',
      pkg: 'polka',
      source: POLKA_SRC,
    },
    {
      id: 'express4',
      label: 'Express 4 (4.21.2)',
      mode: 'built-in compat (^4.0.0)',
      noBuiltinCompat: false,
      benchPath: '/hello/bench?lang=zh&filter[role]=admin',
      pkg: 'express',
      pkgInstallSpec: 'express@4.21.2',
      cacheDir: express4Cache,
      source: EXPRESS_SRC,
    },
    {
      id: 'express',
      label: 'Express 5 (5.3.0)',
      mode: 'built-in compat (^5.0.0)',
      noBuiltinCompat: false,
      benchPath: '/hello/bench?lang=zh&filter[role]=admin',
      pkg: 'express',
      pkgInstallSpec: 'express@^5.1.0',
      source: EXPRESS_SRC,
    },
    {
      id: 'koa2',
      label: 'Koa 2 (2.16.4)',
      mode: 'built-in compat (^2.0.0)',
      noBuiltinCompat: false,
      benchPath: '/hello/bench?lang=zh',
      pkg: 'koa',
      pkgInstallSpec: 'koa@2.16.4',
      cacheDir: koa2Cache,
      source: KOA_SRC,
    },
    {
      id: 'koa3',
      label: 'Koa 3 (3.3.1)',
      mode: 'built-in compat (^3.0.0)',
      noBuiltinCompat: false,
      benchPath: '/hello/bench?lang=zh',
      pkg: 'koa',
      pkgInstallSpec: 'koa@3.3.1',
      cacheDir: koa3Cache,
      source: KOA_SRC,
    },
    {
      id: 'fastify5',
      label: 'Fastify 5 (5.12.10)',
      mode: 'built-in compat (>=4 <6)',
      noBuiltinCompat: false,
      benchPath: '/hello/bench?lang=zh',
      pkg: 'fastify',
      pkgInstallSpec: 'fastify@5.12.10',
      cacheDir: fastify5Cache,
      source: FASTIFY_SRC,
    },
    {
      id: 'fullstack',
      label: 'Full-Stack Native API',
      mode: 'zero-dep native',
      noBuiltinCompat: true,
      benchPath: '/items',
      entryPath: join(rootDir, 'examples', 'fullstack-api-50.ts'),
    },
  ]
}

function makeRow(
  spec: WebAppSpec,
  status: WebBenchRow['status'],
  detail: string,
  extra: Partial<WebBenchRow> = {},
): WebBenchRow {
  return { label: spec.label, mode: spec.mode, status, ...ZERO_METRICS, detail, ...extra }
}

function median(nums: readonly number[]): number {
  const s = [...nums].sort((a, b) => a - b)
  const m = Math.floor(s.length / 2)
  return s.length % 2 === 1 ? s[m] : (s[m - 1] + s[m]) / 2
}

function summarizeErr(raw: string): string {
  const line = raw
    .split(/\r?\n/)
    .map((l) => l.trim())
    .find((l) => l.length > 0)
  return line ? line.slice(0, 120) : 'unknown error'
}

function runTimed(cmd: string, args: readonly string[], cwd: string, timeout = 360000) {
  const t0 = performance.now()
  const r = spawnSync(cmd, [...args], { cwd, encoding: 'utf8', timeout })
  return {
    status: r.status ?? -1,
    stdout: r.stdout ?? '',
    stderr: r.stderr ?? '',
    ms: performance.now() - t0,
  }
}

function parseMem(stderr: string): MemoryCheck {
  const memOk = stderr.includes('live_bytes=0 ')
  const col = /JEX_COLLECTIONS created=(\d+) destroyed=(\d+) peak_live=(\d+)/.exec(stderr)
  const colOk = !col || col[1] === col[2]
  const summary = col ? `${memOk ? '0B' : 'LEAK'} (${col[1]}/${col[2]})` : memOk ? '0B' : 'LEAK'
  return { memOk, colOk, summary }
}

function measureCold(
  cmd: string,
  args: readonly string[],
  cwd: string,
  expectedStdout: string | null,
  checkMem: boolean,
) {
  const times: number[] = []
  let stdout = ''
  let mem: MemoryCheck = { memOk: true, colOk: true, summary: '-' }
  for (let i = 0; i < COLD_RUNS; i++) {
    const r = runTimed(cmd, args, cwd, 60000)
    if (r.status !== 0)
      return { ok: false, medianMs: 0, stdout: '', mem, error: summarizeErr(r.stderr || r.stdout) }
    if (expectedStdout !== null && r.stdout !== expectedStdout)
      return { ok: false, medianMs: 0, stdout: r.stdout, mem, error: 'stdout mismatch vs Node 24' }
    if (i === 0) stdout = r.stdout
    if (checkMem) {
      mem = parseMem(r.stderr)
      if (!mem.memOk || !mem.colOk)
        return { ok: false, medianMs: 0, stdout, mem, error: `memory leak (${mem.summary})` }
    }
    times.push(r.ms)
  }
  return { ok: true, medianMs: median(times), stdout, mem, error: '' }
}

function waitReady(child: ChildProcess, getErr: () => string): Promise<number | string> {
  return new Promise<number>((resolvePort, reject) => {
    let outBuf = ''
    const timer = setTimeout(() => reject(new Error('server start timeout')), 15000)
    child.stdout?.setEncoding('utf8')
    child.stdout?.on('data', (chunk: string) => {
      outBuf += chunk
      const m = /READY (\d+)/.exec(outBuf)
      if (m) {
        clearTimeout(timer)
        resolvePort(Number(m[1]))
      }
    })
    child.once('exit', (code) => {
      clearTimeout(timer)
      reject(new Error(`server exited early (${code}): ${summarizeErr(getErr())}`))
    })
  }).catch((err: unknown) => {
    child.kill()
    return err instanceof Error ? err.message : String(err)
  })
}

function waitChildExit(child: ChildProcess): Promise<void> {
  return new Promise<void>((done) => {
    const timer = setTimeout(() => {
      child.kill()
      done()
    }, 3000)
    child.once('exit', () => {
      clearTimeout(timer)
      done()
    })
  })
}

async function measureThroughput(
  cmd: string,
  args: readonly string[],
  cwd: string,
  benchPath: string,
) {
  const child = spawn(cmd, [...args, '--serve'], { cwd, stdio: ['ignore', 'pipe', 'pipe'] })
  let errBuf = ''
  child.stderr.setEncoding('utf8')
  child.stderr.on('data', (chunk: string) => {
    errBuf += chunk
  })
  const port = await waitReady(child, () => errBuf)
  if (typeof port === 'string') return { ok: false, rps: 0, concRps: 0, error: port }

  const base = `http://127.0.0.1:${port}`
  const hit = async (n: number, label: string) => {
    for (let i = 0; i < n; i++) {
      const r = await fetch(`${base}${benchPath}`)
      await r.text()
      if (r.status !== 200) throw new Error(`${label} status ${r.status}`)
    }
  }
  try {
    await hit(WARMUP_REQS, 'warmup')
    const t0 = performance.now()
    await hit(BENCH_REQS, 'bench')
    const rps = BENCH_REQS / ((performance.now() - t0) / 1000)
    const t1 = performance.now()
    await Promise.all(
      Array.from({ length: CONC_WORKERS }, () => hit(CONC_PER_WORKER, 'bench-conc')),
    )
    const concRps = CONC_REQS / ((performance.now() - t1) / 1000)
    return { ok: true, rps, concRps, error: '' }
  } catch (err: unknown) {
    return {
      ok: false,
      rps: 0,
      concRps: 0,
      error: err instanceof Error ? err.message : String(err),
    }
  } finally {
    await fetch(`${base}/__shutdown`, { method: 'POST', headers: { connection: 'close' } }).catch(
      () => {},
    )
    await waitChildExit(child)
  }
}

async function runWebApp(spec: WebAppSpec, ctx: BenchCtx): Promise<WebBenchRow> {
  const appCacheDir = spec.cacheDir ?? ctx.webDir
  const relCache = relative(ctx.rootDir, appCacheDir).replaceAll('\\', '/')
  if (spec.pkg && !existsSync(join(appCacheDir, 'node_modules', spec.pkg)))
    return makeRow(spec, 'SKIPPED', `missing ${spec.pkg} in ${relCache}/`)

  const workDir = join(appCacheDir, 'bench')
  mkdirSync(join(workDir, 'public'), { recursive: true })
  writeFileSync(join(workDir, 'public', 'hello.txt'), 'hello-from-express-static\n')

  const entry = spec.entryPath ?? join(workDir, `${spec.id}-bench.ts`)
  if (spec.source) writeFileSync(entry, spec.source)
  const runCwd = spec.entryPath ? ctx.rootDir : workDir

  const nodeCold = measureCold(process.execPath, [entry], runCwd, null, false)
  if (!nodeCold.ok) return makeRow(spec, 'COMPILE_LIMIT', `Node baseline failed: ${nodeCold.error}`)

  const exe = join(workDir, `${spec.id}-bench${ctx.fast ? '-fast' : ''}${win ? '.exe' : ''}`)
  const buildArgs = [ctx.cliPath, 'build', entry, '--memory-stats', '-o', exe]
  if (spec.noBuiltinCompat) buildArgs.splice(3, 0, '--no-builtin-compat')
  if (ctx.fast) buildArgs.splice(3, 0, '--fast')
  const buildRes = runTimed(process.execPath, buildArgs, ctx.rootDir)
  if (buildRes.status !== 0)
    return makeRow(spec, 'COMPILE_LIMIT', summarizeErr(buildRes.stderr || buildRes.stdout), {
      buildMs: buildRes.ms,
      nodeColdMs: nodeCold.medianMs,
    })

  const exeKb = Math.round(statSync(exe).size / 1024)
  const jexCold = measureCold(exe, [], runCwd, nodeCold.stdout, true)
  if (!jexCold.ok)
    return makeRow(spec, 'BUILD_OK_RUNTIME_LIMIT', jexCold.error, {
      buildMs: buildRes.ms,
      exeKb,
      nodeColdMs: nodeCold.medianMs,
      memory: jexCold.mem.summary,
    })

  const nodeTp = await measureThroughput(process.execPath, [entry], runCwd, spec.benchPath)
  const jexTp = await measureThroughput(exe, [], runCwd, spec.benchPath)
  const tpOk = nodeTp.ok && jexTp.ok
  return makeRow(
    spec,
    tpOk ? 'PASS' : 'BUILD_OK_RUNTIME_LIMIT',
    tpOk ? '100% Node 24 parity, 0 leaks' : `throughput failed: ${jexTp.error || nodeTp.error}`,
    {
      buildMs: buildRes.ms,
      exeKb,
      nodeColdMs: nodeCold.medianMs,
      jexColdMs: jexCold.medianMs,
      nodeRps: nodeTp.rps,
      jexRps: jexTp.rps,
      nodeConcRps: nodeTp.concRps,
      jexConcRps: jexTp.concRps,
      memory: jexCold.mem.summary,
    },
  )
}

function printWebMarkdown(rows: readonly WebBenchRow[], fast: boolean) {
  const hdr =
    '| App | Mode | Status | Build (ms) | Binary (KB) | Node Cold (ms) | Jex Cold (ms) | Seq req/s (Node/Jex) | Conc req/s (Node/Jex) | Memory | Notes |'
  console.log(`\n${hdr}`)
  console.log('| --- | --- | --- | ---: | ---: | ---: | ---: | ---: | ---: | --- | --- |')
  const fmt = (n: number, d = 1) => (n > 0 ? n.toFixed(d) : '-')
  for (const r of rows) {
    const size = r.exeKb > 0 ? String(r.exeKb) : '-'
    const seq = `${fmt(r.nodeRps, 0)} / ${fmt(r.jexRps, 0)}`
    const conc = `${fmt(r.nodeConcRps, 0)} / ${fmt(r.jexConcRps, 0)}`
    console.log(
      `| ${r.label} | ${r.mode} | **${r.status}** | ${fmt(r.buildMs, 0)} | ${size} | ${fmt(r.nodeColdMs)} | ${fmt(r.jexColdMs)} | ${seq} | ${conc} | ${r.memory} | ${r.detail} |`,
    )
  }
  const pass = rows.filter((r) => r.status === 'PASS').length
  const profile = fast ? 'ReleaseFast (--fast)' : 'ReleaseSmall'
  console.log(
    `\nWeb summary (${profile}): ${pass}/${rows.length} HTTP apps passed Node 24 parity, 0-leak ARC, cold start (median of ${COLD_RUNS}), ${BENCH_REQS}-req seq & ${CONC_WORKERS}x${CONC_PER_WORKER} conc throughput.`,
  )
}

export async function runWebBench(rootDir: string, cliPath: string, args: readonly string[]) {
  const webDir = join(rootDir, '.jex', 'cache', 'npm-web')
  const fast = args.includes('--fast')
  const filter = args.filter((a) => !a.startsWith('--'))
  const specs = buildWebSpecs(rootDir)
  const selected = filter.length ? specs.filter((s) => filter.includes(s.id)) : specs

  for (const spec of selected) {
    if (!spec.pkg) continue
    const cacheDir = spec.cacheDir ?? webDir
    if (!existsSync(join(cacheDir, 'node_modules', spec.pkg))) {
      const rel = relative(rootDir, cacheDir).replaceAll('\\', '/')
      const pkgArg = spec.pkgInstallSpec ?? spec.pkg
      console.log(`Missing ${spec.pkg} in ${rel}/ — install into isolated cache:`)
      console.log(`  npm --prefix ${rel} install --no-audit --no-fund ${pkgArg}`)
    }
  }

  const ctx: BenchCtx = { rootDir, cliPath, webDir, fast }
  const rows: WebBenchRow[] = []
  for (const spec of selected) rows.push(await runWebApp(spec, ctx))
  printWebMarkdown(rows, fast)
}

if (process.argv[1] && resolve(process.argv[1]) === resolve(fileURLToPath(import.meta.url))) {
  const root = resolve(import.meta.dirname, '..')
  await runWebBench(root, join(root, 'jex.ts'), process.argv.slice(2))
}
