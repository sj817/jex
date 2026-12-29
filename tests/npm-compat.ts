import assert from 'node:assert/strict'
import { lower } from '../src/frontend.ts'
import type { RunnerHooks } from './runner.ts'

function stage17RejectTests() {
  const noArcRejects: [string, RegExp][] = [
    ['const o = { a: 1 }; const v = (o.a = 2)', /property writes require ARC/],
    ['const o = { a: 1 }; const v = (o.a += 2)', /property writes require ARC/],
    ['const o = { a: null }; const v = (o.a ??= 2)', /property writes require ARC/],
    ['const v = (process.env.JEX_TEST_45 = "1")', /process\.env writes require ARC/],
    [
      'function f() { const g = () => late; const late = 1; return g() }',
      /shared mutable capture requires ARC/,
    ],
  ]
  for (const [code, pattern] of noArcRejects) {
    assert.throws(() => lower('noarc-45.ts', code, { noArc: true }), pattern)
  }

  const invalid = [
    'const x = 1; const y = (x = 2)',
    'const x = (process.unknownProp)',
    'const x = Number.UNKNOWN_45',
    'const s = "x"; s.stillMissing45()',
  ]
  for (const code of invalid) {
    assert.throws(() => lower('invalid-45.ts', code), /invalid-45\.ts:\d+:\d+/)
  }
}

export function stage17NpmIdiomsTests({ compare, checkCollections }: RunnerHooks) {
  stage17RejectTests()
  compare('examples/npm-idioms-45.ts')
  checkCollections('tests/fixtures/npm-idioms-45.ts', [], [[], ['long']])
  for (const flags of [[], ['--no-arc']]) {
    checkCollections('tests/fixtures/npm-idioms-45-noarc.ts', flags, [[], ['long']])
  }
}
