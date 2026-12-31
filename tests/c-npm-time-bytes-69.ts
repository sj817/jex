import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { cpSync, existsSync, mkdirSync, mkdtempSync, rmSync, symlinkSync } from 'node:fs'
import { join, resolve } from 'node:path'
import { cli, type RunnerHooks, runOk, win } from './runner.ts'

const PACKAGES = ['dayjs', 'ms', 'bytes'] as const

function assertZeroLeak(stderr: string, label: string): void {
  const mem = /JEX_MEMORY mode=S+ allocated=(d+) freed=(d+) live_bytes=(d+) /.exec(stderr)
  assert.ok(
    mem,
    `${label}: missing JEX_MEMORY line
${stderr}`,
  )
  assert.equal(
    mem[1],
    mem[2],
    `${label}: allocated != freed
${stderr}`,
  )
  assert.equal(
    mem[3],
    '0',
    `${label}: expected live_bytes=0
${stderr}`,
  )
  const col = /JEX_COLLECTIONS created=(d+) destroyed=(d+) /.exec(stderr)
  assert.ok(
    col && col[1] === col[2],
    `${label}: collection leak
${stderr}`,
  )
}

function linkCachedPackages(root: string, workDir: string): boolean {
  const cacheNm = join(root, '.jex', 'cache', 'npm-bench', 'node_modules')
  for (const pkg of PACKAGES) {
    if (!existsSync(join(cacheNm, pkg))) return false
  }
  const nm = join(workDir, 'node_modules')
  mkdirSync(nm, { recursive: true })
  const linkType = win ? 'junction' : 'dir'
  for (const pkg of PACKAGES) {
    symlinkSync(join(cacheNm, pkg), join(nm, pkg), linkType)
  }
  return true
}

function parseBenchMs(stdout: string, label: string): number {
  const match = /ms=(d+)/.exec(stdout)
  assert.ok(
    match,
    `${label}: missing ms= in output
${stdout}`,
  )
  return Number(match[1])
}

async function verifyNpmTimeBytes69(root: string, pass: (label: string) => void): Promise<void> {
  const fixtureDir = join(root, 'tests', 'fixtures', 'npm-time-bytes-69')
  const tmpRoot = join(root, '.jex', 'tmp')
  mkdirSync(tmpRoot, { recursive: true })
  const workDir = mkdtempSync(join(tmpRoot, 's16-'))
  try {
    cpSync(fixtureDir, workDir, { recursive: true })
    if (!linkCachedPackages(root, workDir)) {
      pass('npm-time-bytes-69 skipped (cached dayjs/ms/bytes unavailable)')
      return
    }
    const entry = join(workDir, 'main.ts')
    const exe = join(workDir, `npm-time-bytes-69${win ? '.exe' : ''}`)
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
    assertZeroLeak(nativeParity.stderr, 'npm-time-bytes-69 parity')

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
    assertZeroLeak(nativeBench.stderr, 'npm-time-bytes-69 bench 1000')

    const nodeMs = parseBenchMs(nodeBench.stdout, 'node bench')
    const nativeMs = parseBenchMs(nativeBench.stdout, 'native bench')
    assert.equal(
      nativeBench.stdout.replace(/ms=d+/, 'ms=X'),
      nodeBench.stdout.replace(/ms=d+/, 'ms=X'),
    )
    pass(
      `npm-time-bytes-69 zero-shim parity & 1000-iter bench (node=${nodeMs}ms native=${nativeMs}ms)`,
    )
  } finally {
    rmSync(workDir, { recursive: true, force: true })
  }
}

export function stage43NpmTimeBytes69Tests({ add, pass }: RunnerHooks): void {
  const root = resolve(import.meta.dirname, '..')
  add(() => verifyNpmTimeBytes69(root, pass))
}
