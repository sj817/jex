import assert from 'node:assert/strict'
import { existsSync, mkdirSync, symlinkSync, writeFileSync } from 'node:fs'
import { join, resolve } from 'node:path'
import { cli, type RunnerHooks, runOk, spawnAsync, win } from '../runner/runner.ts'

function assertZeroLeak(stderr: string, label: string): void {
  assert.match(stderr, /live_bytes=0\b/, `${label}: expected live_bytes=0\n${stderr}`)

  const col = /JEX_COLLECTIONS created=(\d+) destroyed=(\d+)\b/.exec(stderr)
  assert.ok(col && col[1] === col[2], `${label}: collection leak\n${stderr}`)
}

async function buildAndRun(
  tmp: string,
  name: string,
  code: string,
  flags: string[] = [],
): Promise<string> {
  const dir = join(tmp, name)
  mkdirSync(dir, { recursive: true })

  const entry = join(dir, 'main.ts')
  const exe = join(dir, `${name}${win ? '.exe' : ''}`)
  writeFileSync(entry, code, 'utf8')
  await runOk(process.execPath, [cli, 'build', entry, ...flags, '--memory-stats', '-o', exe], {
    cwd: dir,
  })

  const res = await spawnAsync(exe, [], { cwd: dir, timeout: 60000 })
  assert.equal(res.status, 0, `${name} failed:\n${res.stderr}`)
  assertZeroLeak(res.stderr, name)
  return res.stdout
}

async function verifyLodashBarrel(
  root: string,
  tmp: string,
  pass: (m: string) => void,
): Promise<void> {
  const nmSrc = join(root, '.jex', 'cache', 'npm-bench', 'node_modules')
  if (!existsSync(join(nmSrc, 'lodash-es'))) {
    return pass('wave1 lodash barrel skipped')
  }

  const dir = join(tmp, 'w1-lodash')
  mkdirSync(dir, { recursive: true })
  symlinkSync(nmSrc, join(dir, 'node_modules'), win ? 'junction' : 'dir')
  const entry = join(dir, 'main.ts')
  writeFileSync(
    entry,
    "import { chunk, uniq } from 'lodash-es'\nconsole.log(JSON.stringify(uniq([1,2,1,3])), JSON.stringify(chunk([1,2,3,4],2)))\n",
    'utf8',
  )

  const checkOut = await runOk(process.execPath, [cli, 'check', entry], { cwd: dir })

  const modMatch = /(\d+) modules/.exec(checkOut)
  assert.ok(modMatch && Number(modMatch[1]) < 100, `expected <100 modules, got: ${checkOut}`)
  pass(`wave1 lodash-es barrel pruned (${modMatch[1]} modules)`)
}

async function verifyPLimitNoCompat(
  root: string,
  tmp: string,
  pass: (m: string) => void,
): Promise<void> {
  const nmSrc = join(root, '.jex', 'cache', 'npm-bench', 'node_modules')
  if (!existsSync(join(nmSrc, 'p-limit'))) {
    return pass('wave1 p-limit skipped')
  }
  const dir = join(tmp, 'w1-plimit')
  mkdirSync(dir, { recursive: true })
  symlinkSync(nmSrc, join(dir, 'node_modules'), win ? 'junction' : 'dir')

  const entry = join(dir, 'main.ts')

  const exe = join(dir, `w1-plimit${win ? '.exe' : ''}`)
  writeFileSync(
    entry,
    "import pLimit from 'p-limit'\nconst limit = pLimit(2)\nconst out = await Promise.all([1,2,3,4].map((n) => limit(async () => n * 10)))\nconsole.log(out.join(','))\n",
    'utf8',
  )
  await runOk(
    process.execPath,
    [cli, 'build', entry, '--no-builtin-compat', '--memory-stats', '-o', exe],
    { cwd: dir },
  )
  const res = await spawnAsync(exe, [], { cwd: dir, timeout: 60000 })
  assert.equal(res.status, 0, res.stderr)
  assert.equal(res.stdout.trim(), '10,20,30,40')
  assertZeroLeak(res.stderr, 'w1-plimit')
  pass('wave1 p-limit --no-builtin-compat & SCC zero-leak')
}

