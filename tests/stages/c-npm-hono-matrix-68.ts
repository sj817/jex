import assert from 'node:assert/strict'
import {
  cpSync,
  existsSync,
  mkdirSync,
  mkdtempSync,
  rmSync,
  symlinkSync,
  writeFileSync,
} from 'node:fs'
import { join, resolve } from 'node:path'
import { cli, type RunnerHooks, spawnAsync, win } from '../runner/runner.ts'

function assertMemoryClean(output: string, label: string) {
  const mem = output.match(/live_bytes=(\d+)/)
  assert.ok(mem, `${label}: missing JEX_MEMORY live_bytes in output: ${output}`)
  assert.equal(Number(mem[1]), 0, `${label}: expected live_bytes=0, got ${mem[1]}`)

  const col = output.match(/JEX_COLLECTIONS\s+created=(\d+)\s+destroyed=(\d+)/)
  assert.ok(col, `${label}: missing JEX_COLLECTIONS in output: ${output}`)
  assert.equal(
    Number(col[1]),
    Number(col[2]),
    `${label}: expected created == destroyed, got ${col[1]} != ${col[2]}`,
  )
}

async function runChecked(exe: string, args: string[], label: string) {
  const res = await spawnAsync(exe, args)
  assert.equal(res.status, 0, `${label} failed (${res.status}):\n${res.stdout}\n${res.stderr}`)
  return res
}

async function testTypedArrayProtoCall(tmpDir: string) {
  const entry = join(tmpDir, 'ta-proto-call.ts')
  const outExe = join(tmpDir, win ? 'ta-proto-call.exe' : 'ta-proto-call')
  writeFileSync(
    entry,
    [
      'const u8 = new Uint8Array([1, 2, 3, 4, 5])',
      'const mapped = Array.prototype.map.call(u8, (x: number) => x * 2)',
      'const seen: number[] = []',
      'Array.prototype.forEach.call(u8, (x: number) => seen.push(x))',
      'const allPos = Array.prototype.every.call(u8, (x: number) => x > 0)',
      'const hasFour = Array.prototype.some.call(u8, (x: number) => x === 4)',
      'const evens = Array.prototype.filter.call(u8, (x: number) => x % 2 === 0)',
      'const sum = Array.prototype.reduce.call(u8, (acc: number, x: number) => acc + x, 0)',
      'const joined = Array.prototype.join.call(u8, "-")',
      'const idx = Array.prototype.indexOf.call(u8, 3)',
      'const found = Array.prototype.find.call(u8, (x: number) => x > 3)',
      'const foundIdx = Array.prototype.findIndex.call(u8, (x: number) => x > 3)',
      'const inc = Array.prototype.includes.call(u8, 5)',
      'console.log(JSON.stringify({ mapped, seen, allPos, hasFour, evens, sum, joined, idx, found, foundIdx, inc }))',
      '',
    ].join('\n'),
  )
  await runChecked(
    process.execPath,
    [cli, 'build', entry, '-o', outExe, '--no-builtin-compat', '--memory-stats'],
    'build ta-proto-call',
  )
  const jexRes = await runChecked(outExe, [], 'run ta-proto-call')
  const nodeRes = await runChecked(process.execPath, [entry], 'node ta-proto-call')
  assert.equal(jexRes.stdout, nodeRes.stdout)
  assertMemoryClean(`${jexRes.stdout}\n${jexRes.stderr}`, 'ta-proto-call')
}

async function testHono10MiddlewareGateway(tmpDir: string) {
  const honoModules = resolve('.jex/cache/npm-web/node_modules')
  if (!existsSync(join(honoModules, 'hono'))) {
    throw new Error(`missing cached hono at ${honoModules}`)
  }
  const gwDir = join(tmpDir, 'gw')
  mkdirSync(gwDir, { recursive: true })
  cpSync(resolve('tests/fixtures/npm-matrix-68'), gwDir, { recursive: true })
  symlinkSync(honoModules, join(gwDir, 'node_modules'), 'junction')

  const entry = join(gwDir, 'main.ts')
  const outExe = join(tmpDir, win ? 'hono-matrix-68.exe' : 'hono-matrix-68')
  await runChecked(
    process.execPath,
    [cli, 'build', entry, '-o', outExe, '--no-builtin-compat', '--memory-stats'],
    'build hono-matrix-68',
  )
  const jexRes = await runChecked(outExe, [], 'run hono-matrix-68')
  const nodeRes = await runChecked(process.execPath, [entry], 'node hono-matrix-68')
  assert.equal(jexRes.stdout, nodeRes.stdout)
  assertMemoryClean(`${jexRes.stdout}\n${jexRes.stderr}`, 'hono-matrix-68')
}

export function stage42HonoMatrix68Tests({ add, pass }: RunnerHooks) {
  add(async () => {
    mkdirSync('.jex/tmp', { recursive: true })
    const tmpDir = mkdtempSync('.jex/tmp/w2-mw-')
    try {
      await testTypedArrayProtoCall(tmpDir)
      pass('stage42 typed-array proto call')
      await testHono10MiddlewareGateway(tmpDir)
      pass('stage42 hono 10-middleware matrix 68')
    } finally {
      rmSync(tmpDir, { recursive: true, force: true })
    }
  })
}
