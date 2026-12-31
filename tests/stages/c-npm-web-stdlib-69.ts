import assert from 'node:assert/strict'
import { cpSync, existsSync, mkdirSync, mkdtempSync, rmSync, symlinkSync } from 'node:fs'
import { join, resolve } from 'node:path'
import { cli, type RunnerHooks, runOk, spawnAsync, win } from '../runner/runner.ts'

function assertZeroLeak(stderr: string, label: string): void {
  assert.match(stderr, /live_bytes=0\b/, `${label}: expected live_bytes=0\n${stderr}`)
  const alloc = /allocated=(\d+) freed=(\d+)\b/.exec(stderr)
  assert.ok(alloc && alloc[1] === alloc[2], `${label}: allocation mismatch\n${stderr}`)
  const col = /JEX_COLLECTIONS created=(\d+) destroyed=(\d+)\b/.exec(stderr)
  assert.ok(col && col[1] === col[2], `${label}: collection leak\n${stderr}`)
}

function linkWebNodeModules(root: string, workDir: string): boolean {
  const candidates = [
    join(root, '.jex', 'cache', 'npm-probe-60', 'node_modules'),
    join(root, '.jex', 'cache', 'npm-bench', 'node_modules'),
  ]
  const required = ['cookie', 'mime-types', 'cors']
  for (const nmSrc of candidates) {
    if (required.every((pkg) => existsSync(join(nmSrc, pkg)))) {
      symlinkSync(nmSrc, join(workDir, 'node_modules'), win ? 'junction' : 'dir')
      return true
    }
  }
  return false
}

async function verifyWebStdlib69(root: string, pass: (label: string) => void): Promise<void> {
  const fixtureDir = join(root, 'tests', 'fixtures', 'npm-web-stdlib-69')
  const tmpRoot = join(root, '.jex', 'tmp')
  mkdirSync(tmpRoot, { recursive: true })
  const workDir = mkdtempSync(join(tmpRoot, 's21-web-'))
  try {
    cpSync(fixtureDir, workDir, { recursive: true })
    if (!linkWebNodeModules(root, workDir)) {
      pass('npm-web-stdlib-69 skipped (cached cookie/mime-types/cors unavailable)')
      return
    }
    const entry = join(workDir, 'main.ts')
    const exe = join(workDir, `npm-web-stdlib-69${win ? '.exe' : ''}`)
    await runOk(
      process.execPath,
      [cli, 'build', entry, '--no-builtin-compat', '--memory-stats', '-o', exe],
      { cwd: workDir },
    )
    const [nodeRes, nativeRes] = await Promise.all([
      spawnAsync(process.execPath, [entry], { cwd: workDir, timeout: 60000 }),
      spawnAsync(exe, [], { cwd: workDir, timeout: 60000 }),
    ])
    assert.equal(nodeRes.status, 0, nodeRes.stderr)
    assert.equal(nativeRes.status, 0, nativeRes.stderr)
    assert.equal(nativeRes.stdout, nodeRes.stdout)
    assert.match(nativeRes.stdout, /^summary true$/m)
    assertZeroLeak(nativeRes.stderr, 'npm-web-stdlib-69 (cookie+mime-types+cors)')
    pass('npm-web-stdlib-69 cookie+mime-types+cors --no-builtin-compat parity & zero-leak')
  } finally {
    rmSync(workDir, { recursive: true, force: true })
  }
}

export function stage48NpmWebStdlib69Tests({ add, pass }: RunnerHooks): void {
  const root = resolve(import.meta.dirname, '../..')
  add(() => verifyWebStdlib69(root, pass))
}