const WS_CODE = [
  "import net from 'node:net'; import crypto from 'node:crypto'",
  'const srv = net.createServer((sock) => {',
  'let upgraded = false, buf: Buffer = Buffer.alloc(0)',
  "sock.on('data', (chunk: Buffer) => {",
  '    buf = Buffer.concat([buf, chunk])',
  '    if (!upgraded) {',
  "      const txt = buf.toString('utf8')",
  '      const crlf = String.fromCharCode(13, 10), idx = txt.indexOf(crlf + crlf)',
  '      if (idx === -1) return',
  '      const m = /Sec-WebSocket-Key: (.+)/i.exec(txt)',
  "      const accept = crypto.createHash('sha1').update((m ? m[1].trim() : '') + '258EAFA5-E914-47DA-95CA-C5AB0DC85B11').digest('base64')",
  "      sock.write('HTTP/1.1 101 Switching Protocols' + crlf + 'Upgrade: websocket' + crlf + 'Connection: Upgrade' + crlf + 'Sec-WebSocket-Accept: ' + accept + crlf + crlf)",
  '      upgraded = true; buf = buf.subarray(idx + 4)',
  '    }',
  '    while (buf.length >= 6) {',
  '      const op = buf[0] & 0x0f, len = buf[1] & 0x7f, mask = buf.subarray(2, 6)',
  '      if (buf.length < 6 + len) break',
  '      const frame = Buffer.alloc(2 + len); frame[0] = op === 8 ? 0x88 : 0x81; frame[1] = len',
  '      for (let i = 0; i < len; i++) frame[2 + i] = buf[6 + i] ^ mask[i & 3]',
  '      buf = buf.subarray(6 + len); sock.write(frame); if (op === 8) sock.end()',
  '    }',
  '  })',
  '})',
  "await new Promise<void>((r) => srv.listen(0, '127.0.0.1', () => r()))",
  'const echoed = await new Promise<string>((resolve) => {',
  "  const ws = new WebSocket('ws://127.0.0.1:' + (srv.address() as { port: number }).port + '/ws')",
  "  ws.onopen = () => ws.send('ping-w2')",
  '  ws.onmessage = (ev) => { const d = String(ev.data); ws.close(); resolve(d) }',
  '})',
  'await new Promise<void>((r) => srv.close(() => r()))',
  'console.log(echoed)',
].join('\n')

const POOLED_FETCH_CODE = [
  "import http from 'node:http'",
  "const srv = http.createServer((req, res) => { res.writeHead(200); res.end('ok:' + (req.url || '/')) })",
  "await new Promise<void>((r) => srv.listen(0, '127.0.0.1', () => r()))",
  "const base = 'http://127.0.0.1:' + (srv.address() as { port: number }).port",
  "const list = await Promise.all(Array.from({ length: 8 }, (_, i) => fetch(base + '/p' + i).then((r) => r.text())))",
  "const reader = (await fetch(base + '/stream')).body!.getReader()",
  'const dec = new TextDecoder()',
  "let st = ''",
  'while (true) { const { done, value } = await reader.read(); if (done) break; st += dec.decode(value) }',
  'await new Promise<void>((r) => srv.close(() => r()))',
  'console.log(list.length, list[0], list[7], st)',
].join('\n')

