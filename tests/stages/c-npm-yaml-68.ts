import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { cpSync, existsSync, mkdirSync, mkdtempSync, rmSync, symlinkSync } from 'node:fs'
import { join, resolve } from 'node:path'
import { cli, type RunnerHooks, runOk, win } from '../runner/runner.ts'

function assertZeroLeak(stderr: string, label: string): void {
  assert.match(stderr, /live_bytes=0 /, `${label}: expected live_bytes=0\n${stderr}`)
  const col = /JEX_COLLECTIONS created=(\d+) destroyed=(\d+) /.exec(stderr)
  assert.ok(col && col[1] === col[2], `${label}: collection leak\n${stderr}`)
}

function linkYaml(root: string, workDir: string): boolean {
  const yamlDir = join(root, '.jex', 'cache', 'npm-bench', 'node_modules', 'yaml')
  if (!existsSync(yamlDir)) {
    return false
  }
  const nm = join(workDir, 'node_modules')
  mkdirSync(nm, { recursive: true })
  const linkType = win ? 'junction' : 'dir'
  symlinkSync(yamlDir, join(nm, 'yaml'), linkType)
  return true
}

function parseBenchMs(stdout: string, label: string): number {
  const match = /ms=(\d+)/.exec(stdout)
  assert.ok(match, `${label}: missing ms= in output\n${stdout}`)
  return Number(match[1])
}

async function verifyNpmYaml68(root: string, pass: (label: string) => void): Promise<void> {
  const fixtureDir = join(root, 'tests', 'fixtures', 'npm-yaml-68')
  const tmpRoot = join(root, '.jex', 'tmp')
  mkdirSync(tmpRoot, { recursive: true })
  const workDir = mkdtempSync(join(tmpRoot, 'w2-yaml-'))
  try {
    cpSync(fixtureDir, workDir, { recursive: true })
    if (!linkYaml(root, workDir)) {
      pass('npm-yaml-68 skipped (cached yaml@2.9.1 unavailable)')
      return
    }
    const entry = join(workDir, 'main.ts')
    const exe = join(workDir, `npm-yaml-68${win ? '.exe' : ''}`)
    await runOk(process.execPath, [
      cli,
      'build',
      entry,
      '--no-builtin-compat',
      '--memory-stats',
      '-o',
      exe,
    ])

    const nodeParity = spawnSync(process.execPath, [entry], {
      cwd: workDir,
      encoding: 'utf8',
      timeout: 60000,
    })
    assert.equal(nodeParity.status, 0, nodeParity.stderr)
    const nativeParity = spawnSync(exe, [], {
      cwd: workDir,
      encoding: 'utf8',
      timeout: 60000,
    })
    assert.equal(nativeParity.status, 0, nativeParity.stderr)
    assert.equal(nativeParity.stdout, nodeParity.stdout)
    assertZeroLeak(nativeParity.stderr, 'npm-yaml-68 parity')

    const nodeBench = spawnSync(process.execPath, [entry, '--bench', '1000'], {
      cwd: workDir,
      encoding: 'utf8',
      timeout: 60000,
    })
    assert.equal(nodeBench.status, 0, nodeBench.stderr)
    const nativeBench = spawnSync(exe, ['--bench', '1000'], {
      cwd: workDir,
      encoding: 'utf8',
      timeout: 60000,
    })
    assert.equal(nativeBench.status, 0, nativeBench.stderr)
    assertZeroLeak(nativeBench.stderr, 'npm-yaml-68 bench 1000')

    const nodeMs = parseBenchMs(nodeBench.stdout, 'node bench')
    const nativeMs = parseBenchMs(nativeBench.stdout, 'native bench')
    assert.equal(
      nativeBench.stdout.replace(/ms=\d+/, 'ms=X'),
      nodeBench.stdout.replace(/ms=\d+/, 'ms=X'),
    )
    pass(`npm-yaml-68 zero-shim parity & 1000-doc bench (node=${nodeMs}ms native=${nativeMs}ms)`)
  } finally {
    rmSync(workDir, { recursive: true, force: true })
  }
}

export function stage40NpmYaml68Tests({ add, pass }: RunnerHooks): void {
  const root = resolve(import.meta.dirname, '../..')
  add(() => verifyNpmYaml68(root, pass))
}
