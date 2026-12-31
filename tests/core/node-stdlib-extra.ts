import assert from 'node:assert/strict'
import { join } from 'node:path'
import { lower } from '../../src/compiler/frontend/frontend.ts'
import { cli, type RunnerHooks, runOk, spawnAsync, win } from '../runner/runner.ts'

function stage3RejectTests() {
  const noArcRejects: [string, RegExp][] = [
    ["import fs from 'node:fs'; fs.readFile('a', () => {})", /callback fs APIs require ARC/],
    ["import fs from 'node:fs'; fs.writeFile('a', 'b', () => {})", /callback fs APIs require ARC/],
    ["import fs from 'node:fs'; fs.stat('a', () => {})", /callback fs APIs require ARC/],
    ["import fs from 'node:fs'; fs.open('a', 'r', () => {})", /callback fs APIs require ARC/],
    ["import fs from 'node:fs'; fs.cp('a', 'b', () => {})", /callback fs APIs require ARC/],
    [
      "import { exec } from 'node:child_process'; exec('echo hi', () => {})",
      /child_process\.exec requires ARC/,
    ],
    [
      "import { execFile } from 'node:child_process'; execFile('cmd', [], () => {})",
      /child_process\.execFile requires ARC/,
    ],
    ["import zlib from 'node:zlib'; zlib.gzip('a', () => {})", /callback zlib APIs require ARC/],
    [
      "import zlib from 'node:zlib'; zlib.zstdCompress('a', () => {})",
      /callback zlib APIs require ARC/,
    ],
    [
      "import crypto from 'node:crypto'; crypto.pbkdf2('p', 's', 1, 8, 'sha256', () => {})",
      /node:crypto async requires ARC/,
    ],
    [
      "import crypto from 'node:crypto'; crypto.scrypt('p', 's', 8, () => {})",
      /node:crypto async requires ARC/,
    ],
    [
      "import crypto from 'node:crypto'; crypto.hkdf('sha256', 'k', 's', 'i', 8, () => {})",
      /node:crypto async requires ARC/,
    ],
    [
      "import crypto from 'node:crypto'; crypto.randomFill(Buffer.alloc(4), () => {})",
      /node:crypto async requires ARC/,
    ],
    [
      "import crypto from 'node:crypto'; crypto.generateKey('aes', { length: 128 }, () => {})",
      /node:crypto async requires ARC/,
    ],
    [
      "import crypto from 'node:crypto'; crypto.generateKeyPair('ed25519', () => {})",
      /node:crypto async requires ARC/,
    ],
    [
      "import crypto from 'node:crypto'; crypto.generatePrime(32, () => {})",
      /node:crypto async requires ARC/,
    ],
    [
      "import crypto from 'node:crypto'; crypto.checkPrime(17n, () => {})",
      /node:crypto async requires ARC/,
    ],
    [
      "import crypto from 'node:crypto'; crypto.createECDH('prime256v1')",
      /crypto ECDH requires ARC/,
    ],
    [
      "import crypto from 'node:crypto'; crypto.getDiffieHellman('modp1')",
      /crypto DiffieHellman requires ARC/,
    ],
    [
      "import crypto from 'node:crypto'; crypto.createDiffieHellman(64)",
      /crypto DiffieHellman requires ARC/,
    ],
    [
      'crypto.subtle.wrapKey("raw", null, null, { name: "AES-GCM" })',
      /WebCrypto subtle requires ARC/,
    ],
    [
      'crypto.subtle.unwrapKey("raw", null, null, { name: "AES-GCM" }, { name: "AES-GCM" }, true, [])',
      /WebCrypto subtle requires ARC/,
    ],
  ]

  for (const [code, pattern] of noArcRejects) {
    assert.throws(() => lower('noarc-29.ts', code, { noArc: true }), pattern)
  }

  const invalid = [
    "import crypto from 'node:crypto'; crypto.X509Certificate('pem')",
    "import { X509Certificate } from 'node:crypto'; X509Certificate('pem')",
    "import crypto from 'node:crypto'; crypto.ECDH.unknown()",
    "import crypto from 'node:crypto'; crypto.KeyObject.unknown()",
  ]
  for (const code of invalid) {
    assert.throws(() => lower('invalid-29.ts', code), /invalid-29\.ts:\d+:\d+/)
  }
}

