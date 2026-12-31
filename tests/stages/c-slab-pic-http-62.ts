import assert from 'node:assert/strict'
import { mkdirSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { lower } from '../../src/compiler/frontend/frontend.ts'
import { cli, type RunnerHooks, runOk, spawnAsync, win } from '../runner/runner.ts'

async function verifyNoThrowAnalysis(tmp: string, pass: (label: string) => void) {
  const dir = join(tmp, 'nothrow-62')
  mkdirSync(dir, { recursive: true })

  const file = join(dir, 'app.ts')
  writeFileSync(
    file,
    `function pureLeaf(x: number): number {
  let sum = x
  for (let i = 0; i < 3; i++) sum += i
  return sum * 2 + 1
}
function pureCaller(y: number): number {
  let acc = 0
  for (let i = 0; i < 2; i++) acc += pureLeaf(y + i)
  return acc + 3
}
function mayThrow(flag: boolean): number {
  if (flag) throw new Error('boom')
  return pureCaller(4)
}
let out = 0
try {
  out = mayThrow(true)
} catch {
  out = pureCaller(5)
}
console.log(out)
`,
  )
  const ir = lower(file)

  const noThrowNames = ir.nativeMeta.noThrowFns
    .map((id) => ir.fnMeta[id]?.[0] ?? '')
    .filter(Boolean)
  assert.ok(noThrowNames.includes('pureLeaf'), `expected pureLeaf in ${noThrowNames.join(',')}`)
  assert.ok(noThrowNames.includes('pureCaller'), `expected pureCaller in ${noThrowNames.join(',')}`)
  assert.ok(!noThrowNames.includes('mayThrow'), `unexpected mayThrow in ${noThrowNames.join(',')}`)
  pass('noThrowFns sound fixed-point analysis & CallStack stripping eligibility')
}

async function verifyExampleMemoryZeroLeak(tmp: string, pass: (label: string) => void) {
  const dir = join(tmp, 'slab-pic-http-mem-62')
  mkdirSync(dir, { recursive: true })
  const exe = join(dir, `example-62${win ? '.exe' : ''}`)
  await runOk(process.execPath, [
    cli,
    'build',
    'examples/c-slab-pic-http-62.ts',
    '--memory-stats',
    '-o',
    exe,
  ])

  const [expected, actual] = await Promise.all([
    runOk(process.execPath, ['examples/c-slab-pic-http-62.ts']),
    spawnAsync(exe, [], { timeout: 60000 }),
  ])
  assert.equal(actual.status, 0, actual.stderr)
  assert.equal(actual.stdout, expected)
  assert.match(actual.stderr, /live_bytes=0 /)
  const col = /JEX_COLLECTIONS created=(\d+) destroyed=(\d+) /.exec(actual.stderr)
  assert.ok(col && col[1] === col[2], actual.stderr)
  pass('examples/c-slab-pic-http-62.ts zero-leak memory & collections parity')
}

export function stage32CSlabPicHttp62Tests({
  tmp,
  add,
  pass,
  compare,
  checkCollections,
}: RunnerHooks) {
  compare('examples/c-slab-pic-http-62.ts', [])
  checkCollections('tests/fixtures/c-slab-pic-62.ts', [], [[], ['long']])
  for (const flags of [[], ['--no-arc']]) {
    checkCollections('tests/fixtures/c-slab-pic-62-noarc.ts', flags, [[], ['long']])
  }
  add(() => verifyNoThrowAnalysis(tmp, pass))
  add(() => verifyExampleMemoryZeroLeak(tmp, pass))
}
