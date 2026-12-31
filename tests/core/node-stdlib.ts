import assert from 'node:assert/strict'
import { readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { lower } from '../../src/compiler/frontend/frontend.ts'
import { cli, type RunnerHooks, runOk, spawnAsync, win } from '../runner/runner.ts'

export function binaryZlibChildTests({ compare, checkCollections, rejectCall }: RunnerHooks) {
  compare('examples/zlib-process.ts', [], ['Native'])
  for (const flags of [[], ['--no-arc']]) {
    checkCollections('tests/fixtures/binary-zlib.ts', flags, [[], ['long']], async (binary) => {
      await rejectCall(binary, 'unbound-ab', /ArrayBuffer methods require direct calls/)
      await rejectCall(binary, 'unbound-dv', /DataView methods require direct calls/)
      await rejectCall(binary, 'unbound-blob', /Blob methods require direct calls/)
    })
  }
  checkCollections('tests/fixtures/child-timers.ts', [], [[], ['long']])

  const noArcRejects: [string, RegExp][] = [
    [
      'const dv = new DataView(new ArrayBuffer(8)); dv.setInt32(0, 1)',
      /buffer mutation requires ARC/,
    ],
    ['const a = new Int32Array(2); a[0] = 1', /property writes require ARC/],
    ['const a = new Int32Array(2); a.fill(1)', /array mutation requires ARC/],
    ['const a = new Int32Array(2); a.set([1])', /collection mutation requires ARC/],
    ['new Blob(["a"]).text()', /Promise and async require ARC/],
    ['new Blob(["a"]).arrayBuffer()', /Promise and async require ARC/],
    ['new Response("a").blob()', /Promise and async require ARC/],
    ['new Response("a").arrayBuffer()', /Promise and async require ARC/],
    [
      "import { StringDecoder } from 'node:string_decoder'; new StringDecoder()",
      /StringDecoder requires ARC/,
    ],
    [
      "import { spawn } from 'node:child_process'; spawn('cmd', [])",
      /child_process\.spawn requires ARC/,
    ],
    ["import { setTimeout } from 'node:timers/promises'; setTimeout(1)", /timers require ARC/],
    ["import { setTimeout } from 'node:timers'; setTimeout(() => {}, 1)", /timers require ARC/],
  ]
  for (const [code, pattern] of noArcRejects) {
    assert.throws(() => lower('noarc-bin.ts', code, { noArc: true }), pattern)
  }

  const invalid = [
    'ArrayBuffer(8)',
    'DataView(new ArrayBuffer(8))',
    'Int32Array(4)',
    'Float64Array(4)',
    'Blob(["a"])',
    'File(["a"], "a.txt")',
    "import { StringDecoder } from 'node:string_decoder'; StringDecoder()",
    'new StringDecoder()',
    'ArrayBuffer.unknown()',
    'Int32Array.unknown()',
    "import { missing } from 'node:zlib'",
    "import { missing } from 'node:buffer'",
    "import { missing } from 'node:string_decoder'",
    "import { missing } from 'node:child_process'",
    "import { missing } from 'node:timers'",
    "import { missing } from 'node:timers/promises'",
    "import { missing } from 'node:perf_hooks'",
  ]
  for (const code of invalid) {
    assert.throws(() => lower('invalid-bin.ts', code), /invalid-bin\.ts:\d+:\d+/)
  }
}

export function streamNetTests({ compare, checkCollections }: RunnerHooks) {
  compare('examples/net-stream.ts', [], ['Native'])
  for (const flags of [[], ['--no-arc']]) {
    checkCollections('tests/fixtures/net-ip.ts', flags, [[], ['long']])
  }
  checkCollections('tests/fixtures/stream-net.ts', [], [[], ['long']])

  const noArcRejects: [string, RegExp][] = [
    ["import { Readable } from 'node:stream'; new Readable()", /node:stream requires ARC/],
    ["import { Writable } from 'node:stream'; new Writable()", /node:stream requires ARC/],
    ["import { Transform } from 'node:stream'; new Transform()", /node:stream requires ARC/],
    ["import { PassThrough } from 'node:stream'; new PassThrough()", /node:stream requires ARC/],
    ["import { Readable } from 'node:stream'; Readable.from([])", /node:stream requires ARC/],
    ["import { pipeline } from 'node:stream/promises'; pipeline()", /node:stream requires ARC/],
    ["import net from 'node:net'; net.createServer()", /node:net requires ARC/],
    ["import net from 'node:net'; net.connect(80)", /node:net requires ARC/],
    ["import { Socket } from 'node:net'; new Socket()", /node:net requires ARC/],
    ["import dgram from 'node:dgram'; dgram.createSocket('udp4')", /node:dgram requires ARC/],
    ["import dns from 'node:dns'; dns.lookup('localhost', () => {})", /node:dns requires ARC/],
    ["import { lookup } from 'node:dns/promises'; lookup('localhost')", /node:dns requires ARC/],
  ]
  for (const [code, pattern] of noArcRejects) {
    assert.throws(() => lower('noarc-net.ts', code, { noArc: true }), pattern)
  }

  const invalid = [
    "import { Readable } from 'node:stream'; Readable()",
    "import { Writable } from 'node:stream'; Writable()",
    "import { Transform } from 'node:stream'; Transform()",
    "import { Server } from 'node:net'; Server()",
    "import { Socket } from 'node:net'; Socket()",
    "import { missing } from 'node:stream'",
    "import { missing } from 'node:stream/promises'",
    "import { missing } from 'node:net'",
    "import { missing } from 'node:dgram'",
    "import { missing } from 'node:dns'",
    "import { missing } from 'node:dns/promises'",
  ]
  for (const code of invalid) {
    assert.throws(() => lower('invalid-net.ts', code), /invalid-net\.ts:\d+:\d+/)
  }
}

export function webStreamsReadlineTests({ compare, checkCollections }: RunnerHooks) {
  compare('examples/web-streams.ts', [], ['Native'])
  for (const flags of [[], ['--no-arc']]) {
    checkCollections('tests/fixtures/module-form.ts', flags, [[], ['long']])
  }
  checkCollections('tests/fixtures/web-streams-io.ts', [], [[], ['long']])

  const noArcRejects: [string, RegExp][] = [
    ["import fs from 'node:fs'; fs.createReadStream('a')", /node:stream requires ARC/],
    ["import fs from 'node:fs'; fs.createWriteStream('a')", /node:stream requires ARC/],
    ["import zlib from 'node:zlib'; zlib.createGzip()", /node:stream requires ARC/],
    ["import zlib from 'node:zlib'; zlib.createGunzip()", /node:stream requires ARC/],
    [
      "import readline from 'node:readline'; readline.createInterface({})",
      /node:readline requires ARC/,
    ],
    [
      "import rl from 'node:readline/promises'; rl.createInterface({})",
      /node:readline requires ARC/,
    ],
    ['new ReadableStream()', /Web Streams require ARC/],
    ['new WritableStream()', /Web Streams require ARC/],
    ['new TransformStream()', /Web Streams require ARC/],
    ["new Blob(['a']).stream()", /stream and network methods require ARC/],
    ["new Response('a').formData()", /stream and network methods require ARC/],
    ["new FormData().append('a', '1')", /URLSearchParams mutation requires ARC/],
    ["import https from 'node:https'; https.get('https://example.com')", /node:https requires ARC/],
  ]
  for (const [code, pattern] of noArcRejects) {
    assert.throws(() => lower('noarc-ws.ts', code, { noArc: true }), pattern)
  }

  const invalid = [
    'FormData()',
    'ReadableStream()',
    'WritableStream()',
    'TransformStream()',
    "import { missing } from 'node:readline'",
    "import { missing } from 'node:readline/promises'",
    "import { missing } from 'node:stream/web'",
    "import { missing } from 'node:https'",
    "import { missing } from 'node:module'",
  ]
  for (const code of invalid) {
    assert.throws(() => lower('invalid-ws.ts', code), /invalid-ws\.ts:\d+:\d+/)
  }
}

export function cryptoCliConsoleTests({ compare, checkCollections }: RunnerHooks) {
  compare('examples/crypto-cli.ts', [], ['Native'])
  for (const flags of [[], ['--no-arc']]) {
    checkCollections('tests/fixtures/kdf-cli-puny.ts', flags, [[], ['long']])
  }
  checkCollections('tests/fixtures/cipher-compress-console.ts', [], [[], ['long']])

  const noArcRejects: [string, RegExp][] = [
    [
      "import crypto from 'node:crypto'; crypto.createCipheriv('aes-128-cbc', '0123456789abcdef', '0123456789abcdef')",
      /node:crypto Cipher requires ARC/,
    ],
    [
      "import crypto from 'node:crypto'; crypto.createDecipheriv('aes-128-cbc', '0123456789abcdef', '0123456789abcdef')",
      /node:crypto Cipher requires ARC/,
    ],
    ["new CompressionStream('gzip')", /Web Streams require ARC/],
    ["new DecompressionStream('gzip')", /Web Streams require ARC/],
    ["import { Console } from 'node:console'; new Console(null)", /node:console requires ARC/],
    ['process.nextTick(() => {})', /process\.nextTick requires ARC/],
    ["import proc from 'node:process'; proc.nextTick(() => {})", /process\.nextTick requires ARC/],
    ['const x: any = {}; x.final()', /stream and network methods require ARC/],
    ['const x: any = {}; x.getAuthTag()', /stream and network methods require ARC/],
  ]
  for (const [code, pattern] of noArcRejects) {
    assert.throws(() => lower('noarc-cc.ts', code, { noArc: true }), pattern)
  }

  const invalid = [
    "CompressionStream('gzip')",
    "DecompressionStream('gzip')",
    "import { Console } from 'node:console'; Console(null)",
    "import { missing } from 'node:tty'",
    "import { missing } from 'node:console'",
    "import { missing } from 'node:punycode'",
    "import { missing } from 'node:crypto'",
  ]
  for (const code of invalid) {
    assert.throws(() => lower('invalid-cc.ts', code), /invalid-cc\.ts:\d+:\d+/)
  }
}

export function webCryptoAlsWsTests({ compare, checkCollections }: RunnerHooks) {
  compare('examples/webcrypto-als.ts', [], ['Native'])
  for (const flags of [[], ['--no-arc']]) {
    checkCollections('tests/fixtures/asym-paths.ts', flags, [[], ['long']])
  }
  checkCollections('tests/fixtures/subtle-als-ws.ts', [], [[], ['long']])

  const noArcRejects: [string, RegExp][] = [
    ["crypto.subtle.digest('SHA-256', new Uint8Array(1))", /WebCrypto subtle requires ARC/],
    [
      "import { webcrypto } from 'node:crypto'; webcrypto.subtle.digest('SHA-256', new Uint8Array(1))",
      /WebCrypto subtle requires ARC/,
    ],
    ["import c from 'node:stream/consumers'; c.text(null)", /node:stream\/consumers requires ARC/],
    [
      "import dc from 'node:diagnostics_channel'; dc.channel('a')",
      /node:diagnostics_channel requires ARC/,
    ],
    [
      "import { AsyncLocalStorage } from 'node:async_hooks'; new AsyncLocalStorage()",
      /node:async_hooks requires ARC/,
    ],
    ["new WebSocket('ws://127.0.0.1:8080')", /WebSocket requires ARC/],
    ['const x: any = {}; x.subscribe(() => {})', /stream and network methods require ARC/],
    ['const x: any = {}; x.getStore()', /stream and network methods require ARC/],
  ]
  for (const [code, pattern] of noArcRejects) {
    assert.throws(() => lower('noarc-wc.ts', code, { noArc: true }), pattern)
  }

  const invalid = [
    "WebSocket('ws://127.0.0.1:8080')",
    'CryptoKey()',
    'WebSocket.UNKNOWN',
    'crypto.subtle.unknown()',
    "import { AsyncLocalStorage } from 'node:async_hooks'; AsyncLocalStorage()",
    "import { missing } from 'node:stream/consumers'",
    "import { missing } from 'node:diagnostics_channel'",
    "import { missing } from 'node:async_hooks'",
    "import { missing } from 'node:path/posix'",
    "import { missing } from 'node:path/win32'",
    "import { missing } from 'node:util/types'",
  ]
  for (const code of invalid) {
    assert.throws(() => lower('invalid-wc.ts', code), /invalid-wc\.ts:\d+:\d+/)
  }
}

export function constantsTlsTestTests({ tmp, add, pass, compare, checkCollections }: RunnerHooks) {
  compare('examples/tls-test-channel.ts', [], ['Native'])
  for (const flags of [[], ['--no-arc']]) {
    checkCollections('tests/fixtures/constants-ec-dom.ts', flags, [[], ['long']])
  }
  checkCollections('tests/fixtures/tls-channel-test.ts', [], [[], ['long']])

  add(async () => {
    const file = 'tests/fixtures/node-test-runner.ts'
    const exe = join(tmp, `node-test-runner${win ? '.exe' : ''}`)
    await runOk(process.execPath, [cli, 'build', file, '--memory-stats', '-o', exe])
    const [nodePass, jexPass] = await Promise.all([
      spawnAsync(process.execPath, [file, 'pass'], { timeout: 120000 }),
      spawnAsync(exe, ['pass'], { timeout: 120000 }),
    ])
    assert.equal(nodePass.status, 0, nodePass.stderr)
    assert.equal(jexPass.status, 0, jexPass.stderr)
    const traceLine = (s: string) => s.split(/\r?\n/).find((l) => l.startsWith('TRACE:'))
    assert.equal(traceLine(jexPass.stdout), traceLine(nodePass.stdout))
    assert.match(jexPass.stdout, /# tests 6\b/)
    assert.match(jexPass.stdout, /# pass 3\b/)
    assert.match(jexPass.stdout, /# fail 0\b/)
    assert.match(jexPass.stdout, /# skipped 2\b/)
    assert.match(jexPass.stdout, /# todo 1\b/)
    const passStats = /JEX_COLLECTIONS created=(\d+) destroyed=(\d+) peak_live=(\d+)/.exec(
      jexPass.stderr,
    )
    assert.ok(passStats && passStats[1] === passStats[2] && Number(passStats[3]) < 64)
    assert.match(jexPass.stderr, /live_bytes=0 /)
    pass(`node:test pass ${passStats[0]}`)

    const [nodeFail, jexFail] = await Promise.all([
      spawnAsync(process.execPath, [file, 'fail'], { timeout: 120000 }),
      spawnAsync(exe, ['fail'], { timeout: 120000 }),
    ])
    assert.equal(nodeFail.status, 1, nodeFail.stderr)
    assert.equal(jexFail.status, 1, jexFail.stderr)
    assert.equal(traceLine(jexFail.stdout), traceLine(nodeFail.stdout))
    assert.match(jexFail.stdout, /AFTER_FAIL:ran/)
    assert.match(jexFail.stdout, /not ok - expected failure/)
    assert.match(jexFail.stdout, /# fail 1\b/)
    const failStats = /JEX_COLLECTIONS created=(\d+) destroyed=(\d+) peak_live=(\d+)/.exec(
      jexFail.stderr,
    )
    assert.ok(failStats && failStats[1] === failStats[2] && Number(failStats[3]) < 64)
    assert.match(jexFail.stderr, /live_bytes=0 /)
    pass(`node:test fail ${failStats[0]}`)
  })

  const noArcRejects: [string, RegExp][] = [
    ['new MessageChannel()', /MessageChannel requires ARC/],
    [
      "import { MessageChannel } from 'node:worker_threads'; new MessageChannel()",
      /MessageChannel requires ARC/,
    ],
    ["import tls from 'node:tls'; tls.connect(443)", /node:tls requires ARC/],
    ["import test from 'node:test'; test('a', () => {})", /node:test requires ARC/],
    ["import { describe } from 'node:test'; describe('a', () => {})", /node:test requires ARC/],
    ["import { before } from 'node:test'; before(() => {})", /node:test requires ARC/],
    ["import { after } from 'node:test'; after(() => {})", /node:test requires ARC/],
    ["import { beforeEach } from 'node:test'; beforeEach(() => {})", /node:test requires ARC/],
    ["import { afterEach } from 'node:test'; afterEach(() => {})", /node:test requires ARC/],
    ['const x: any = {}; x.postMessage(1)', /stream and network methods require ARC/],
    ['const x: any = {}; x.getProtocol()', /stream and network methods require ARC/],
    ["const x: any = {}; x.diagnostic('a')", /stream and network methods require ARC/],
  ]
  for (const [code, pattern] of noArcRejects) {
    assert.throws(() => lower('noarc-ct.ts', code, { noArc: true }), pattern)
  }

  const invalid = [
    "DOMException('a')",
    'MessageChannel()',
    'MessagePort()',
    "import 'test'",
    "import { missing } from 'node:constants'",
    "import { missing } from 'node:worker_threads'",
    "import { missing } from 'node:tls'",
    "import { missing } from 'node:test'",
    "import { test } from 'node:test'; test.unknown()",
    "import { describe } from 'node:test'; describe.unknown()",
  ]
  for (const code of invalid) {
    assert.throws(() => lower('invalid-ct.ts', code), /invalid-ct\.ts:\d+:\d+/)
  }
}

function extraApiRejectTests() {
  const noArcRejects: [string, RegExp][] = [
    [
      "import crypto from 'node:crypto'; crypto.randomFillSync(Buffer.alloc(4))",
      /crypto\.randomFillSync requires ARC/,
    ],
    [
      "import crypto from 'node:crypto'; crypto.createSign('SHA256')",
      /crypto Sign\/Verify requires ARC/,
    ],
    [
      "import crypto from 'node:crypto'; crypto.createVerify('SHA256')",
      /crypto Sign\/Verify requires ARC/,
    ],
    [
      "import util from 'node:util'; util.deprecate(() => {}, 'old')",
      /util\.deprecate requires ARC/,
    ],
    [
      "import events from 'node:events'; events.addAbortListener(AbortSignal.abort(), () => {})",
      /events\.addAbortListener requires ARC/,
    ],
    ["import fsp from 'node:fs/promises'; fsp.lstat('a')", /Promise and async require ARC/],
    ["import fsp from 'node:fs/promises'; fsp.mkdtemp('a')", /Promise and async require ARC/],
    ["import fsp from 'node:fs/promises'; fsp.symlink('a', 'b')", /Promise and async require ARC/],
    ["import fsp from 'node:fs/promises'; fsp.readlink('a')", /Promise and async require ARC/],
    ["import fsp from 'node:fs/promises'; fsp.truncate('a', 0)", /Promise and async require ARC/],
    ["import fsp from 'node:fs/promises'; fsp.chmod('a', 0)", /Promise and async require ARC/],
    ["import fsp from 'node:fs/promises'; fsp.utimes('a', 0, 0)", /Promise and async require ARC/],
    ['new WeakMap()', /WeakMap requires ARC/],
    ['new WeakSet()', /WeakSet requires ARC/],
    ["Object.defineProperty({}, 'a', { value: 1 })", /Object\.defineProperty requires ARC/],
    ["import fs from 'node:fs'; fs.opendirSync('.')", /fs\.opendirSync requires ARC/],
    ["import fs from 'node:fs'; fs.readSync(3, Buffer.alloc(4))", /fs\.readSync requires ARC/],
    ["import fsp from 'node:fs/promises'; fsp.open('a')", /Promise and async require ARC/],
    ["import fsp from 'node:fs/promises'; fsp.opendir('a')", /Promise and async require ARC/],
    ["import fsp from 'node:fs/promises'; fsp.cp('a', 'b')", /Promise and async require ARC/],
    ["import fsp from 'node:fs/promises'; fsp.link('a', 'b')", /Promise and async require ARC/],
    ["import fsp from 'node:fs/promises'; fsp.statfs('a')", /Promise and async require ARC/],
    ['Buffer.alloc(4).swap16()', /buffer mutation requires ARC/],
    ['Buffer.alloc(8).writeBigInt64BE(1n, 0)', /buffer mutation requires ARC/],
    ['new DataView(new ArrayBuffer(8)).setBigInt64(0, 1n)', /buffer mutation requires ARC/],
    ['new BigInt64Array(2).fill(1n)', /array mutation requires ARC/],
  ]
  for (const [code, pattern] of noArcRejects) {
    assert.throws(() => lower('noarc-extra.ts', code, { noArc: true }), pattern)
  }

  const invalid = [
    'performance.unknown()',
    "import { missing } from 'node:os'",
    "import { missing } from 'node:fs/promises'",
    "import { missing } from 'node:url'",
    "import { missing } from 'node:path'",
    "import { missing } from 'node:perf_hooks'",
    "import { missing } from 'node:v8'",
    'new BigInt(1)',
    'new Symbol()',
    'BigInt.unknown()',
    'Symbol.unknown()',
    'Symbol.unknownProp',
    'process.unknownProp',
    'process.unknownMethod()',
  ]
  for (const code of invalid) {
    assert.throws(() => lower('invalid-extra.ts', code), /invalid-extra\.ts:\d+:\d+/)
  }
}

export function runtimePruningAndExtraApiTests({
  tmp,
  add,
  pass,
  compare,
  checkCollections,
}: RunnerHooks) {
  compare('examples/native-api-extra.ts', [], ['Native'])
  checkCollections('tests/fixtures/node-api-extra.ts', [], [[], ['long']])
  for (const flags of [[], ['--no-arc']]) {
    checkCollections('tests/fixtures/node-api-extra-noarc.ts', flags, [[], ['long']])
  }

  add(async () => {
    const fibZig = join(tmp, 'prune-fib.zig')
    const fsZig = join(tmp, 'prune-fs.zig')
    await runOk(process.execPath, [cli, 'emit-zig', 'examples/fib.ts', '-o', fibZig])
    await runOk(process.execPath, [cli, 'emit-zig', 'examples/fs-tool.ts', '-o', fsZig])
    const fibText = readFileSync(fibZig, 'utf8')
    const fsText = readFileSync(fsZig, 'utf8')
    assert.ok(fibText.split('\n').length < 6000, 'fib.zig should stay compact after pruning')
    assert.match(fibText, /const feat = struct \{/)
    assert.match(fibText, /const tls = false;/)
    assert.match(fibText, /const weak = false;/)
    assert.match(fibText, /const bigint = false;/)
    assert.match(fibText, /const symbol = false;/)
    assert.match(fibText, /const v8 = false;/)
    assert.match(fibText, /const fetch = false;/)
    assert.match(fibText, /const zlib = false;/)
    assert.doesNotMatch(fibText, /const TlsStream = struct/)
    assert.doesNotMatch(fibText, /std\.http\.Client/)
    assert.doesNotMatch(fibText, /std\.crypto\.tls\.Client/)
    assert.doesNotMatch(fibText, /std\.compress\.flate/)
    assert.match(fibText, /const FetchBuiltin = struct \{\};/)
    assert.match(fibText, /const NodeZlib = struct \{\};/)
    assert.match(fibText, /const WebSocketBuiltin = struct \{\};/)
    assert.match(fsText, /const fs_os = true;/)
    assert.match(fsText, /const NodeFs = struct \{\r?\n/)
    assert.doesNotMatch(fsText, /const TlsStream = struct/)
    assert.doesNotMatch(fsText, /std\.http\.Client/)
    pass('runtime pruning emit-zig verification')
  })

  extraApiRejectTests()

  compare('examples/core-fs-extra.ts')
  compare('examples/bigint-symbol-v8.ts')
  checkCollections('tests/fixtures/core-globals-27.ts', [], [[], ['long']])
  for (const flags of [[], ['--no-arc']]) {
    checkCollections('tests/fixtures/core-globals-27-noarc.ts', flags, [[]])
  }
  checkCollections('tests/fixtures/fs-fd-high-27.ts', [], [[], ['long']])
  checkCollections('tests/fixtures/bigint-symbol-28.ts', [], [[], ['long']])
  for (const flags of [[], ['--no-arc']]) {
    checkCollections('tests/fixtures/bigint-symbol-28-noarc.ts', flags, [[]])
  }
  add(async () => {
    const exitFile = join(tmp, 'exitcode.ts')
    writeFileSync(exitFile, 'process.exitCode = 7\nconsole.log("exiting", process.exitCode)\n')
    const exe = join(tmp, `exitcode${win ? '.exe' : ''}`)
    await runOk(process.execPath, [cli, 'build', exitFile, '-o', exe, '--memory-stats'])
    const res = await spawnAsync(exe, [])
    assert.equal(res.status, 7, `expected exit code 7, got ${res.status}: ${res.stderr}`)
    assert.equal(res.stdout, 'exiting 7\n')
    pass('process.exitCode native exit status 7')
  })
}
