import assert from 'node:assert/strict'
import { lower } from '../../src/compiler/frontend/frontend.ts'
import { type RunnerHooks, spawnAsync } from '../runner/runner.ts'
import {
  stage10Tier1Part1Tests,
  stage11Tier1Part2Tests,
  stage12SysIntlDnsTests,
  stage13SqliteBrotliTests,
  stage14RsaTlsHttp2Tests,
  stage15IpcTestProxyTests,
  stage16ModuleNpmTests,
} from '../stages/node-stdlib-stages.ts'
import {
  binaryZlibChildTests,
  constantsTlsTestTests,
  cryptoCliConsoleTests,
  runtimePruningAndExtraApiTests,
  streamNetTests,
  webCryptoAlsWsTests,
  webStreamsReadlineTests,
} from './node-stdlib.ts'
import {
  stage3ApiTests,
  stage4aApiTests,
  stage4b1LangTests,
  stage4b2GenTlaTests,
  stage5Es2025Tests,
  stage6IterReflectWebTests,
  stage7DeepNodeTests,
  stage8Es2025GlobalsTests,
  stage9NodeCompleteTests,
} from './node-stdlib-extra.ts'
import {
  stage17NpmIdiomsTests,
  stage18CircularAndCompatTests,
  stage19VarArgsCjsTests,
  stage20FnPropsProtoTests,
  stage21WebIdiomsTests,
  stage22RouteATests,
  stage23RouteBAndGreenTests,
  stage24Wave2GreenTests,
  stage25Wave3GreenTests,
  stage26Wave4GreenTests,
  stage27MultiVersionCompatTests,
} from './npm-compat.ts'

export function stdlibExtraTests(hooks: RunnerHooks) {
  const { compare, checkCollections, rejectCall } = hooks
  compare('examples/text-stats.ts', [], ['  bob:75.25, eva:99.95  '])
  for (const flags of [[], ['--no-arc']]) {
    checkCollections('tests/fixtures/stdlib-extra.ts', flags, [[], ['long']], async (binary) => {
      await rejectCall(binary, 'surrogate-cp', /isolated UTF-16 surrogate/)
      await rejectCall(binary, 'empty-rr', /empty reduce/)
    })
  }

  checkCollections(
    'tests/fixtures/array-extra-write.ts',
    ['--strict-acyclic'],
    [[], ['long']],
    async (arrWrite) => {
      for (const arg of ['unshift-cycle', 'splice-cycle', 'fill-cycle']) {
        await rejectCall(arrWrite, arg, /cyclic reference/)
      }
    },
  )
  for (const call of [
    'a.reverse()',
    'a.sort()',
    'a.shift()',
    'a.unshift(1)',
    'a.splice(0)',
    'a.fill(0)',
  ]) {
    assert.throws(
      () => lower('noarc-arr.ts', `const a = [1, 2]; ${call}`, { noArc: true }),
      /array mutation requires ARC/,
    )
  }

  for (const code of [
    'Number.unknown()',
    'String.unknown()',
    'Date.unknown()',
    'const x = Number.UNKNOWN',
    'const Number = {}; Number.isNaN(1)',
    'const String = {}; String.fromCharCode(65)',
    'const Date = {}; Date.now()',
  ]) {
    assert.throws(() => lower('invalid-std.ts', code), /invalid-std\.ts:\d+:\d+/)
  }

  compare('examples/schedule.ts', [], ['2025-12-31T20:00:00.000Z'])
  for (const flags of [[], ['--no-arc']]) {
    checkCollections('tests/fixtures/bitwise-date.ts', flags, [[], ['long']], async (binary) => {
      await rejectCall(binary, 'unbound', /date methods require direct calls/)
    })
  }

  checkCollections(
    'tests/fixtures/assign-date-write.ts',
    ['--strict-acyclic'],
    [[], ['long']],
    async (dateWrite) => {
      await rejectCall(dateWrite, 'assign-cycle', /cyclic reference/)
    },
  )
  for (const call of ['d.setTime(0)', 'd.setUTCFullYear(2025)', 'd.setHours(1)']) {
    assert.throws(
      () => lower('noarc-date.ts', `const d = new Date(0); ${call}`, { noArc: true }),
      /date mutation requires ARC/,
    )
  }

  assert.throws(
    () => lower('noarc-logic.ts', 'const o = { a: null }; o.a ??= 1', { noArc: true }),
    /property writes require ARC/,
  )
  regexTests(hooks)
  asyncTests(hooks)
  timersBufferTests(hooks)
  nodeBuiltinTests(hooks)
  urlCryptoTests(hooks)
  httpTests(hooks)
  eventsUtilTests(hooks)
  binaryZlibChildTests(hooks)
  streamNetTests(hooks)
  webStreamsReadlineTests(hooks)
  cryptoCliConsoleTests(hooks)
  webCryptoAlsWsTests(hooks)
  constantsTlsTestTests(hooks)
  runtimePruningAndExtraApiTests(hooks)
  stage3ApiTests(hooks)
  stage4aApiTests(hooks)
  stage4b1LangTests(hooks)
  stage4b2GenTlaTests(hooks)
  stage5Es2025Tests(hooks)
  stage6IterReflectWebTests(hooks)
  stage7DeepNodeTests(hooks)
  stage8Es2025GlobalsTests(hooks)
  stage9NodeCompleteTests(hooks)
  stage10Tier1Part1Tests(hooks)
  stage11Tier1Part2Tests(hooks)
  stage12SysIntlDnsTests(hooks)
  stage13SqliteBrotliTests(hooks)
  stage14RsaTlsHttp2Tests(hooks)
  stage15IpcTestProxyTests(hooks)
  stage16ModuleNpmTests(hooks)
  stage17NpmIdiomsTests(hooks)
  stage18CircularAndCompatTests(hooks)
  stage19VarArgsCjsTests(hooks)
  stage20FnPropsProtoTests(hooks)
  stage21WebIdiomsTests(hooks)
  stage22RouteATests(hooks)
  stage23RouteBAndGreenTests(hooks)
  stage24Wave2GreenTests(hooks)
  stage25Wave3GreenTests(hooks)
  stage26Wave4GreenTests(hooks)
  stage27MultiVersionCompatTests(hooks)
  perfPhase2Tests(hooks)
  perfPhase3Tests(hooks)
  perfPhase4Tests(hooks)
}

