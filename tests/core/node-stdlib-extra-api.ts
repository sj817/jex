import assert from 'node:assert/strict'
import { readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { lower } from '../../src/compiler/frontend/frontend.ts'
import { cli, type RunnerHooks, runOk, spawnAsync, win } from '../runner/runner.ts'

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
