import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { cpSync, existsSync, mkdirSync, mkdtempSync, rmSync, symlinkSync } from 'node:fs'
import { join, resolve } from 'node:path'
import { cli, type RunnerHooks, runOk, spawnAsync, win } from '../runner/runner.ts'

function assertZeroLeak(stderr: string, label: string): void {
  assert.match(stderr, /live_bytes=0 /, `${label}: expected live_bytes=0\n${stderr}`)

  const col = /JEX_COLLECTIONS created=(\d+) destroyed=(\d+) /.exec(stderr)
  assert.ok(col && col[1] === col[2], `${label}: collection leak\n${stderr}`)
}

function linkHonoAndZod(root: string, workDir: string): boolean {
  const honoDir = join(root, '.jex', 'cache', 'npm-web', 'node_modules', 'hono')
  const zodDir = join(root, '.jex', 'cache', 'npm-bench', 'node_modules', 'zod')
  if (!existsSync(honoDir) || !existsSync(zodDir)) {
    return false
  }
  const nm = join(workDir, 'node_modules')
  mkdirSync(nm, { recursive: true })
  const linkType = win ? 'junction' : 'dir'
  symlinkSync(honoDir, join(nm, 'hono'), linkType)
  symlinkSync(zodDir, join(nm, 'zod'), linkType)
  return true
}

async function verifyExample67ZeroLeak(tmp: string, pass: (label: string) => void): Promise<void> {
  const dir = join(tmp, 'regex-hono-67-mem')
  mkdirSync(dir, { recursive: true })

  const exe = join(dir, `regex-67${win ? '.exe' : ''}`)
  await runOk(process.execPath, [
    cli,
    'build',
    'examples/c-regex-hono-67.ts',
    '--memory-stats',
    '-o',
    exe,
  ])
  const [expected, actual] = await Promise.all([
    runOk(process.execPath, ['examples/c-regex-hono-67.ts']),
    spawnAsync(exe, [], { timeout: 60000 }),
  ])
  assert.equal(actual.status, 0, actual.stderr)
  assert.equal(actual.stdout, expected)
  assertZeroLeak(actual.stderr, 'examples/c-regex-hono-67.ts')
  pass('examples/c-regex-hono-67.ts zero-leak memory & collections parity')
}

async function verifyHonoConduit67(root: string, pass: (label: string) => void): Promise<void> {
  const fixtureDir = join(root, 'tests', 'fixtures', 'hono-conduit-67')
  const tmpRoot = join(root, '.jex', 'tmp')
  mkdirSync(tmpRoot, { recursive: true })
  const workDir = mkdtempSync(join(tmpRoot, 'hono-conduit-67-'))
  try {
    cpSync(fixtureDir, workDir, { recursive: true })
    if (!linkHonoAndZod(root, workDir)) {
      pass('hono-conduit-67 skipped (cached hono/zod unavailable)')
      return
    }
    const entry = join(workDir, 'server.ts')
    const exe = join(workDir, `hono-conduit${win ? '.exe' : ''}`)
    await runOk(process.execPath, [cli, 'build', entry, '--memory-stats', '-o', exe])
    const nodeRes = spawnSync(process.execPath, [entry], {
      cwd: workDir,
      encoding: 'utf8',
      timeout: 60000,
    })
    assert.equal(nodeRes.status, 0, nodeRes.stderr)
    const nativeRes = spawnSync(exe, [], {
      cwd: workDir,
      encoding: 'utf8',
      timeout: 60000,
    })
    assert.equal(nativeRes.status, 0, nativeRes.stderr)
    assert.equal(nativeRes.stdout, nodeRes.stdout)
    assertZeroLeak(nativeRes.stderr, 'hono-conduit-67 full CRUD')
    pass('hono-conduit-67 15-module Hono+Zod+SQLite CRUD parity & zero-leak verified')
  } finally {
    rmSync(workDir, { recursive: true, force: true })
  }
}

export function stage37CRegexHono67Tests({
  tmp,
  add,
  pass,
  compare,
  checkCollections,
}: RunnerHooks): void {
  const root = resolve(import.meta.dirname, '../..')
  compare('examples/c-regex-hono-67.ts', [])
  checkCollections('tests/fixtures/c-regex-67-noarc.ts', ['--no-arc'], [[], ['long']])
  add(() => verifyExample67ZeroLeak(tmp, pass))
  add(() => verifyHonoConduit67(root, pass))
}
