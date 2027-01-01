import assert from 'node:assert/strict'
import { mkdirSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { lower } from '../../src/compiler/frontend/frontend.ts'
import { cli, type RunnerHooks, runOk, win } from '../runner/runner.ts'

function testRejects58() {
  for (const code of [
    'const x = 1; [x] = [2]',
    'const x = 1; ({ a: x } = { a: 2 })',
    'const x = 1; ({ ...x } = { a: 2 })',
  ]) {
    assert.throws(() => lower('invalid-58.ts', code), /invalid-58\.ts:\d+:\d+/)
  }
  for (const code of [
    'const o = { a: 1 }; ({ a: o.a } = { a: 2 })',
    'const a = [1]; [a[0]] = [2]',
  ]) {
    assert.throws(() => lower('noarc-58.ts', code, { noArc: true }), /property writes require ARC/)
  }
}

async function verifyKoaMultiVersion(tmp: string, pass: (name: string) => void) {
  const base = join(tmp, 'koa-multi-58')
  for (const [sub, ver, checkCode, expectOut] of [
    [
      'v2',
      '2.16.4',
      `const r1 = await fetch(\`\${base}/hi?lang=zh\`, { headers: { cookie: 'sid=abc' } })
const r2 = await fetch(\`\${base}/back\`, { headers: { referer: \`\${base}/home\` }, redirect: 'manual' })
const r3 = await fetch(\`\${base}/boom\`)
console.log(r1.status, r1.headers.get('x-ver'), await r1.text())
console.log(r2.status, r2.headers.get('location'))
console.log(r3.status, await r3.text())`,
      (port: number) =>
        `200 koa2 {"ok":true,"lang":"zh","sid":"abc","origin":"http://127.0.0.1:${port}","hasBack":false}\n302 http://127.0.0.1:${port}/home\n400 legacy-bad\n`,
    ],
    [
      'v3',
      '3.3.1',
      `const r1 = await fetch(\`\${base}/hi?lang=zh\`, { headers: { cookie: 'sid=xyz', origin: 'https://jex.dev' } })

const r2 = await fetch(\`\${base}/back\`, { headers: { referer: \`\${base}/home\` }, redirect: 'manual' })

const r3 = await fetch(\`\${base}/boom\`)
console.log(r1.status, r1.headers.get('x-ver'), await r1.text())
console.log(r2.status, r2.headers.get('location'))
console.log(r3.status, await r3.text())`,
      (port: number) =>
        `200 koa3 {"ok":true,"lang":"zh","sid":"xyz","origin":"https://jex.dev","hasBack":true}\n302 http://127.0.0.1:${port}/home\n400 strict-bad\n`,
    ],
  ] as const) {
    const dir = join(base, sub)
    const pkg = join(dir, 'node_modules', 'koa')
    mkdirSync(pkg, { recursive: true })
    writeFileSync(
      join(pkg, 'package.json'),
      JSON.stringify({ name: 'koa', version: ver, main: 'index.js' }),
    )
    writeFileSync(join(pkg, 'index.js'), 'module.exports = eval("bad")\n')
    const appFile = join(dir, 'app.ts')
    writeFileSync(
      appFile,
      `import Koa from 'koa'

const app = new Koa()
app.use(async (ctx: any, next: () => Promise<void>) => {
  ctx.set('x-ver', 'koa${sub === 'v2' ? '2' : '3'}')
  ctx.set('connection', 'close')
  await next()
})
app.use(async (ctx: any) => {
  if (ctx.path === '/hi') {
    ctx.cookies.set('seen', '1')
    ctx.body = { ok: true, lang: ctx.query.lang, sid: ctx.cookies.get('sid'), origin: ctx.origin, hasBack: typeof ctx.back === 'function' }
    return
  }
  if (ctx.path === '/back') {
    ${sub === 'v2' ? "ctx.redirect('back', '/fallback')" : "ctx.back('/fallback')"}
    return
  }
  if (ctx.path === '/boom') {
    ${sub === 'v2' ? "ctx.throw('legacy-bad', 400)" : "ctx.throw(400, 'strict-bad')"}
  }
})

let server: any
await new Promise<void>((r) => { server = app.listen(0, '127.0.0.1', () => r()) })

const port = (server.address() as { port: number }).port
console.log('PORT', port)
try {
  const base = \`http://127.0.0.1:\${port}\`
  ${checkCode}
} finally {
  await new Promise<void>((r) => server.close(() => r()))
}
`,
    )
    const exe = join(dir, `koa-${sub}${win ? '.exe' : ''}`)
    await runOk(process.execPath, [cli, 'build', appFile, '--memory-stats', '-o', exe])
    const out = await runOk(exe, [])
    const nl = out.indexOf('\n')
    const port = Number(out.slice(0, nl).replace('PORT ', ''))
    assert.equal(out.slice(nl + 1), expectOut(port))
    pass(`built-in Koa ${sub} (${ver}) multi-version HTTP compat`)
  }
}

async function verifyZodAndCjs(tmp: string, pass: (name: string) => void) {
  const base = join(tmp, 'zod-cjs-58')
  for (const [sub, ver] of [
    ['v3', '3.25.76'],
    ['v4', '4.6.7'],
  ] as const) {
    const dir = join(base, sub)
    const pkg = join(dir, 'node_modules', 'zod')
    mkdirSync(pkg, { recursive: true })
    writeFileSync(
      join(pkg, 'package.json'),
      JSON.stringify({ name: 'zod', version: ver, main: 'index.js' }),
    )
    writeFileSync(join(pkg, 'index.js'), 'module.exports = eval("bad")\n')
    const appFile = join(dir, 'app.ts')
    writeFileSync(
      appFile,
      `import { z } from 'zod'

const User = z.object({ name: z.string().trim().min(2), age: z.coerce.number().int().positive(), role: z.enum(['admin', 'user']).default('user') })

const ok = User.parse({ name: '  Ada ', age: '30', extra: true })

const bad = User.safeParse({ name: 'A', age: -1 })
console.log(JSON.stringify(ok), bad.success, !bad.success && bad.error.issues.length >= 2)
`,
    )
    for (const [label, flags] of [
      ['arc', []],
      ['--no-arc', ['--no-arc']],
    ] as const) {
      const exe = join(dir, `zod-${sub}-${label}${win ? '.exe' : ''}`)
      await runOk(process.execPath, [cli, 'build', appFile, ...flags, '--memory-stats', '-o', exe])
      assert.equal(await runOk(exe, []), '{"name":"Ada","age":30,"role":"user"} false true\n')
    }
    pass(`built-in Zod ${sub} (${ver}) dual-mode ARC & --no-arc`)
  }

  const cjsDir = join(base, 'cjs-const-out')
  mkdirSync(cjsDir, { recursive: true })
  writeFileSync(
    join(cjsDir, 'mod.cjs'),
    'const out = { answer: 42, greet(n) { return "hi:" + n } }\nmodule.exports = out\n',
  )
  const cjsEntry = join(cjsDir, 'entry.ts')
  writeFileSync(
    cjsEntry,
    "import { answer, greet } from './mod.cjs'\nconsole.log(answer, greet('jex'))\n",
  )
  const cjsExe = join(cjsDir, `cjs58${win ? '.exe' : ''}`)
  await runOk(process.execPath, [cli, 'build', cjsEntry, '--memory-stats', '-o', cjsExe])
  assert.equal(await runOk(cjsExe, []), '42 hi:jex\n')
  pass('CJS const out = {...}; module.exports = out named exports')
}

export function stage28Ecosystem58Tests({
  tmp,
  add,
  pass,
  compare,
  checkCollections,
  rejectCall,
}: RunnerHooks) {
  testRejects58()
  compare('examples/ecosystem-58.ts')
  checkCollections('tests/fixtures/ecosystem-58.ts', [], [[], ['long']], async (bin) => {
    await rejectCall(bin, 'method-xray', /\(\.resolve on undef\)/)
  })
  checkCollections('tests/fixtures/ecosystem-58.ts', ['--strict-acyclic'], [[]], async (bin) => {
    await rejectCall(bin, 'array-cycle', /cyclic reference/)
  })
  for (const flags of [[], ['--no-arc']]) {
    checkCollections('tests/fixtures/ecosystem-58-noarc.ts', flags, [[], ['long']])
  }
  add(async () => {
    await verifyKoaMultiVersion(tmp, pass)
    await verifyZodAndCjs(tmp, pass)
  })
}