function perfPhase2Tests({ checkCollections }: RunnerHooks) {
  checkCollections('tests/fixtures/perf-phase2-55.ts', [], [[], ['long']])
  for (const flags of [[], ['--no-arc']]) {
    checkCollections('tests/fixtures/perf-phase2-55-noarc.ts', flags, [[], ['long']])
  }
}

function perfPhase3Tests({ checkCollections }: RunnerHooks) {
  checkCollections('tests/fixtures/perf-phase3-56.ts', [], [[], ['long']])
  for (const flags of [[], ['--no-arc']]) {
    checkCollections('tests/fixtures/perf-phase3-56-noarc.ts', flags, [[], ['long']])
  }
}

function perfPhase4Tests({ compare, checkCollections, rejectCall }: RunnerHooks) {
  compare('examples/unboxed-compat-57.ts')
  checkCollections(
    'tests/fixtures/perf-phase4-57.ts',
    ['--strict-acyclic'],
    [[], ['long']],
    async (bin) => {
      await rejectCall(bin, 'xray-obj', /cyclic reference: Object\.res -> Object\.req/)
      await rejectCall(bin, 'xray-self', /cyclic reference: Object\.self -> self/)
      await rejectCall(bin, 'xray-fn', /cyclic reference: Function\.back -> self/)
      await rejectCall(bin, 'xray-arr', /cyclic reference: Array\[0\] -> self/)
    },
  )
  for (const flags of [[], ['--no-arc']]) {
    checkCollections('tests/fixtures/perf-phase4-57-noarc.ts', flags, [[], ['long']])
  }
}

