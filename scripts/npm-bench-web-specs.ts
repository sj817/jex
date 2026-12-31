import { join } from 'node:path'

export type WebAppSpec = {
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

const SHUTDOWN_HEAD = `const serveMode = process.argv[2] === '--serve'
let resolveShutdown: (() => void) | null = null
const shutdownSignal = serveMode ? new Promise<void>((r) => { resolveShutdown = r }) : null
const fireShutdown = () => { if (!resolveShutdown) return; const d = resolveShutdown; resolveShutdown = null; d() }`

const READ_BODY = `const readBody = (req: any) => new Promise<string>((resolve, reject) => {
  const chunks: Buffer[] = []; req.on('data', (c: Buffer) => chunks.push(c))
  req.on('end', () => resolve(Buffer.concat(chunks).toString('utf8'))); req.on('error', reject)
})`

function wrapServeFooter(srvExpr: string, selfTest: string): string {
  return `const addr = ${srvExpr}.address() as { port: number }
try {
  if (serveMode && shutdownSignal) { console.log(\`READY \${addr.port} \${performance.now().toFixed(2)}\`); await shutdownSignal; await new Promise<void>((r) => setTimeout(r, 10)) }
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
${READ_BODY}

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
${READ_BODY}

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
  if (serveMode && shutdownSignal) { console.log(\`READY \${port} \${performance.now().toFixed(2)}\`); await shutdownSignal; await new Promise<void>((r) => setTimeout(r, 10)) }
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

export function buildWebSpecs(rootDir: string): readonly WebAppSpec[] {
  const cache = (name: string) => join(rootDir, '.jex', 'cache', `npm-bench-web-${name}`)
  const mk = (
    id: string,
    label: string,
    mode: string,
    benchPath: string,
    extra: Partial<WebAppSpec> = {},
  ): WebAppSpec => ({ id, label, mode, noBuiltinCompat: false, benchPath, ...extra })
  return [
    mk('hono', 'Hono', 'zero-mod', '/hello/bench?lang=en', {
      noBuiltinCompat: true,
      pkg: 'hono',
      source: HONO_SRC,
    }),
    mk('polka', 'Polka', 'zero-mod', '/users/42?role=admin', {
      noBuiltinCompat: true,
      pkg: 'polka',
      source: POLKA_SRC,
    }),
    mk(
      'express4',
      'Express 4 (4.21.2)',
      'built-in compat (^4.0.0)',
      '/hello/bench?lang=zh&filter[role]=admin',
      {
        pkg: 'express',
        pkgInstallSpec: 'express@4.21.2',
        cacheDir: cache('express4'),
        source: EXPRESS_SRC,
      },
    ),
    mk(
      'express',
      'Express 5 (5.3.0)',
      'built-in compat (^5.0.0)',
      '/hello/bench?lang=zh&filter[role]=admin',
      {
        pkg: 'express',
        pkgInstallSpec: 'express@^5.1.0',
        source: EXPRESS_SRC,
      },
    ),
    mk('koa2', 'Koa 2 (2.16.4)', 'built-in compat (^2.0.0)', '/hello/bench?lang=zh', {
      pkg: 'koa',
      pkgInstallSpec: 'koa@2.16.4',
      cacheDir: cache('koa2'),
      source: KOA_SRC,
    }),
    mk('koa3', 'Koa 3 (3.3.1)', 'built-in compat (^3.0.0)', '/hello/bench?lang=zh', {
      pkg: 'koa',
      pkgInstallSpec: 'koa@3.3.1',
      cacheDir: cache('koa3'),
      source: KOA_SRC,
    }),
    mk('fastify5', 'Fastify 5 (5.12.10)', 'built-in compat (>=4 <6)', '/hello/bench?lang=zh', {
      pkg: 'fastify',
      pkgInstallSpec: 'fastify@5.12.10',
      cacheDir: cache('fastify5'),
      source: FASTIFY_SRC,
    }),
    mk('fullstack', 'Full-Stack Native API', 'zero-dep native', '/items', {
      noBuiltinCompat: true,
      entryPath: join(rootDir, 'examples', 'fullstack-api-50.ts'),
    }),
  ]
}
