import assert from 'node:assert/strict'
import { mkdirSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { lower } from '../../src/compiler/frontend/frontend.ts'
import { cli, type RunnerHooks, runOk, win } from '../runner/runner.ts'

async function verifyFastifyMultiVersion(tmp: string, pass: (name: string) => void) {
  const base = join(tmp, 'fastify-multi-59')

  for (const [sub, ver] of [
    ['v4', '4.29.0'],
    ['v5', '5.12.10'],
  ] as const) {
    const dir = join(base, sub)
    const pkg = join(dir, 'node_modules', 'fastify')
    mkdirSync(pkg, { recursive: true })
    writeFileSync(
      join(pkg, 'package.json'),
      JSON.stringify({ name: 'fastify', version: ver, main: 'index.js' }),
    )
    writeFileSync(join(pkg, 'index.js'), 'module.exports = eval("bad")\n')
    const appFile = join(dir, 'app.ts')
    writeFileSync(
      appFile,
      `import Fastify from 'fastify'
const app = Fastify()
app.decorate('tag', 'f${sub}')
app.addHook('onSend', async (_req: any, reply: any, payload: any) => {
  reply.header('x-fw', 'fastify-${sub}')
  reply.header('connection', 'close')
  return payload
})
app.get('/hello/:name', async (req: any) => ({ ok: true, name: req.params.name, lang: req.query.lang ?? 'en', tag: app.tag }))
app.post('/echo', {
  schema: { body: { type: 'object', required: ['msg'], properties: { msg: { type: 'string' } } } },
}, async (req: any, reply: any) => {
  reply.code(201)
  return { echoed: req.body.msg }
})
app.register(async (api: any) => {
  api.get('/ping', async () => ({ pong: true }))
}, { prefix: '/api' })
const inj = await app.inject({ method: 'GET', url: '/api/ping' })
const bad = await app.inject({ method: 'POST', url: '/echo', payload: { wrong: 1 } })
const addr = await app.listen({ port: 0, host: '127.0.0.1' })
try {
  const r1 = await fetch(\`\${addr}/hello/jex?lang=zh\`)
  const r2 = await fetch(\`\${addr}/echo\`, { method: 'POST', headers: { 'content-type': 'application/json' }, body: JSON.stringify({ msg: 'hi' }) })
  console.log(inj.statusCode, inj.body, bad.statusCode, r1.status, r1.headers.get('x-fw'), await r1.text(), r2.status, await r2.text())
} finally {
  await app.close()
}
`,
    )
    const exe = join(dir, `fastify-${sub}${win ? '.exe' : ''}`)
    await runOk(process.execPath, [cli, 'build', appFile, '--memory-stats', '-o', exe])
    const out = await runOk(exe, [])
    assert.equal(
      out,
      `200 {"pong":true} 400 200 fastify-${sub} {"ok":true,"name":"jex","lang":"zh","tag":"f${sub}"} 201 {"echoed":"hi"}\n`,
    )
    pass(`built-in Fastify ${sub} (${ver}) multi-version HTTP & inject compat`)
  }
}

async function verifyDayjsAndMarked(tmp: string, pass: (name: string) => void) {
  const base = join(tmp, 'dayjs-marked-59')

  const dPkg = join(base, 'node_modules', 'dayjs')

  const mPkg = join(base, 'node_modules', 'marked')
  mkdirSync(dPkg, { recursive: true })
  mkdirSync(mPkg, { recursive: true })
  writeFileSync(
    join(dPkg, 'package.json'),
    JSON.stringify({ name: 'dayjs', version: '1.11.23', main: 'index.js' }),
  )
  writeFileSync(join(dPkg, 'index.js'), 'module.exports = eval("bad")\n')
  writeFileSync(
    join(mPkg, 'package.json'),
    JSON.stringify({ name: 'marked', version: '18.4.5', main: 'index.js' }),
  )
  writeFileSync(join(mPkg, 'index.js'), 'module.exports = eval("bad")\n')

  const entry = join(base, 'app.ts')
  writeFileSync(
    entry,
    `import dayjs from 'dayjs'
import { marked } from 'marked'
const d = dayjs('2026-01-15T10:20:30Z')
console.log(d.add(2, 'day').format('YYYY-MM-DD'), d.subtract(1, 'month').format('YYYY-MM'), d.isBefore(dayjs('2026-02-01T00:00:00Z')), dayjs.isDayjs(d))
console.log(marked.parse('# Title\\n\\nHello **Jex** and \`code\`.').trim().replaceAll('\\n', '|'))
`,
  )

  const exe = join(base, `dm59${win ? '.exe' : ''}`)
  await runOk(process.execPath, [cli, 'build', entry, '--memory-stats', '-o', exe])
  assert.equal(
    await runOk(exe, []),
    '2026-01-17 2025-12 true true\n<h1>Title</h1>|<p>Hello <strong>Jex</strong> and <code>code</code>.</p>\n',
  )
  pass('built-in dayjs@1 & marked@18 acyclic compat')
}

export function stage29Ecosystem59Tests({
  tmp,
  add,
  pass,
  compare,
  checkCollections,
}: RunnerHooks) {
  assert.throws(
    () =>
      lower(
        'mut-arr-59.ts',
        'class M extends Array { constructor(n: number) { super(n); this.fill(0) } }',
        {
          noArc: true,
        },
      ),
    /array mutation requires ARC/,
  )
  compare('examples/ecosystem-59.ts')
  checkCollections('tests/fixtures/ecosystem-59.ts', [], [[], ['long']])
  for (const flags of [[], ['--no-arc']]) {
    checkCollections('tests/fixtures/ecosystem-59-noarc.ts', flags, [[], ['long']])
  }

  add(async () => {
    await verifyFastifyMultiVersion(tmp, pass)
    await verifyDayjsAndMarked(tmp, pass)
  })
}
