import assert from 'node:assert/strict'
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
}
