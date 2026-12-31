import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import {
  cpSync,
  existsSync,
  mkdirSync,
  mkdtempSync,
  readdirSync,
  rmSync,
  symlinkSync,
} from 'node:fs'
import { join, resolve } from 'node:path'
import { cli, type RunnerHooks, runOk, win } from '../runner/runner.ts'

function assertZeroLeak(stderr: string, label: string): void {
  assert.match(stderr, /live_bytes=0 /, `${label}: expected live_bytes=0\n${stderr}`)

  const col = /JEX_COLLECTIONS created=(\d+) destroyed=(\d+) /.exec(stderr)
  assert.ok(col && col[1] === col[2], `${label}: collection leak\n${stderr}`)
}

function linkKoa3AndRouter(root: string, workDir: string): boolean {
  const koa3Nm = join(root, '.jex', 'cache', 'npm-bench-web-koa3', 'node_modules')
  const koa2Nm = join(root, '.jex', 'cache', 'npm-probe-58-koa2', 'node_modules')
  if (!existsSync(join(koa3Nm, 'koa')) || !existsSync(join(koa2Nm, '@koa', 'router'))) {
    return false
  }
  const targetNm = join(workDir, 'node_modules')
  mkdirSync(targetNm, { recursive: true })

  const linkType = win ? 'junction' : 'dir'
  for (const name of readdirSync(koa3Nm)) {
    if (name.startsWith('.')) {
      continue
    }
    symlinkSync(join(koa3Nm, name), join(targetNm, name), linkType)
  }
  for (const name of ['@koa', 'debug', 'ms', 'path-to-regexp']) {
    const src = join(koa2Nm, name)
    const dst = join(targetNm, name)
    if (existsSync(src) && !existsSync(dst)) {
      symlinkSync(src, dst, linkType)
    }
  }
  return true
}

async function verifyWebKoa369(root: string, pass: (label: string) => void): Promise<void> {
  const fixtureDir = join(root, 'tests', 'fixtures', 'web-koa3-69')
  const tmpRoot = join(root, '.jex', 'tmp')
  mkdirSync(tmpRoot, { recursive: true })
  const workDir = mkdtempSync(join(tmpRoot, 's24-web-koa3-'))
  try {
    cpSync(fixtureDir, workDir, { recursive: true })
    if (!linkKoa3AndRouter(root, workDir)) {
      pass('web-koa3-69 skipped (cached koa3/@koa/router unavailable)')
      return
    }
    const entry = join(workDir, 'server.ts')
    const exe = join(workDir, `web-koa3-69${win ? '.exe' : ''}`)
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
    assertZeroLeak(nativeRes.stderr, 'web-koa3-69 full-stack onion CRUD')
    pass('web-koa3-69 koa@3.3.1 + @koa/router + node:sqlite parity & zero-leak')
  } finally {
    rmSync(workDir, { recursive: true, force: true })
  }
}

export function stage51WebKoa369Tests({ add, pass }: RunnerHooks): void {
  const root = resolve(import.meta.dirname, '../..')
  add(() => verifyWebKoa369(root, pass))
}
