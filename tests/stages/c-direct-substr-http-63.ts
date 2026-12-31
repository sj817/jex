import assert from 'node:assert/strict'
import { mkdirSync, readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { cli, type RunnerHooks, runOk, spawnAsync, win } from '../runner/runner.ts'

async function verifyDirectAbiEmission(tmp: string, pass: (label: string) => void) {
  const dir = join(tmp, 'direct-abi-63')
  mkdirSync(dir, { recursive: true })

  const src = join(dir, 'app.ts')
  const zig = join(dir, 'out.zig')
  writeFileSync(
    src,
    `function add3(a: number, b: number, c: number): number {
  let acc = a + b + c
  if (a > 0) acc += a * 2
  if (b > 0) acc += b * 3
  if (c > 0) acc += c * 4
  return acc > 100 ? add3(a - 1, b - 1, c - 1) : acc
}
function join2(a: string, b: string): string {
  let out = a + ':' + b
  if (a.length > 1) out = out + '!'
  if (b.length > 1) out = out + '?'
  return out.length > 40 ? join2(a.slice(1), b) : out
}
console.log(add3(1, 2, 3), add3(4, 5, 6), join2('jex', '63'))
`,
  )
  await runOk(process.execPath, [cli, 'emit-zig', src, '-o', zig])

  const emitted = readFileSync(zig, 'utf8')
  assert.match(emitted, /fn jex_direct_\d+\(/)
  pass('direct C register-argument ABI jex_direct_<id> emission verified')
}

async function verifyExampleMemoryZeroLeak(tmp: string, pass: (label: string) => void) {
  const dir = join(tmp, 'direct-substr-http-mem-63')
  mkdirSync(dir, { recursive: true })
  const exe = join(dir, `example-63${win ? '.exe' : ''}`)
  await runOk(process.execPath, [
    cli,
    'build',
    'examples/c-direct-substr-http-63.ts',
    '--memory-stats',
    '-o',
    exe,
  ])

  const [expected, actual] = await Promise.all([
    runOk(process.execPath, ['examples/c-direct-substr-http-63.ts']),
    spawnAsync(exe, [], { timeout: 60000 }),
  ])
  assert.equal(actual.status, 0, actual.stderr)
  assert.equal(actual.stdout, expected)
  assert.match(actual.stderr, /live_bytes=0 /)
  const col = /JEX_COLLECTIONS created=(\d+) destroyed=(\d+) /.exec(actual.stderr)
  assert.ok(col && col[1] === col[2], actual.stderr)
  pass('examples/c-direct-substr-http-63.ts zero-leak memory & collections parity')
}

export function stage33CDirectSubstrHttp63Tests({
  tmp,
  add,
  pass,
  compare,
  checkCollections,
  rejectCall,
}: RunnerHooks) {
  compare('examples/c-direct-substr-http-63.ts', [])
  checkCollections('tests/fixtures/c-direct-substr-63.ts', [], [[], ['long']], async (binary) => {
    await rejectCall(binary, 'surrogate', /isolated UTF-16 surrogate/)
  })
  for (const flags of [[], ['--no-arc']]) {
    checkCollections(
      'tests/fixtures/c-direct-substr-63-noarc.ts',
      flags,
      [[], ['long']],
      async (binary) => {
        await rejectCall(binary, 'surrogate', /isolated UTF-16 surrogate/)
      },
    )
  }
  add(() => verifyDirectAbiEmission(tmp, pass))
  add(() => verifyExampleMemoryZeroLeak(tmp, pass))
}
