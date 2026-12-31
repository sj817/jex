import assert from 'node:assert/strict'
import { mkdirSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { lower } from '../../src/compiler/frontend/frontend.ts'
import { cli, type RunnerHooks, runOk, spawnAsync, win } from '../runner/runner.ts'

function stage10RejectTests() {
  const noArcRejects: [string, RegExp][] = [
    ['Object.setPrototypeOf({}, null)', /Object\.setPrototypeOf requires ARC/],
    ['Reflect.setPrototypeOf({}, null)', /Reflect\.setPrototypeOf requires ARC/],
    [
      'import { EventEmitter } from "node:events"; class C extends EventEmitter {}',
      /EventEmitter requires ARC/,
    ],
    ['import { duplexPair } from "node:stream"; duplexPair()', /node:stream requires ARC/],
    ['import { destroy } from "node:stream"; destroy(null)', /node:stream requires ARC/],
    ['import { scheduler } from "node:timers/promises"; scheduler.wait(1)', /timers require ARC/],
    ['import { scheduler } from "node:timers/promises"; scheduler.yield()', /timers require ARC/],
    ['const b = Buffer.alloc(4); b.writeUIntLE(1, 0, 2)', /buffer mutation requires ARC/],
    ['const b = Buffer.alloc(4); b.utf8Write("a", 0)', /buffer mutation requires ARC/],
  ]
  for (const [code, pattern] of noArcRejects) {
    assert.throws(() => lower('noarc-38.ts', code, { noArc: true }), pattern)
  }

  const invalid = [
    'import { scheduler } from "node:timers/promises"; scheduler.unknown()',
    'import url from "node:url"; url.unknown()',
    'import { bytes } from "node:stream/consumers"; bytes.unknown()',
  ]
  for (const code of invalid) {
    assert.throws(() => lower('invalid-38.ts', code), /invalid-38\.ts:\d+:\d+/)
  }
}

export function stage10Tier1Part1Tests({ compare, checkCollections }: RunnerHooks) {
  stage10RejectTests()
  compare('examples/tier1-part1-38.ts')
  checkCollections('tests/fixtures/tier1-part1-38.ts', [], [[], ['long']])
  for (const flags of [[], ['--no-arc']]) {
    checkCollections('tests/fixtures/tier1-part1-noarc-38.ts', flags, [[], ['long']])
  }
}

function stage11RejectTests() {
  const noArcRejects: [string, RegExp][] = [
    ['import fs from "node:fs"; fs.fchmod(3, 0o644, () => {})', /callback fs APIs require ARC/],
    ['import fs from "node:fs"; fs.readv(3, [], () => {})', /callback fs APIs require ARC/],
    ['import fs from "node:fs"; fs.exists("a", () => {})', /callback fs APIs require ARC/],
    ['import fsp from "node:fs/promises"; fsp.chown("a", 0, 0)', /Promise and async require ARC/],
    [
      'process.setUncaughtExceptionCaptureCallback(() => {})',
      /process uncaught capture requires ARC/,
    ],
    ['import util from "node:util"; util.debounce(() => {}, 10)', /util\.debounce requires ARC/],
    ['import util from "node:util"; util.throttle(() => {}, 1, 10)', /util\.throttle requires ARC/],
    ['import perf from "node:perf_hooks"; perf.createHistogram()', /perf_hooks requires ARC/],
    [
      'import wt from "node:worker_threads"; wt.setEnvironmentData("a", 1)',
      /worker_threads\.setEnvironmentData requires ARC/,
    ],
    [
      'import wt from "node:worker_threads"; wt.receiveMessageOnPort(null)',
      /worker_threads\.receiveMessageOnPort requires ARC/,
    ],
  ]
  for (const [code, pattern] of noArcRejects) {
    assert.throws(() => lower('noarc-39.ts', code, { noArc: true }), pattern)
  }

  const invalid = [
    'import http from "node:http"; http.Agent()',
    'import https from "node:https"; https.Agent()',
    'const name = "node:path"; process.getBuiltinModule(name)',
    'import perf from "node:perf_hooks"; perf.unknown()',
  ]
  for (const code of invalid) {
    assert.throws(() => lower('invalid-39.ts', code), /invalid-39\.ts:\d+:\d+/)
  }
}

export function stage11Tier1Part2Tests({ tmp, add, pass, compare, checkCollections }: RunnerHooks) {
  stage11RejectTests()
  compare('examples/tier1-part2-39.ts')
  checkCollections('tests/fixtures/tier1-part2-39.ts', [], [[], ['long']])
  for (const flags of [[], ['--no-arc']]) {
    checkCollections('tests/fixtures/tier1-part2-noarc-39.ts', flags, [[], ['long']])
  }
  add(async () => {
    const file = join(tmp, 'uncaught-capture-39.ts')
    writeFileSync(
      file,
      `
      process.setUncaughtExceptionCaptureCallback((err: any) => {
        console.log('captured:', err.name, err.message, process.hasUncaughtExceptionCaptureCallback())
      })
      throw new Error('boom-39')
      `,
    )
    const exe = join(tmp, `uncaught-capture-39${win ? '.exe' : ''}`)
    await runOk(process.execPath, [cli, 'build', file, '--memory-stats', '-o', exe])
    const [nodeRes, jexRes] = await Promise.all([
      spawnAsync(process.execPath, [file], { timeout: 30000 }),
      spawnAsync(exe, [], { timeout: 30000 }),
    ])
    assert.equal(nodeRes.status, 0, nodeRes.stderr)
    assert.equal(jexRes.status, 0, jexRes.stderr)
    assert.equal(jexRes.stdout, nodeRes.stdout)
    assert.equal(jexRes.stdout.trim(), 'captured: Error boom-39 true')
    assert.match(jexRes.stderr, /live_bytes=0 /)
    assert.match(jexRes.stderr, /JEX_COLLECTIONS created=(\d+) destroyed=\1 /)
    pass('process.setUncaughtExceptionCaptureCallback')
  })
}

function stage12RejectTests() {
  const noArcRejects: [string, RegExp][] = [
    ['Error.captureStackTrace({})', /Error\.captureStackTrace requires ARC/],
    ['import dns from "node:dns"; dns.resolveTxt("a", () => {})', /node:dns requires ARC/],
    ['import dns from "node:dns/promises"; dns.resolveMx("a")', /node:dns requires ARC/],
    ['import dns from "node:dns/promises"; dns.reverse("127.0.0.1")', /node:dns requires ARC/],
  ]
  for (const [code, pattern] of noArcRejects) {
    assert.throws(() => lower('noarc-40.ts', code, { noArc: true }), pattern)
  }

  const invalid = [
    'Intl.PluralRules("en")',
    'Intl.Segmenter("en")',
    'Intl.unknown()',
    'new Intl.Unknown()',
    'const x = Error.unknownProp',
  ]
  for (const code of invalid) {
    assert.throws(() => lower('invalid-40.ts', code), /invalid-40\.ts:\d+:\d+/)
  }
}

export function stage12SysIntlDnsTests({ compare, checkCollections }: RunnerHooks) {
  stage12RejectTests()
  compare('examples/sys-intl-dns-40.ts')
  checkCollections('tests/fixtures/sys-intl-dns-40.ts', [], [[], ['long']])
  for (const flags of [[], ['--no-arc']]) {
    checkCollections('tests/fixtures/sys-intl-noarc-40.ts', flags, [[], ['long']])
  }
}

function stage13RejectTests() {
  const noArcRejects: [string, RegExp][] = [
    [
      'import zlib from "node:zlib"; zlib.brotliCompress("a", () => {})',
      /callback zlib APIs require ARC/,
    ],
    [
      'import zlib from "node:zlib"; zlib.brotliDecompress(Buffer.alloc(0), () => {})',
      /callback zlib APIs require ARC/,
    ],
    ['import zlib from "node:zlib"; zlib.createBrotliCompress()', /node:stream requires ARC/],
    ['import zlib from "node:zlib"; zlib.createBrotliDecompress()', /node:stream requires ARC/],
  ]
  for (const [code, pattern] of noArcRejects) {
    assert.throws(() => lower('noarc-41.ts', code, { noArc: true }), pattern)
  }

  const invalid = [
    'import "sqlite"',
    'import { DatabaseSync } from "node:sqlite"; DatabaseSync(":memory:")',
    'import { StatementSync } from "node:sqlite"; new StatementSync()',
    'import { missing } from "node:sqlite"',
  ]
  for (const code of invalid) {
    assert.throws(() => lower('invalid-41.ts', code), /invalid-41\.ts:\d+:\d+/)
  }
}

export function stage13SqliteBrotliTests({ compare, checkCollections }: RunnerHooks) {
  stage13RejectTests()
  compare('examples/sqlite-brotli-41.ts')
  checkCollections('tests/fixtures/sqlite-brotli-41.ts', [], [[], ['long']])
  for (const flags of [[], ['--no-arc']]) {
    checkCollections('tests/fixtures/sqlite-brotli-noarc-41.ts', flags, [[], ['long']])
  }
}

function stage14RejectTests() {
  const noArcRejects: [string, RegExp][] = [
    ['import tls from "node:tls"; tls.createServer({})', /node:tls requires ARC/],
    ['import https from "node:https"; https.createServer({})', /node:https requires ARC/],
    ['import http2 from "node:http2"; http2.createServer()', /node:http2 requires ARC/],
    ['import http2 from "node:http2"; http2.createSecureServer({})', /node:http2 requires ARC/],
    [
      'import http2 from "node:http2"; http2.connect("http://127.0.0.1")',
      /node:http2 requires ARC/,
    ],
  ]
  for (const [code, pattern] of noArcRejects) {
    assert.throws(() => lower('noarc-42.ts', code, { noArc: true }), pattern)
  }

  const invalid = [
    'import tls from "node:tls"; tls.Server({})',
    'import https from "node:https"; https.Server({})',
    'import { missing } from "node:http2"',
  ]
  for (const code of invalid) {
    assert.throws(() => lower('invalid-42.ts', code), /invalid-42\.ts:\d+:\d+/)
  }
}

export function stage14RsaTlsHttp2Tests({ compare, checkCollections }: RunnerHooks) {
  stage14RejectTests()
  compare('examples/rsa-tls-http2-42.ts')
  checkCollections('tests/fixtures/rsa-tls-http2-42.ts', [], [[], ['long']])
  for (const flags of [[], ['--no-arc']]) {
    checkCollections('tests/fixtures/rsa-noarc-42.ts', flags, [[], ['long']])
  }
}

function stage15RejectTests() {
  const noArcRejects: [string, RegExp][] = [
    ['new Proxy({}, {})', /Proxy requires ARC/],
    ['Proxy.revocable({}, {})', /Proxy requires ARC/],
    ['import { fork } from "node:child_process"; fork("a.js")', /child_process\.fork requires ARC/],
    ['process.send(1)', /process\.send requires ARC/],
    ['process.disconnect()', /process\.disconnect requires ARC/],
    ['import test from "node:test"; test.only("a", () => {})', /node:test requires ARC/],
    ['import { tap } from "node:test/reporters"; tap([])', /node:test requires ARC/],
    ['import { dot } from "node:test/reporters"; dot([])', /node:test requires ARC/],
    ['import { spec } from "node:test/reporters"; new spec()', /node:test requires ARC/],
  ]
  for (const [code, pattern] of noArcRejects) {
    assert.throws(() => lower('noarc-43.ts', code, { noArc: true }), pattern)
  }

  const invalid = [
    'Proxy({}, {})',
    'Proxy.unknown()',
    'import { missing } from "node:test/reporters"',
    'import "test/reporters"',
  ]
  for (const code of invalid) {
    assert.throws(() => lower('invalid-43.ts', code), /invalid-43\.ts:\d+:\d+/)
  }
}

export function stage15IpcTestProxyTests({
  tmp,
  add,
  pass,
  compare,
  checkCollections,
}: RunnerHooks) {
  stage15RejectTests()
  compare('examples/ipc-test-proxy-43.ts', [])
  checkCollections('tests/fixtures/ipc-test-proxy-43.ts', [], [[], ['long']])
  add(async () => {
    const file = 'tests/fixtures/test-pro-43.ts'
    const exe = join(tmp, `test-pro-43${win ? '.exe' : ''}`)
    const snap = join(tmp, 'test-pro-43.snap')
    await runOk(process.execPath, [cli, 'build', file, '--memory-stats', '-o', exe])
    const traceLine = (s: string) => s.split(/\r?\n/).find((l) => l.startsWith('TRACE:'))
    const assertClean = (stderr: string) => {
      const m = /JEX_COLLECTIONS created=(\d+) destroyed=(\d+) peak_live=(\d+)/.exec(stderr)
      assert.ok(m && m[1] === m[2] && Number(m[3]) < 64, stderr)
      assert.match(stderr, /live_bytes=0 /)
      return m[0]
    }
    const [nodePass, jexUpd] = await Promise.all([
      spawnAsync(process.execPath, [file, 'pass'], { timeout: 60000 }),
      spawnAsync(exe, ['pass', snap, '--test-update-snapshots'], { timeout: 60000 }),
    ])
    assert.equal(nodePass.status, 0, nodePass.stderr)
    assert.equal(jexUpd.status, 0, jexUpd.stderr)
    assert.equal(traceLine(jexUpd.stdout), traceLine(nodePass.stdout))
    assert.match(jexUpd.stdout, /# tests 4\b/)
    assert.match(jexUpd.stdout, /# pass 4\b/)
    assert.match(jexUpd.stdout, /# fail 0\b/)
    assertClean(jexUpd.stderr)

    const jexSnap = await spawnAsync(exe, ['pass', snap], { timeout: 60000 })
    assert.equal(jexSnap.status, 0, jexSnap.stderr)
    assert.equal(traceLine(jexSnap.stdout), traceLine(nodePass.stdout))
    pass(`node:test pro pass+snapshot ${assertClean(jexSnap.stderr)}`)

    const [nodeOnly, jexOnly] = await Promise.all([
      spawnAsync(process.execPath, [file, 'only'], { timeout: 60000 }),
      spawnAsync(exe, ['only'], { timeout: 60000 }),
    ])
    assert.equal(nodeOnly.status, 0, nodeOnly.stderr)
    assert.equal(jexOnly.status, 0, jexOnly.stderr)
    assert.equal(traceLine(jexOnly.stdout), traceLine(nodeOnly.stdout))
    assert.match(jexOnly.stdout, /# tests 2\b/)
    assert.match(jexOnly.stdout, /# pass 2\b/)
    pass(`node:test pro only ${assertClean(jexOnly.stderr)}`)

    const [nodeFail, jexFail] = await Promise.all([
      spawnAsync(process.execPath, [file, 'fail'], { timeout: 60000 }),
      spawnAsync(exe, ['fail'], { timeout: 60000 }),
    ])
    assert.equal(nodeFail.status, 1, nodeFail.stderr)
    assert.equal(jexFail.status, 1, jexFail.stderr)
    assert.equal(traceLine(jexFail.stdout), traceLine(nodeFail.stdout))
    assert.match(jexFail.stdout, /plan expected 2 assertions but received 1/)
    assert.match(jexFail.stdout, /test was expected to fail but passed/)
    assert.match(jexFail.stdout, /# fail 2\b/)
    pass(`node:test pro fail ${assertClean(jexFail.stderr)}`)
  })
}

function stage16RejectTests(tmp: string) {
  const invalid = [
    'import Module from "node:module"; Module("a")',
    'import "nonexistent-npm-pkg-44"',
  ]
  for (const code of invalid) {
    assert.throws(() => lower('invalid-44.ts', code), /invalid-44\.ts:\d+:\d+/)
  }
  const noArcRejects: [string, RegExp][] = [
    [
      'import { createRequire } from "node:module"; const x = "a"; createRequire(x)',
      /runtime createRequire requires ARC/,
    ],
    [
      'import { registerHooks } from "node:module"; registerHooks({})',
      /module\.registerHooks requires ARC/,
    ],
    ['process.dlopen({}, "a.node")', /process\.dlopen requires ARC/],
    [
      'import { Worker } from "node:worker_threads"; new Worker("w.js")',
      /worker_threads\.Worker requires ARC/,
    ],
  ]
  for (const [code, pattern] of noArcRejects) {
    assert.throws(() => lower('noarc-54.ts', code, { noArc: true }), pattern)
  }

  const badCjsDir = join(tmp, 'bad-cjs-44')
  mkdirSync(badCjsDir, { recursive: true })
  const badCjs = join(badCjsDir, 'dyn.cjs')
  writeFileSync(badCjs, 'const x = "node:path"; const p = require(x); module.exports = p\n')
  assert.throws(() => lower(badCjs), /dynamic require\(\) is not supported/)

  const badCompatDir = join(tmp, 'bad-compat-44')
  mkdirSync(badCompatDir, { recursive: true })
  const badCompatApp = join(badCompatDir, 'app.ts')
  writeFileSync(badCompatApp, 'console.log(1)\n')
  writeFileSync(join(badCompatDir, 'jex.compat.json'), '{ invalid json')
  assert.throws(() => lower(badCompatApp), /invalid jex\.compat\.json/)
  writeFileSync(join(badCompatDir, 'jex.compat.json'), JSON.stringify({ overrides: { a: 123 } }))
  assert.throws(() => lower(badCompatApp), /must be a non-empty string/)
}

function writeStage16NpmProject(root: string): string {
  const write = (rel: string, content: string) => {
    const full = join(root, rel)
    mkdirSync(join(full, '..'), { recursive: true })
    writeFileSync(full, content)
    return full
  }
  write('package.json', JSON.stringify({ name: 'stage16-app', type: 'module' }))
  write(
    'node_modules/esm-math/package.json',
    JSON.stringify({
      name: 'esm-math',
      type: 'module',
      exports: {
        '.': { node: './dist/index.mjs', default: './dist/fallback.mjs' },
        './sub': './dist/sub.mjs',
      },
    }),
  )
  write(
    'node_modules/esm-math/dist/index.mjs',
    "export function triple(n) { return n * 3 }\nexport const tag = 'esm-node'\n",
  )
  write('node_modules/esm-math/dist/sub.mjs', 'export const factor = 7\n')
  write(
    'node_modules/cjs-helper/package.json',
    JSON.stringify({ name: 'cjs-helper', main: './index.js' }),
  )
  write(
    'node_modules/cjs-helper/index.js',
    "var base = 2\nexports.mul = function mul(a, b) { return a * b * base }\nexports.label = 'cjs-h'\n",
  )
  write(
    'node_modules/cjs-kit/package.json',
    JSON.stringify({ name: 'cjs-kit', main: './index.cjs' }),
  )
  write('node_modules/cjs-kit/data.json', JSON.stringify({ offset: 5, items: [1, 2, 3] }))
  write(
    'node_modules/cjs-kit/index.cjs',
    [
      "const path = require('node:path')",
      "const { mul, label } = require('cjs-helper')",
      "const data = require('./data.json')",
      'function compute(n) { return mul(n, data.items.length) + data.offset }',
      "module.exports = { compute, info: () => label + ':' + path.basename(__filename) + ':' + path.basename(__dirname) }",
      '',
    ].join('\n'),
  )
  write(
    'node_modules/@demo/scoped-pkg/package.json',
    JSON.stringify({ name: '@demo/scoped-pkg', type: 'module', main: './index.js' }),
  )
  write('node_modules/@demo/scoped-pkg/index.js', "export const scoped = 'ok-scoped'\n")
  return write(
    'app.ts',
    [
      "import { scoped } from '@demo/scoped-pkg'",
      "import kit, { compute } from 'cjs-kit'",
      "import { tag, triple } from 'esm-math'",
      "import { factor } from 'esm-math/sub'",
      "import Module, { createRequire, findPackageJSON } from 'node:module'",
      "import path from 'node:path'",
      'const req = createRequire(import.meta.url)',
      "const kitReq = req('cjs-kit')",
      "const dataReq = req('./node_modules/cjs-kit/data.json')",
      "const pathReq = req('node:path')",
      "const clean = (p: string | undefined) => (p ?? '').replace(/^\\\\\\\\\\?\\\\/, '')",
      "const scopedPkg = clean(findPackageJSON('@demo/scoped-pkg', import.meta.url))",
      "const selfPkg = clean(findPackageJSON('.', new URL(import.meta.url)))",
      "let missCode = ''",
      'try {',
      "  findPackageJSON('nonexistent-pkg-xyz', import.meta.url)",
      '} catch (e: any) {',
      '  missCode = e.code',
      '}',
      "let schemeCode = ''",
      'try {',
      "  findPackageJSON('node:fs')",
      '} catch (e: any) {',
      '  schemeCode = e.code',
      '}',
      "const rounds = process.argv[2] === 'long' ? 500 : 1",
      'let acc = 0',
      'for (let i = 0; i < rounds; i++) {',
      "  const m = new Module('id-' + i, null)",
      '  if (!(m instanceof Module)) throw new Error("not Module")',
      '  acc += compute(2) + triple(factor)',
      '}',
      'console.log([',
      '  tag,',
      '  scoped,',
      '  compute(4),',
      '  kit.compute(4),',
      '  kitReq.compute(4),',
      '  kit.info(),',
      '  dataReq.offset,',
      "  pathReq.posix.basename('/x/y.js'),",
      '  path.basename(path.dirname(scopedPkg)),',
      '  path.basename(path.dirname(selfPkg)),',
      '  missCode,',
      '  schemeCode,',
      '  acc,',
      "].join('|'))",
      '',
    ].join('\n'),
  )
}

function writeStage16CompatProject(root: string): string {
  const write = (rel: string, content: string) => {
    const full = join(root, rel)
    mkdirSync(join(full, '..'), { recursive: true })
    writeFileSync(full, content)
    return full
  }
  write('package.json', JSON.stringify({ name: 'stage16-compat', type: 'module' }))
  write(
    'node_modules/legacy-eval-pkg/package.json',
    JSON.stringify({ name: 'legacy-eval-pkg', main: './index.js' }),
  )
  write('node_modules/legacy-eval-pkg/index.js', 'module.exports = { calc: (s) => eval(s) }\n')
  write(
    'shims/legacy-eval-pkg.ts',
    "export function calc(s: string) { return 'shimmed:' + s }\nexport default { calc }\n",
  )
  write(
    'jex.compat.json',
    JSON.stringify({
      overrides: {
        'legacy-eval-pkg': './shims/legacy-eval-pkg.ts',
        'virtual-path-alias': 'node:path',
      },
    }),
  )
  return write(
    'compat-app.ts',
    [
      "import { calc } from 'legacy-eval-pkg'",
      "import p from 'virtual-path-alias'",
      "console.log(calc('42') + '|' + p.posix.join('a', 'b'))",
      '',
    ].join('\n'),
  )
}

export function stage16ModuleNpmTests({ tmp, add, pass, compare, checkCollections }: RunnerHooks) {
  stage16RejectTests(tmp)
  compare('examples/npm-module-44.ts', [])
  const npmApp = writeStage16NpmProject(join(tmp, 'stage16-npm'))
  for (const flags of [[], ['--no-arc']]) {
    checkCollections(npmApp, flags, [[], ['long']])
  }
  const compatApp = writeStage16CompatProject(join(tmp, 'stage16-compat'))
  for (const flags of [[], ['--no-arc']]) {
    add(async () => {
      const exe = join(tmp, `compat44-${flags.length ? 'noarc' : 'arc'}${win ? '.exe' : ''}`)
      await runOk(process.execPath, [
        cli,
        'build',
        compatApp,
        ...flags,
        '--memory-stats',
        '-o',
        exe,
      ])
      const res = await spawnAsync(exe, [], { timeout: 60000 })
      assert.equal(res.status, 0, res.stderr)
      assert.equal(res.stdout.trim(), 'shimmed:42|a/b')
      assert.match(res.stderr, /live_bytes=0 /)
      if (res.stderr.includes('JEX_COLLECTIONS')) {
        const m = /JEX_COLLECTIONS created=(\d+) destroyed=(\d+) peak_live=(\d+)/.exec(res.stderr)
        assert.ok(m && m[1] === m[2] && Number(m[3]) < 64, res.stderr)
      }
      pass(`jex.compat.json override ${flags.length ? '--no-arc' : 'arc'}`)
    })
  }
}