export function stage3ApiTests({ compare, checkCollections }: RunnerHooks) {
  stage3RejectTests()
  compare('examples/async-fs-crypto-zstd.ts')
  checkCollections('tests/fixtures/async-fs-cp-zlib-29.ts', [], [[], ['long']])
  checkCollections('tests/fixtures/crypto-29.ts', [], [[], ['long']])
  for (const flags of [[], ['--no-arc']]) {
    checkCollections('tests/fixtures/crypto-zlib-29-noarc.ts', flags, [[]])
  }
}

function stage4aRejectTests() {
  const noArcRejects: [string, RegExp][] = [
    ["new BroadcastChannel('a')", /BroadcastChannel requires ARC/],
    [
      "import { BroadcastChannel } from 'node:worker_threads'; new BroadcastChannel('a')",
      /BroadcastChannel requires ARC/,
    ],
    ["process.on('exit', () => {})", /process events require ARC/],
    ["process.once('beforeExit', () => {})", /process events require ARC/],
    ["import proc from 'node:process'; proc.on('exit', () => {})", /process events require ARC/],
    ["import stream from 'node:stream'; stream.compose()", /node:stream requires ARC/],
    [
      "import stream from 'node:stream'; stream.addAbortSignal(null, null)",
      /node:stream requires ARC/,
    ],
    [
      "import dns from 'node:dns'; dns.lookupService('127.0.0.1', 80, () => {})",
      /node:dns requires ARC/,
    ],
    [
      "import dns from 'node:dns/promises'; dns.lookupService('127.0.0.1', 80)",
      /node:dns requires ARC/,
    ],
    ["import { mock } from 'node:test'; mock.fn()", /node:test requires ARC/],
    ["import { mock } from 'node:test'; mock.method({}, 'a')", /node:test requires ARC/],
    [
      "import { BlockList } from 'node:net'; const bl = new BlockList(); bl.addAddress('127.0.0.1')",
      /stream and network methods require ARC/,
    ],
    [
      "import { BlockList } from 'node:net'; const bl = new BlockList(); bl.addSubnet('10.0.0.0', 8)",
      /stream and network methods require ARC/,
    ],
  ]
  for (const [code, pattern] of noArcRejects) {
    assert.throws(() => lower('noarc-30.ts', code, { noArc: true }), pattern)
  }

  const invalid = [
    "BroadcastChannel('a')",
    "import { BlockList } from 'node:net'; BlockList()",
    "import { SocketAddress } from 'node:net'; SocketAddress()",
    "import { BlockList } from 'node:net'; BlockList.unknown()",
    "import { SocketAddress } from 'node:net'; SocketAddress.unknown()",
    "import { mock } from 'node:test'; mock.unknown()",
  ]
  for (const code of invalid) {
    assert.throws(() => lower('invalid-30.ts', code), /invalid-30\.ts:\d+:\d+/)
  }
}

