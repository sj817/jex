import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { cpSync, existsSync, mkdirSync, mkdtempSync, rmSync, symlinkSync } from 'node:fs'
import { join, resolve } from 'node:path'
import { cli, type RunnerHooks, runOk, win } from './runner.ts'

function assertZeroLeak(stderr: string, label: string): void {
  assert.match(stderr, /live_bytes=0 /, `${label}: expected live_bytes=0\n${stderr}`)
  const mem = /JEX_MEMORY mode=arc allocated=(\d+) freed=(\d+) live_bytes=(\d+)/.exec(stderr)
  assert.ok(
    mem && mem[1] === mem[2] && mem[3] === '0',
    `${label}: memory leak (allocated != freed or live_bytes != 0)\n${stderr}`,
  )
  const col = /JEX_COLLECTIONS created=(\d+) destroyed=(\d+) /.exec(stderr)
  assert.ok(col && col[1] === col[2], `${label}: collection leak\n${stderr}`)
}

function linkPackages(root: string, workDir: string, names: string[]): boolean {
  const cacheNm = join(root, '.jex', 'cache', 'npm-bench', 'node_modules')
  const nm = join(workDir, 'node_modules')
  mkdirSync(nm, { recursive: true })
  const linkType = win ? 'junction' : 'dir'
  for (const name of names) {
    const src = join(cacheNm, name)
    if (!existsSync(src)) return false
    symlinkSync(src, join(nm, name), linkType)
  }
  return true
}

async function verifyNpmAsyncEvents69(root: string, pass: (label: string) => void): Promise<void> {
  const fixtureDir = join(root, 'tests', 'fixtures', 'npm-async-events-69')
  const tmpRoot = join(root, '.jex', 'tmp')
  mkdirSync(tmpRoot, { recursive: true })
  const workDir = mkdtempSync(join(tmpRoot, 's20-'))
  try {
    cpSync(fixtureDir, workDir, { recursive: true })
    if (!linkPackages(root, workDir, ['mitt', 'p-limit', 'yocto-queue', 'kleur'])) {
      pass('npm-async-events-69 skipped (cached mitt/p-limit/yocto-queue/kleur unavailable)')
      return
    }
    const entry = join(workDir, 'main.ts')
    const exe = join(workDir, `npm-async-events-69${win ? '.exe' : ''}`)
    await runOk(process.execPath, [
      cli,
      'build',
      entry,
      '--no-builtin-compat',
      '--memory-stats',
      '-o',
      exe,
    ])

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
    assertZeroLeak(nativeRes.stderr, 'npm-async-events-69')
    pass('npm-async-events-69 mitt+p-limit+kleur zero-shim parity & zero-leak')
  } finally {
    rmSync(workDir, { recursive: true, force: true })
  }
}

export function stage47NpmAsyncEvents69Tests({ add, pass }: RunnerHooks): void {
  const root = resolve(import.meta.dirname, '..')
  add(() => verifyNpmAsyncEvents69(root, pass))
}
