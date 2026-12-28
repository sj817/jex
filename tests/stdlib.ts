import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { lower } from '../src/frontend.ts'

export type StdlibHooks = {
  compare: (file: string, ...inputs: string[][]) => void
  checkCollections: (file: string, flags: string[], inputs: string[][]) => string
  rejectCall: (binary: string, arg: string, reason: RegExp) => void
}

export function stdlibExtraTests({ compare, checkCollections, rejectCall }: StdlibHooks) {
  compare('examples/text-stats.ts', [], ['  bob:75.25, eva:99.95  '])
  for (const flags of [[], ['--no-arc']]) {
    const binary = checkCollections('tests/fixtures/stdlib-extra.ts', flags, [[], ['long']])
    rejectCall(binary, 'surrogate-cp', /isolated UTF-16 surrogate/)
    rejectCall(binary, 'empty-rr', /empty reduce/)
  }
  const arrWrite = checkCollections('tests/fixtures/array-extra-write.ts', [], [[], ['long']])
  for (const arg of ['unshift-cycle', 'splice-cycle', 'fill-cycle']) {
    rejectCall(arrWrite, arg, /cyclic reference/)
  }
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
    'Date()',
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
    const binary = checkCollections('tests/fixtures/bitwise-date.ts', flags, [[], ['long']])
    rejectCall(binary, 'unbound', /date methods require direct calls/)
  }
  const dateWrite = checkCollections('tests/fixtures/assign-date-write.ts', [], [[], ['long']])
  rejectCall(dateWrite, 'assign-cycle', /cyclic reference/)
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
  regexTests({ compare, checkCollections, rejectCall })
}

function regexTests({ compare, checkCollections, rejectCall }: StdlibHooks) {
  compare(
    'examples/regex.ts',
    [],
    ['[2026-05-01] ERROR user=zoe ms=500; [2026-05-01] INFO user=max ms=10'],
  )
  for (const flags of [[], ['--no-arc']]) {
    const binary = checkCollections('tests/fixtures/regex.ts', flags, [[], ['long']])
    rejectCall(binary, 'unbound', /regexp methods require direct calls/)
    rejectCall(binary, 'flag-d', /unsupported RegExp flag/)
    rejectCall(binary, 'lookbehind', /lookbehind and named capture groups/)
    if (flags.includes('--no-arc')) rejectCall(binary, 'stateful', /stateful RegExp/)
    const uncaught = spawnSync(binary, ['uncaught'], {
      encoding: 'utf8',
      windowsHide: true,
      timeout: 10000,
    })
    assert.equal(uncaught.status, 1, uncaught.stderr)
    assert.match(uncaught.stderr, /Uncaught SyntaxError:/)
    assert.match(uncaught.stderr, /live_bytes=0 /)
    assert.match(uncaught.stderr, /JEX_COLLECTIONS created=(\d+) destroyed=\1 /)
  }
  checkCollections('tests/fixtures/regex-write.ts', [], [[], ['long']])
  assert.throws(
    () => lower('noarc-re.ts', 'const r = /a/g; r.lastIndex = 1', { noArc: true }),
    /property writes require ARC/,
  )
  for (const code of ['const r = /a/d', 'const r = /a/v', 'const RegExp = {}; RegExp.unknown()']) {
    assert.throws(() => lower('invalid-re.ts', code), /invalid-re\.ts:\d+:\d+/)
  }
  asyncTests({ compare, checkCollections, rejectCall })
}

function asyncTests({ compare, checkCollections, rejectCall }: StdlibHooks) {
  compare('examples/async.ts', [], ['Zoe'])
  const binary = checkCollections('tests/fixtures/promise.ts', [], [[], ['long']])
  rejectCall(binary, 'unbound', /promise methods require direct calls/)
  rejectCall(binary, 'self-await', /cyclic reference/)
  for (const [arg, pattern] of [
    ['uncaught-reject', /Uncaught Error: unhandled-boom/],
    ['uncaught-async', /Uncaught Error: async-boom/],
    ['uncaught-mt', /Uncaught Error: mt-boom/],
  ] as const) {
    const p = spawnSync(binary, [arg], { encoding: 'utf8', windowsHide: true, timeout: 10000 })
    assert.equal(p.status, 1, p.stderr)
    assert.match(p.stderr, pattern)
    assert.match(p.stderr, /live_bytes=0 /)
    assert.match(p.stderr, /JEX_COLLECTIONS created=(\d+) destroyed=\1 /)
  }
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
  for (const code of [
    'Promise()',
    'Promise.unknown()',
    'const Promise = {}; Promise.all([])',
    'async function* g() {}',
  ]) {
    assert.throws(() => lower('invalid-async.ts', code), /invalid-async\.ts:\d+:\d+/)
  }
  timersBufferTests({ compare, checkCollections, rejectCall })
}

function timersBufferTests({ compare, checkCollections, rejectCall }: StdlibHooks) {
  compare('examples/binary-timers.ts', [], ['Native Buffer 42'])
  for (const flags of [[], ['--no-arc']]) {
    const binary = checkCollections('tests/fixtures/buffer.ts', flags, [[], ['long']])
    rejectCall(binary, 'unbound', /buffer methods require direct calls/)
  }
  const writer = checkCollections('tests/fixtures/buffer-timers-write.ts', [], [[], ['long']])
  const uncaught = spawnSync(writer, ['uncaught-timer'], {
    encoding: 'utf8',
    windowsHide: true,
    timeout: 10000,
  })
  assert.equal(uncaught.status, 1, uncaught.stderr)
  assert.match(uncaught.stderr, /Uncaught Error: timer-boom/)
  assert.match(uncaught.stderr, /live_bytes=0 /)
  assert.match(uncaught.stderr, /JEX_COLLECTIONS created=(\d+) destroyed=\1 /)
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