function regexTests({ compare, checkCollections, rejectCall, checkUncaught }: RunnerHooks) {
  compare(
    'examples/regex.ts',
    [],
    ['[2026-05-01] ERROR user=zoe ms=500; [2026-05-01] INFO user=max ms=10'],
  )
  for (const flags of [[], ['--no-arc']]) {
    checkCollections('tests/fixtures/regex.ts', flags, [[], ['long']], async (binary) => {
      await rejectCall(binary, 'unbound', /regexp methods require direct calls/)
      if (flags.includes('--no-arc')) {
        await rejectCall(binary, 'stateful', /stateful RegExp/)
      }

      await checkUncaught(binary, 'uncaught', /Uncaught SyntaxError:/)
    })
  }

  checkCollections('tests/fixtures/regex-write.ts', [], [[], ['long']])
  assert.throws(
    () => lower('noarc-re.ts', 'const r = /a/g; r.lastIndex = 1', { noArc: true }),
    /property writes require ARC/,
  )
  for (const code of ['const RegExp = {}; RegExp.unknown()']) {
    assert.throws(() => lower('invalid-re.ts', code), /invalid-re\.ts:\d+:\d+/)
  }
}

function asyncTests({ compare, checkCollections, rejectCall, checkUncaught }: RunnerHooks) {
  compare('examples/async.ts', [], ['Zoe'])
  checkCollections('tests/fixtures/promise.ts', [], [[], ['long']], async (binary) => {
    await rejectCall(binary, 'unbound', /promise methods require direct calls/)
    await checkUncaught(binary, 'uncaught-reject', /Uncaught Error: unhandled-boom/)
    await checkUncaught(binary, 'uncaught-async', /Uncaught Error: async-boom/)
    await checkUncaught(binary, 'uncaught-mt', /Uncaught Error: mt-boom/)
  })
  checkCollections('tests/fixtures/promise.ts', ['--strict-acyclic'], [[]], async (binary) => {
    await rejectCall(binary, 'self-await', /cyclic reference/)
  })
  for (const code of [
    'new Promise(() => {})',
    'Promise.resolve(1)',
    'queueMicrotask(() => {})',
    'async function f() {}',
    'const f = async () => 1',
    'class A { async f() {} }',
  ]) {
    assert.throws(
      () => lower('noarc-async.ts', code, { noArc: true }),
      /Promise and async require ARC/,
    )
  }

  for (const code of ['Promise()', 'Promise.unknown()', 'const Promise = {}; Promise.all([])']) {
    assert.throws(() => lower('invalid-async.ts', code), /invalid-async\.ts:\d+:\d+/)
  }
}

function timersBufferTests({ compare, checkCollections, rejectCall, checkUncaught }: RunnerHooks) {
  compare('examples/binary-timers.ts', [], ['Native Buffer 42'])
  for (const flags of [[], ['--no-arc']]) {
    checkCollections('tests/fixtures/buffer.ts', flags, [[], ['long']], async (binary) => {
      await rejectCall(binary, 'unbound', /buffer methods require direct calls/)
    })
  }

  checkCollections('tests/fixtures/buffer-timers-write.ts', [], [[], ['long']], async (writer) => {
    await checkUncaught(writer, 'uncaught-timer', /Uncaught Error: timer-boom/)
  })
  for (const code of [
    'setTimeout(() => {}, 1)',
    'setInterval(() => {}, 1)',
    'setImmediate(() => {})',
    'clearTimeout(1)',
  ]) {
    assert.throws(() => lower('noarc-timer.ts', code, { noArc: true }), /timers require ARC/)
  }

  for (const call of ['b.copy(b)', 'b.write("a")', 'b.writeUInt8(1, 0)']) {
    assert.throws(
      () => lower('noarc-buf.ts', `const b = Buffer.alloc(2); ${call}`, { noArc: true }),
      /buffer mutation requires ARC/,
    )
  }

  assert.throws(
    () => lower('noarc-buf-idx.ts', 'const b = Buffer.alloc(2); b[0] = 1', { noArc: true }),
    /property writes require ARC/,
  )
  for (const code of [
    'new Buffer(4)',
    'Buffer(4)',
    'Uint8Array(4)',
    'Buffer.unknown()',
    'Uint8Array.unknown()',
    'performance.unknown()',
    'const Buffer = {}; Buffer.alloc(1)',
  ]) {
    assert.throws(() => lower('invalid-buf.ts', code), /invalid-buf\.ts:\d+:\d+/)
  }
}