export function stage4aApiTests({ tmp, add, pass, compare, checkCollections }: RunnerHooks) {
  stage4aRejectTests()
  compare('examples/web-net-stream-mock.ts')
  checkCollections('tests/fixtures/node-api-30.ts', [], [[], ['long']])
  for (const flags of [[], ['--no-arc']]) {
    checkCollections('tests/fixtures/node-api-30-noarc.ts', flags, [[]])
  }

  add(async () => {
    const file = 'tests/fixtures/node-test-mock-30.ts'
    const exe = join(tmp, `node-test-mock-30${win ? '.exe' : ''}`)
    await runOk(process.execPath, [cli, 'build', file, '--memory-stats', '-o', exe])
    const [nodeRes, jexRes] = await Promise.all([
      spawnAsync(process.execPath, [file], { timeout: 120000 }),
      spawnAsync(exe, [], { timeout: 120000 }),
    ])
    assert.equal(nodeRes.status, 0, nodeRes.stderr)
    assert.equal(jexRes.status, 0, jexRes.stderr)
    const traceLine = (s: string) => s.split(/\r?\n/).find((l) => l.startsWith('TRACE:'))
    assert.equal(traceLine(jexRes.stdout), traceLine(nodeRes.stdout))
    assert.match(jexRes.stdout, /# tests 2\b/)
    assert.match(jexRes.stdout, /# pass 2\b/)
    assert.match(jexRes.stdout, /# fail 0\b/)
    const stats = /JEX_COLLECTIONS created=(\d+) destroyed=(\d+) peak_live=(\d+)/.exec(
      jexRes.stderr,
    )
    assert.ok(stats && stats[1] === stats[2] && Number(stats[3]) < 64, jexRes.stderr)
    assert.match(jexRes.stderr, /live_bytes=0 /)
    pass(`node:test t.mock ${stats[0]}`)
  })
}

function stage4b1RejectTests() {
  const noArcRejects: [string, RegExp][] = [
    ['const o: any = { a: 1 }; delete o.a', /property writes require ARC/],
    ['const o: any = { a: 1 }; delete o?.a', /property writes require ARC/],
    ['class A { #x = 1; setV(v: number) { this.#x = v } }', /property writes require ARC/],
    ['class A { #x = 1; inc() { this.#x++ } }', /property writes require ARC/],
    ['class A { #x = 1; add(n: number) { this.#x += n } }', /property writes require ARC/],
  ]
  for (const [code, pattern] of noArcRejects) {
    assert.throws(() => lower('noarc-31.ts', code, { noArc: true }), pattern)
  }

  const invalid = [
    'class A { #x = 1 }; const a = new A(); a.#x',
    'class A { m() { return this.#missing } }',
    'class A { #x = 1; #x = 2 }',
    'class A { static { return 1 } }',
    'const x = 1; delete x',
    'class A { #x = 1; m() { delete this.#x } }',
    'const o = { get a() { return 1 }, get a() { return 2 } }',
    'class A { get x() { return 1 } x = 2 }',
    'class A { async get x() { return 1 } }',
  ]
  for (const code of invalid) {
    assert.throws(() => lower('invalid-31.ts', code), /invalid-31\.ts:\d+:\d+/)
  }
}

export function stage4b1LangTests({ compare, checkCollections }: RunnerHooks) {
  stage4b1RejectTests()
  compare('examples/lang-modern-31.ts')
  checkCollections('tests/fixtures/lang-modern-31.ts', [], [[], ['long']])
  for (const flags of [[], ['--no-arc']]) {
    checkCollections('tests/fixtures/lang-modern-31-noarc.ts', flags, [[]])
  }
}

function stage4b2RejectTests() {
  const noArcRejects: [string, RegExp][] = [
    ['await 1', /Promise and async require ARC/],
    ['function* g() { yield 1 }', /generators require ARC/],
    ['const g = function*() { yield 1 }', /generators require ARC/],
    ['async function* g() { yield 1 }', /Promise and async require ARC/],
    ['class A { *iter() { yield 1 } }', /generators require ARC/],
    ['const g: any = {}; g.return(1)', /stream and network methods require ARC/],
  ]
  for (const [code, pattern] of noArcRejects) {
    assert.throws(() => lower('noarc-32.ts', code, { noArc: true }), pattern)
  }

  const invalid = [
    'yield 1',
    'function f() { yield 1 }',
    'async function f() { yield 1 }',
    'function* g() { await 1 }',
    'function* g() { for await (const x of []) {} }',
    'function f() { for await (const x of []) {} }',
    'class A { *constructor() {} }',
  ]
  for (const code of invalid) {
    assert.throws(() => lower('invalid-32.ts', code), /invalid-32\.ts:\d+:\d+/)
  }
}

export function stage4b2GenTlaTests({ compare, checkCollections }: RunnerHooks) {
  stage4b2RejectTests()
  compare('examples/generators-tla-32.ts')
  checkCollections('tests/fixtures/generators-for-await-32.ts', [], [[], ['long']])
  checkCollections('tests/fixtures/tla-32/index.ts', [], [[]])
}

function stage5RejectTests() {
  const noArcRejects: [string, RegExp][] = [
    ['Promise.try(() => 1)', /Promise and async require ARC/],
    ['const ab = new ArrayBuffer(4); ab.transfer()', /ArrayBuffer\.transfer requires ARC/],
    ['Object.defineProperties({}, { a: { value: 1 } })', /Object\.defineProperties requires ARC/],
    ['import { setInterval } from "node:timers/promises"; setInterval(1)', /timers require ARC/],
    [
      'import { EventEmitter, on } from "node:events"; on(new EventEmitter(), "x")',
      /EventEmitter requires ARC/,
    ],
    ['{ await using x = null }', /Promise and async require ARC/],
  ]
  for (const [code, pattern] of noArcRejects) {
    assert.throws(() => lower('noarc-33.ts', code, { noArc: true }), pattern)
  }

  const invalid = [
    'break missing',
    'continue missing',
    'outer: { continue outer }',
    'outer: outer: while (false) {}',
    'function f() { await using x = null }',
    'function* g() { await using x = null }',
    'Error.unknown()',
    'async function f() { outer: { continue outer } }',
  ]
  for (const code of invalid) {
    assert.throws(() => lower('invalid-33.ts', code), /invalid-33\.ts:\d+:\d+/)
  }
}

export function stage5Es2025Tests({ compare, checkCollections }: RunnerHooks) {
  stage5RejectTests()
  compare('examples/es2025-control-33.ts')
  checkCollections('tests/fixtures/es2025-control-33.ts', [], [[], ['long']])

  for (const flags of [[], ['--no-arc']]) {
    checkCollections('tests/fixtures/es2025-noarc-33.ts', flags, [[], ['long']])
  }
}

function stage6RejectTests() {
  const noArcRejects: [string, RegExp][] = [
    ['new DisposableStack()', /DisposableStack requires ARC/],
    ['new AsyncDisposableStack()', /AsyncDisposableStack requires ARC/],
    ['Iterator.from([1, 2])', /Iterator helpers require ARC/],
    ['new Map().keys().take(1)', /Iterator helpers require ARC/],
    ['Reflect.set({}, "a", 1)', /Reflect\.set requires ARC/],
    ['Reflect.deleteProperty({ a: 1 }, "a")', /Reflect\.deleteProperty requires ARC/],
    ['new TextEncoderStream()', /Web Streams require ARC/],
    ['new TextDecoderStream()', /Web Streams require ARC/],
  ]
  for (const [code, pattern] of noArcRejects) {
    assert.throws(() => lower('noarc-34.ts', code, { noArc: true }), pattern)
  }

  const invalid = [
    'Reflect.unknown()',
    'Iterator.unknown()',
    'const x = navigator.unknown',
    'DisposableStack()',
    'AsyncDisposableStack()',
    'MessageEvent("m")',
    'CloseEvent("c")',
    'ByteLengthQueuingStrategy({ highWaterMark: 1 })',
  ]
  for (const code of invalid) {
    assert.throws(() => lower('invalid-34.ts', code), /invalid-34\.ts:\d+:\d+/)
  }
}

export function stage6IterReflectWebTests({ compare, checkCollections }: RunnerHooks) {
  stage6RejectTests()
  compare('examples/iter-reflect-web-34.ts')
  checkCollections('tests/fixtures/iter-reflect-web-34.ts', [], [[], ['long']])
  for (const flags of [[], ['--no-arc']]) {
    checkCollections('tests/fixtures/iter-reflect-noarc-34.ts', flags, [[], ['long']])
  }
}

function stage7RejectTests() {
  const noArcRejects: [string, RegExp][] = [
    ['new PerformanceObserver(() => {})', /PerformanceObserver requires ARC/],
    ['import { watch } from "node:fs"; watch(".")', /fs\.watch requires ARC/],
    ['import { watch } from "node:fs/promises"; watch(".")', /fs\.promises\.watch requires ARC/],
    [
      'import { Readable } from "node:stream"; Readable.toWeb(Readable.from([]))',
      /node:stream requires ARC/,
    ],
    [
      'import { aborted } from "node:util"; aborted(AbortSignal.abort(), {})',
      /util\.aborted requires ARC/,
    ],
    [
      'import { tracingChannel } from "node:diagnostics_channel"; tracingChannel("x")',
      /node:diagnostics_channel requires ARC/,
    ],
  ]
  for (const [code, pattern] of noArcRejects) {
    assert.throws(() => lower('noarc-35.ts', code, { noArc: true }), pattern)
  }

  const invalid = ['URLPattern("https://a.test")', 'PerformanceObserver(() => {})']
  for (const code of invalid) {
    assert.throws(() => lower('invalid-35.ts', code), /invalid-35\.ts:\d+:\d+/)
  }
}

export function stage7DeepNodeTests({ compare, checkCollections }: RunnerHooks) {
  stage7RejectTests()
  compare('examples/node-deep-35.ts')
  checkCollections('tests/fixtures/node-deep-35.ts', [], [[], ['long']])
  for (const flags of [[], ['--no-arc']]) {
    checkCollections('tests/fixtures/node-deep-noarc-35.ts', flags, [[], ['long']])
  }
}

function stage8RejectTests() {
  const noArcRejects: [string, RegExp][] = [
    ['Array.fromAsync([1, 2])', /Array\.fromAsync requires ARC/],
    ['const a = [1, 2]; a.copyWithin(0, 1)', /array mutation requires ARC/],
    [
      'const ab = new ArrayBuffer(4, { maxByteLength: 8 }); ab.resize(6)',
      /ArrayBuffer\.transfer requires ARC/,
    ],
    [
      'const dv = new DataView(new ArrayBuffer(4)); dv.setFloat16(0, 1)',
      /buffer mutation requires ARC/,
    ],
    ['const ta = new Float16Array(4); ta.copyWithin(0, 2)', /array mutation requires ARC/],
  ]
  for (const [code, pattern] of noArcRejects) {
    assert.throws(() => lower('noarc-36.ts', code, { noArc: true }), pattern)
  }

  const invalid = ['Float16Array(4)', 'const x = new.target']
  for (const code of invalid) {
    assert.throws(() => lower('invalid-36.ts', code), /invalid-36\.ts:\d+:\d+/)
  }
}

export function stage8Es2025GlobalsTests({ compare, checkCollections }: RunnerHooks) {
  stage8RejectTests()
  compare('examples/es2025-globals-36.ts')
  checkCollections('tests/fixtures/es2025-globals-36.ts', [], [[], ['long']])
  for (const flags of [[], ['--no-arc']]) {
    checkCollections('tests/fixtures/es2025-noarc-36.ts', flags, [[], ['long']])
  }
}

function stage9RejectTests() {
  const noArcRejects: [string, RegExp][] = [
    [
      'import { readvSync } from "node:fs"; readvSync(3, [Buffer.alloc(2)])',
      /fs\.readvSync requires ARC/,
    ],
    ['import { openAsBlob } from "node:fs"; openAsBlob("x")', /fs\.openAsBlob requires ARC/],
    ['import { watchFile } from "node:fs"; watchFile("x", () => {})', /fs\.watchFile requires ARC/],
    [
      'import { mkdtempDisposable } from "node:fs/promises"; mkdtempDisposable("p")',
      /fs\.promises\.mkdtempDisposable requires ARC/,
    ],
    [
      'import { argon2 } from "node:crypto"; argon2("argon2id", {}, () => {})',
      /node:crypto async requires ARC/,
    ],
    [
      'import { createZstdCompress } from "node:zlib"; createZstdCompress()',
      /node:stream requires ARC/,
    ],
    ['import { Duplex } from "node:stream"; Duplex.from("hi")', /node:stream requires ARC/],
    ['import { Resolver } from "node:dns"; new Resolver()', /node:dns requires ARC/],
    [
      'import { AsyncLocalStorage } from "node:async_hooks"; AsyncLocalStorage.snapshot()',
      /node:async_hooks requires ARC/,
    ],
    ['delete process.env.TMP_DEL', /property writes require ARC/],
  ]
  for (const [code, pattern] of noArcRejects) {
    assert.throws(() => lower('noarc-37.ts', code, { noArc: true }), pattern)
  }

  const invalid = [
    'import { AssertionError } from "node:assert"; AssertionError({})',
    'import { Resolver } from "node:dns"; Resolver()',
    'process.memoryUsage.unknown()',
  ]
  for (const code of invalid) {
    assert.throws(() => lower('invalid-37.ts', code), /invalid-37\.ts:\d+:\d+/)
  }
}

export function stage9NodeCompleteTests({ compare, checkCollections }: RunnerHooks) {
  stage9RejectTests()
  compare('examples/node-complete-37.ts')
  checkCollections('tests/fixtures/node-complete-37.ts', [], [[], ['long']])
  for (const flags of [[], ['--no-arc']]) {
    checkCollections('tests/fixtures/node-complete-noarc-37.ts', flags, [[], ['long']])
  }
}
