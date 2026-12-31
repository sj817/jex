import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { cpSync, existsSync, mkdirSync, mkdtempSync, rmSync, symlinkSync } from 'node:fs'
import { join, resolve } from 'node:path'
import { cli, type RunnerHooks, runOk, spawnAsync, win } from '../runner/runner.ts'

function assertZeroLeak(stderr: string, label: string): void {
  assert.match(
    stderr,
    /live_bytes=0 /,
    `${label}: expected live_bytes=0
${stderr}`,
  )

  const col = /JEX_COLLECTIONS created=(\d+) destroyed=(\d+) /.exec(stderr)
  assert.ok(
    col && col[1] === col[2],
    `${label}: collection leak
${stderr}`,
  )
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

async function verifyExampleAlpha68(tmp: string, pass: (label: string) => void): Promise<void> {
  const dir = join(tmp, 'alpha68-fullstack')
  mkdirSync(dir, { recursive: true })

  const exe = join(dir, `alpha68-fullstack${win ? '.exe' : ''}`)
  await runOk(process.execPath, [
    cli,
    'build',
    'examples/c-alpha68-fullstack.ts',
    '--memory-stats',
    '-o',
    exe,
  ])
  const [expected, actual] = await Promise.all([
    runOk(process.execPath, ['examples/c-alpha68-fullstack.ts']),
    spawnAsync(exe, [], { timeout: 60000 }),
  ])
  assert.equal(actual.status, 0, actual.stderr)
  assert.equal(actual.stdout, expected)
  assertZeroLeak(actual.stderr, 'examples/c-alpha68-fullstack.ts')
  pass('examples/c-alpha68-fullstack.ts writeHead+SQLite+ETag parity & zero-leak')
}

async function verifyHonoPipeline68(root: string, pass: (label: string) => void): Promise<void> {
  const fixtureDir = join(root, 'tests', 'fixtures', 'hono-conduit-67')
  const tmpRoot = join(root, '.jex', 'tmp')
  mkdirSync(tmpRoot, { recursive: true })
  const workDir = mkdtempSync(join(tmpRoot, 'alpha68-hono-'))
  try {
    cpSync(fixtureDir, workDir, { recursive: true })
    if (!linkHonoAndZod(root, workDir)) {
      pass('alpha68 hono-conduit skipped (cached hono/zod unavailable)')
      return
    }
    const entry = join(workDir, 'server.ts')
    const exe = join(workDir, `hono-68${win ? '.exe' : ''}`)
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
    assertZeroLeak(nativeRes.stderr, 'alpha68 hono-conduit-67 CRUD')
    pass('alpha68 hono-conduit-67 optimized writeHead & cached prepared statements verified')
  } finally {
    rmSync(workDir, { recursive: true, force: true })
  }
}

export function stage38Alpha68Tests({ tmp, add, pass, compare }: RunnerHooks): void {
  const root = resolve(import.meta.dirname, '../..')
  compare('examples/c-alpha68-fullstack.ts', [])
  add(() => verifyExampleAlpha68(tmp, pass))
  add(() => verifyHonoPipeline68(root, pass))
}