function nodeBuiltinTests({ compare, checkCollections }: RunnerHooks) {
  compare('examples/fs-tool.ts', [], ['cli'])
  for (const flags of [[], ['--no-arc']]) {
    checkCollections('tests/fixtures/node-std.ts', flags, [[], ['arg1', 'arg2'], ['long']])
  }

  checkCollections('tests/fixtures/node-async-fs.ts', [], [[], ['long']], async (binary) => {
    const exited = await spawnAsync(binary, ['exit42'], { timeout: 10000 })
    assert.equal(exited.status, 42, exited.stderr)
    assert.equal(exited.stdout, 'exiting\n')
  })
  for (const code of ["process.env.X = '1'", "process.env['X'] = '1'"]) {
    assert.throws(
      () => lower('noarc-env.ts', code, { noArc: true }),
      /process\.env writes require ARC/,
    )
  }

  for (const code of [
    "import { readFile } from 'node:fs/promises'; readFile('a')",
    "import fs from 'node:fs'; fs.promises.readFile('a')",
    "import { readFile } from 'node:fs/promises'; const fn = readFile",
  ]) {
    assert.throws(
      () => lower('noarc-fsp.ts', code, { noArc: true }),
      /Promise and async require ARC/,
    )
  }

  for (const code of [
    "import 'node:cluster'",
    "import { missing } from 'node:path'",
    "import { missing } from 'node:os'",
    "import { missing } from 'node:fs'",
    "import { missing } from 'node:fs/promises'",
    "import { missing } from 'node:process'",
    "import path from 'node:path'; path.unknown()",
    'process.unknown()',
    'process.stdout.unknown()',
    'const x = process.unknown',
    'const process = {}; process.cwd()',
  ]) {
    assert.throws(() => lower('invalid-node.ts', code), /invalid-node\.ts:\d+:\d+/)
  }
}

function urlCryptoTests({ compare, checkCollections, rejectCall }: RunnerHooks) {
  compare('examples/url-crypto.ts', [], ['token'])
  for (const flags of [[], ['--no-arc']]) {
    checkCollections('tests/fixtures/url-codec.ts', flags, [[], ['long']], async (binary) => {
      await rejectCall(binary, 'unbound-url', /URL methods require direct calls/)
      await rejectCall(binary, 'unbound-sp', /URLSearchParams methods require direct calls/)
      await rejectCall(binary, 'unbound-codec', /TextEncoder methods require direct calls/)
    })
  }

  checkCollections('tests/fixtures/url-crypto-write.ts', [], [[], ['long']], async (binary) => {
    await rejectCall(binary, 'unbound-crypto', /crypto methods require direct calls/)
  })

  const noArcRejects: [string, RegExp][] = [
    ["const u = new URL('https://a.com'); u.pathname = '/b'", /property writes require ARC/],
    [
      "const sp = new URLSearchParams(); sp.append('a', '1')",
      /URLSearchParams mutation requires ARC/,
    ],
    ["const sp = new URLSearchParams(); sp.set('a', '1')", /collection mutation requires ARC/],
    ["const sp = new URLSearchParams(); sp.delete('a')", /collection mutation requires ARC/],
    ['const sp = new URLSearchParams(); sp.sort()', /array mutation requires ARC/],
    [
      "new TextEncoder().encodeInto('a', new Uint8Array(2))",
      /TextEncoder\.encodeInto requires ARC/,
    ],
    [
      "import { createHash } from 'node:crypto'; createHash('sha256')",
      /stateful crypto Hash\/Hmac requires ARC/,
    ],
    [
      "import { createHmac } from 'node:crypto'; createHmac('sha256', 'k')",
      /stateful crypto Hash\/Hmac requires ARC/,
    ],
    [
      "import crypto from 'node:crypto'; const f = crypto.createHash",
      /stateful crypto Hash\/Hmac requires ARC/,
    ],
  ]
  for (const [code, pattern] of noArcRejects) {
    assert.throws(() => lower('noarc-url.ts', code, { noArc: true }), pattern)
  }

  for (const code of [
    "URL('https://a.com')",
    "URLSearchParams('a=1')",
    'TextEncoder()',
    'TextDecoder()',
    "URL.unknown('https://a.com')",
    "import { URL } from 'node:url'; URL('https://a.com')",
    "import { missing } from 'node:url'",
    "import { missing } from 'node:crypto'",
    "const URL = {}; URL.canParse('https://a.com')",
  ]) {
    assert.throws(() => lower('invalid-url.ts', code), /invalid-url\.ts:\d+:\d+/)
  }
}