export function stage52Wave1HardbonesTests({ tmp, add, pass }: RunnerHooks): void {
  const root = resolve(import.meta.dirname, '../..')
  add(() => verifyLodashBarrel(root, tmp, pass))
  add(() => verifyPLimitNoCompat(root, tmp, pass))
  add(async () => {
    const out = await buildAndRun(
      tmp,
      'w1-events-weak',
      [
        "import { EventEmitter } from 'node:events'",
        'class Sub extends EventEmitter { seen = 0 }',
        'const ee = new Sub()',
        "ee.once('ping', () => { ee.seen += 1 })",
        "ee.emit('ping'); ee.emit('ping')",
        'const k = { id: 7 }',
        'const wr = new WeakRef(k)',
        'const wm = new WeakMap()',
        'wm.set(k, { k })',
        'let cleaned = 0',
        "const fr = new FinalizationRegistry((tok: string) => { if (tok === 't1') cleaned += 1 })",
        "fr.register(k, 't1')",
        'console.log(ee.seen, wr.deref()?.id, wm.has(k), typeof cleaned)',
      ].join('\n'),
    )
    assert.equal(out.trim(), '1 7 true number')
    pass('wave1 EventEmitter self-listen + WeakRef + FinalizationRegistry + Ephemeron WeakMap')
  })
  add(async () => {
    const dir = join(tmp, 'w1-ts')
    mkdirSync(dir, { recursive: true })
    writeFileSync(
      join(dir, 'defs.ts'),
      'export enum Color { Red = 1, Blue = 2 }\nexport const enum Flags { Read = 1, Write = 2 }\nexport namespace MathX { export function dbl(x: number) { return x * 2 } }\n',
      'utf8',
    )
    const entry = join(dir, 'main.ts')
    const exe = join(dir, `w1-ts${win ? '.exe' : ''}`)
    writeFileSync(
      entry,
      "import { Color, Flags, MathX } from './defs.ts'\nclass Box { *gen() { yield 1; yield 2 } }\nconst vals = [...new Box().gen()]\nconsole.log(Color.Blue, Color[2], Flags.Write, MathX.dbl(5), vals.join(','))\n",
      'utf8',
    )
    await runOk(process.execPath, [cli, 'build', entry, '--memory-stats', '-o', exe], { cwd: dir })
    const res = await spawnAsync(exe, [], { cwd: dir, timeout: 60000 })
    assert.equal(res.status, 0, res.stderr)
    assert.equal(res.stdout.trim(), '2 Blue 2 10 1,2')
    assertZeroLeak(res.stderr, 'w1-ts')
    pass('wave1 TS export enum/const enum/namespace + class *gen')
  })
  add(async () => {
    const out = await buildAndRun(
      tmp,
      'w1-io-intl',
      [
        "import { promises as fsp } from 'node:fs'",
        "import { gzipSync, gunzipSync } from 'node:zlib'",
        "const p = './sample.txt'",
        "await fsp.writeFile(p, 'hello-iopool')",
        "const txt = await fsp.readFile(p, 'utf8')",
        'const st = await fsp.stat(p)',
        "const gz = gunzipSync(gzipSync(Buffer.from(txt))).toString('utf8')",
        "const rtf = new Intl.RelativeTimeFormat('en', { numeric: 'auto' }).format(-1, 'day')",
        "const lf = new Intl.ListFormat('en', { type: 'conjunction' }).format(['a', 'b', 'c'])",
        "const dn = new Intl.DisplayNames('en', { type: 'region' }).of('US')",
        'console.log(txt, st.size, gz, rtf, lf, dn)',
      ].join('\n'),
    )
    assert.match(out, /^hello-iopool 12 hello-iopool /)
    pass('wave1 IoPool fsp + zlib + Intl RelativeTimeFormat/ListFormat/DisplayNames')
  })
  add(async () => {
    const out = await buildAndRun(tmp, 'w1-pooled-fetch', POOLED_FETCH_CODE)
    assert.equal(out.trim(), '8 ok:/p0 ok:/p7 ok:/stream')
    pass('wave2 pooled fetch + res.body.getReader() zero-leak')
  })
  add(async () => {
    const out = await buildAndRun(tmp, 'w1-ws-server', WS_CODE)
    assert.equal(out.trim(), 'ping-w2')
    pass('wave1 non-blocking WS Upgrade + WebSocket round-trip zero-leak')
  })
}
