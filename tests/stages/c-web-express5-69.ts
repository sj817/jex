import assert from 'node:assert/strict'
import { cpSync, existsSync, mkdirSync, mkdtempSync, rmSync, symlinkSync } from 'node:fs'
import { join, resolve } from 'node:path'
import { cli, type RunnerHooks, spawnAsync, win } from '../runner/runner.ts'

async function verifyWebExpress569(pass: (label: string) => void) {
  const root = resolve(import.meta.dirname, '../..')
  const cacheModules = join(root, '.jex', 'cache', 'npm-web', 'node_modules')
  if (!existsSync(join(cacheModules, 'express'))) {
    pass('web-express5-69 skipped (cache not installed)')
    return
  }

  mkdirSync(join(root, '.jex', 'tmp'), { recursive: true })
  const workDir = mkdtempSync(join(root, '.jex', 'tmp', 'w2-exp5-'))
  try {
    const appDir = join(workDir, 'app')
    cpSync(join(root, 'tests', 'fixtures', 'web-express5-69'), appDir, { recursive: true })
    symlinkSync(cacheModules, join(appDir, 'node_modules'), 'junction')

    const entry = join(appDir, 'main.ts')
    const nodeRes = await spawnAsync(process.execPath, [entry], { cwd: appDir, timeout: 60000 })
    assert.equal(nodeRes.status, 0, nodeRes.stderr)
    assert.match(nodeRes.stdout, /^HEALTH 200 /m)
    assert.match(nodeRes.stdout, /^UNAUTH 401 /m)
    assert.match(nodeRes.stdout, /^POST 201 /m)
    assert.match(nodeRes.stdout, /^GET1 200 /m)
    assert.match(nodeRes.stdout, /^PATCH 200 /m)
    assert.match(nodeRes.stdout, /^DELETE 200 /m)
    assert.match(nodeRes.stdout, /^DELETE_MISS 404 /m)
    assert.match(nodeRes.stdout, /^BOOM 500 /m)
    assert.match(nodeRes.stdout, /^GET2 200 \{"items":\[\]\}/m)

    const exe = join(workDir, `web-express5-69${win ? '.exe' : ''}`)
    const buildRes = await spawnAsync(
      process.execPath,
      [cli, 'build', entry, '--memory-stats', '-o', exe],
      { cwd: appDir, timeout: 120000 },
    )
    assert.equal(buildRes.status, 0, `${buildRes.stdout}\n${buildRes.stderr}`)
    const jexRes = await spawnAsync(exe, [], { cwd: appDir, timeout: 60000 })
    assert.equal(jexRes.status, 0, `${jexRes.stdout}\n${jexRes.stderr}`)
    assert.equal(jexRes.stdout, nodeRes.stdout)
    assert.match(jexRes.stderr, /live_bytes=0 /)
    const col = /JEX_COLLECTIONS created=(\d+) destroyed=(\d+) /.exec(jexRes.stderr)
    assert.ok(col && col[1] === col[2], jexRes.stderr)
    pass('web-express5-69 express@5.3.0 + node:sqlite + node:crypto CRUD parity & zero-leak')
  } finally {
    rmSync(workDir, { recursive: true, force: true, maxRetries: 5, retryDelay: 200 })
  }
}

export function stage49WebExpress569Tests({ add, pass }: RunnerHooks) {
  add(() => verifyWebExpress569(pass))
}
