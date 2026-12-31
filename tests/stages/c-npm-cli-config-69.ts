import assert from 'node:assert/strict'
import { cpSync, existsSync, mkdirSync, mkdtempSync, rmSync, symlinkSync } from 'node:fs'
import { join, resolve } from 'node:path'
import { cli, type RunnerHooks, runOk, spawnAsync, win } from '../runner/runner.ts'

function assertZeroLeak(stderr: string, label: string): void {
  assert.match(stderr, /live_bytes=0\b/, `${label}: expected live_bytes=0\n${stderr}`)
  const col = /JEX_COLLECTIONS created=(\d+) destroyed=(\d+)\b/.exec(stderr)
  assert.ok(col && col[1] === col[2], `${label}: collection leak\n${stderr}`)
}

function linkBenchNodeModules(root: string, workDir: string): boolean {
  const nmSrc = join(root, '.jex', 'cache', 'npm-bench', 'node_modules')
  const required = ['pathe', 'ini', 'minimist', 'escape-html']
  if (!required.every((pkg) => existsSync(join(nmSrc, pkg)))) {
    return false
  }
  symlinkSync(nmSrc, join(workDir, 'node_modules'), win ? 'junction' : 'dir')
  return true
}

async function verifyFixture(root: string, pass: (label: string) => void): Promise<void> {
  const fixtureDir = join(root, 'tests', 'fixtures', 'npm-cli-config-69')
  const tmpRoot = join(root, '.jex', 'tmp')
  mkdirSync(tmpRoot, { recursive: true })
  const workDir = mkdtempSync(join(tmpRoot, 'm68-cliconfig-'))
  try {
    cpSync(fixtureDir, workDir, { recursive: true })
    if (!linkBenchNodeModules(root, workDir)) {
      pass('npm-cli-config-69 skipped (cached packages unavailable)')
      return
    }
    const entry = join(workDir, 'main.ts')
    const exe = join(workDir, `npm-cli-config-69${win ? '.exe' : ''}`)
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
    assertZeroLeak(nativeRes.stderr, 'npm-cli-config-69 (pathe+ini+minimist+escape-html)')
    pass('npm-cli-config-69 --no-builtin-compat parity & zero-leak')
  } finally {
    rmSync(workDir, { recursive: true, force: true })
  }
}

export function stage46NpmCliConfig69Tests({ add, pass }: RunnerHooks): void {
  const root = resolve(import.meta.dirname, '../..')
  add(() => verifyFixture(root, pass))
}
