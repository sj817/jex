import assert from 'node:assert/strict'
import { lower } from '../src/frontend.ts'
import type { RunnerHooks } from './runner.ts'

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
