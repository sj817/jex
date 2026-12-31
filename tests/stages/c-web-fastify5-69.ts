import assert from 'node:assert/strict'
import { cpSync, existsSync, mkdirSync, mkdtempSync, rmSync, symlinkSync } from 'node:fs'
import { join, resolve } from 'node:path'
import { cli, type RunnerHooks, spawnAsync, win } from '../runner/runner.ts'

function assertMemoryClean(output: string, label: string): void {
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

async function runChecked(exe: string, args: string[], label: string, cwd?: string) {
  const res = await spawnAsync(exe, args, { cwd, timeout: 60000 })
  assert.equal(res.status, 0, `${label} failed (${res.status}):\n${res.stdout}\n${res.stderr}`)
  return res
}

async function testWebFastify5FullStack(tmpDir: string): Promise<void> {
  const fastifyModules = resolve('.jex/cache/npm-bench-web-fastify5/node_modules')
  if (!existsSync(join(fastifyModules, 'fastify'))) {
    throw new Error(`missing cached fastify at ${fastifyModules}`)
  }
  const workDir = join(tmpDir, 'fst5-app')
  mkdirSync(workDir, { recursive: true })
  cpSync(resolve('tests/fixtures/web-fastify5-69'), workDir, { recursive: true })
  symlinkSync(fastifyModules, join(workDir, 'node_modules'), 'junction')

  const entry = join(workDir, 'main.ts')
  const outExe = join(tmpDir, win ? 'web-fastify5-69.exe' : 'web-fastify5-69')
  await runChecked(
    process.execPath,
    [cli, 'build', entry, '-o', outExe, '--memory-stats'],
    'build web-fastify5-69',
  )
  const [nodeRes, jexRes] = await Promise.all([
    runChecked(process.execPath, [entry], 'node web-fastify5-69', workDir),
    runChecked(outExe, [], 'run web-fastify5-69', workDir),
  ])
  assert.equal(jexRes.stdout, nodeRes.stdout)
  assertMemoryClean(`${jexRes.stdout}\n${jexRes.stderr}`, 'web-fastify5-69')
}

export function stage50WebFastify569Tests({ add, pass }: RunnerHooks): void {
  add(async () => {
    mkdirSync('.jex/tmp', { recursive: true })
    const tmpDir = resolve(mkdtempSync('.jex/tmp/s23-'))
    try {
      await testWebFastify5FullStack(tmpDir)
      pass('stage50 fastify@5.12.10 + node:sqlite fullstack parity & zero-leak')
    } finally {
      rmSync(tmpDir, { recursive: true, force: true, maxRetries: 5, retryDelay: 50 })
    }
  })
}
