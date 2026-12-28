import assert from 'node:assert/strict'
import { lower } from '../src/frontend.ts'
import type { RunnerHooks } from './runner.ts'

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