function httpTests({ compare, checkCollections, rejectCall }: RunnerHooks) {
  compare('examples/http-demo.ts', [], ['Native'])
  for (const flags of [[], ['--no-arc']]) {
    checkCollections('tests/fixtures/http-headers.ts', flags, [[], ['long']], async (binary) => {
      await rejectCall(binary, 'unbound-headers', /Headers methods require direct calls/)
      await rejectCall(binary, 'unbound-req', /Request methods require direct calls/)
      await rejectCall(binary, 'unbound-res', /Response methods require direct calls/)
    })
  }
  checkCollections('tests/fixtures/http-loopback.ts', [], [[], ['long']])

  const noArcRejects: [string, RegExp][] = [
    ["fetch('https://example.com')", /fetch requires ARC/],
    ["new Response('hi').text()", /Promise and async require ARC/],
    ["new Request('https://example.com').json()", /Promise and async require ARC/],
    ["new Response('hi').bytes()", /Promise and async require ARC/],
    ["new Headers().append('x', '1')", /mutation requires ARC/],
    ["new Headers().set('x', '1')", /collection mutation requires ARC/],
    ["new Headers().delete('x')", /collection mutation requires ARC/],
    ["import http from 'node:http'; http.createServer()", /node:http requires ARC/],
    ["import { request } from 'node:http'; request('http://127.0.0.1/')", /node:http requires ARC/],
    ["import { get } from 'node:http'; get('http://127.0.0.1/')", /node:http requires ARC/],
  ]
  for (const [code, pattern] of noArcRejects) {
    assert.throws(() => lower('noarc-http.ts', code, { noArc: true }), pattern)
  }

  for (const code of [
    'Headers()',
    "Request('https://a.com')",
    "Response('ok')",
    'Response.unknown()',
    "import { missing } from 'node:http'",
    "const Response = {}; Response.redirect('https://a.com')",
  ]) {
    assert.throws(() => lower('invalid-http.ts', code), /invalid-http\.ts:\d+:\d+/)
  }
}

function eventsUtilTests({ compare, checkCollections }: RunnerHooks) {
  compare('examples/events-util.ts', [], ['Native'])
  for (const flags of [[], ['--no-arc']]) {
    checkCollections('tests/fixtures/node-util-globals.ts', flags, [[], ['long']])
  }
  checkCollections('tests/fixtures/events-abort.ts', [], [[], ['long'], ['ee-cycle']])

  const noArcRejects: [string, RegExp][] = [
    ["import EventEmitter from 'node:events'; new EventEmitter()", /EventEmitter requires ARC/],
    ["import { once } from 'node:events'; once(null, 'a')", /EventEmitter requires ARC/],
    ['new EventTarget()', /EventTarget requires ARC/],
    ['new AbortController()', /AbortController requires ARC/],
    ['AbortSignal.timeout(10)', /AbortSignal requires ARC/],
    ['AbortSignal.any([])', /AbortSignal requires ARC/],
    ['crypto.getRandomValues(new Uint8Array(4))', /crypto\.getRandomValues requires ARC/],
    ["import util from 'node:util'; util.promisify(() => {})", /util\.promisify requires ARC/],
    ["import util from 'node:util'; util.callbackify(() => {})", /util\.callbackify requires ARC/],
    ["import assert from 'node:assert'; assert.rejects(() => {})", /Promise and async require ARC/],
    ["new Event('a').preventDefault()", /event mutation requires ARC/],
  ]
  for (const [code, pattern] of noArcRejects) {
    assert.throws(() => lower('noarc-ev.ts', code, { noArc: true }), pattern)
  }
  for (const code of [
    'new EventEmitter()',
    "import EventEmitter from 'node:events'; EventEmitter()",
    "Event('a')",
    "CustomEvent('a')",
    'EventTarget()',
    'AbortController()',
    'AbortSignal()',
    'AbortSignal.unknown()',
    'crypto.unknown()',
    'console.unknown()',
    "import { missing } from 'node:events'",
    "import { missing } from 'node:assert'",
    "import { missing } from 'node:util'",
    "import { missing } from 'node:querystring'",
  ]) {
    assert.throws(() => lower('invalid-ev.ts', code), /invalid-ev\.ts:\d+:\d+/)
  }
}
