import assert from 'node:assert/strict'
import { writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { lower } from '../src/frontend.ts'
import { cli, type RunnerHooks, runOk, spawnAsync, win } from './runner.ts'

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
