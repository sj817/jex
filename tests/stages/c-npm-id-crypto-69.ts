import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { copyFileSync, existsSync, mkdirSync, mkdtempSync, rmSync, symlinkSync } from 'node:fs'
import { join, resolve } from 'node:path'
import type { RunnerHooks } from '../runner/runner.ts'

function parseCounter(text: string, pattern: RegExp, label: string): [number, number] {
  const match = text.match(pattern)
  assert.ok(match, `missing ${label} stats in stderr:\n${text}`)
  return [Number(match[1]), Number(match[2])]
}

function verifyNpmIdCrypto(pass: (label: string) => void) {
  const cacheNm = resolve('.jex/cache/npm-bench/node_modules')
  assert.ok(existsSync(cacheNm), `missing npm cache directory: ${cacheNm}`)
  const fixDir = resolve('tests/fixtures/npm-id-crypto-69')
  mkdirSync('.jex/tmp', { recursive: true })
  const tmpDir = mkdtempSync('.jex/tmp/s18-')
  try {
    const workDir = join(tmpDir, 'proj')
    mkdirSync(workDir, { recursive: true })
    copyFileSync(join(fixDir, 'package.json'), join(workDir, 'package.json'))
    copyFileSync(join(fixDir, 'main.ts'), join(workDir, 'main.ts'))
    symlinkSync(cacheNm, join(workDir, 'node_modules'), 'junction')

    const entry = join(workDir, 'main.ts')
    const exe = join(tmpDir, process.platform === 'win32' ? 'app.exe' : 'app')
    const build = spawnSync(
      process.execPath,
      ['jex.ts', 'build', entry, '-o', exe, '--no-builtin-compat', '--memory-stats'],
      { encoding: 'utf8' },
    )
    assert.equal(
      build.status,
      0,
      `jex build failed:\n${build.stdout}
${build.stderr}`,
    )

    const nodeRun = spawnSync(process.execPath, [entry], { encoding: 'utf8' })
    assert.equal(nodeRun.status, 0, `node run failed:\n${nodeRun.stderr}`)

    const jexRun = spawnSync(exe, [], { encoding: 'utf8' })
    assert.equal(jexRun.status, 0, `jex run failed:\n${jexRun.stderr}`)
    assert.equal(jexRun.stdout, nodeRun.stdout, 'stdout must match Node byte-for-byte')

    const [allocated, freed] = parseCounter(
      jexRun.stderr,
      /JEX_MEMORY\s+mode=arc\s+allocated=(\d+)\s+freed=(\d+)\s+live_bytes=(\d+)/,
      'JEX_MEMORY',
    )
    assert.equal(allocated, freed, `memory leak: allocated=${allocated} freed=${freed}`)
    assert.match(jexRun.stderr, /live_bytes=0\b/, `non-zero live_bytes:\n${jexRun.stderr}`)

    const [created, destroyed] = parseCounter(
      jexRun.stderr,
      /JEX_COLLECTIONS\s+created=(\d+)\s+destroyed=(\d+)/,
      'JEX_COLLECTIONS',
    )
    assert.equal(created, destroyed, `collection leak: created=${created} destroyed=${destroyed}`)

    pass('npm uuid@14.0.3 + nanoid@6.0.2 + tiny-invariant@1.3.3 (--no-builtin-compat, 0 leak)')
  } finally {
    rmSync(tmpDir, { recursive: true, force: true })
  }
}

export function stage45NpmIdCrypto69Tests({ add, pass }: RunnerHooks) {
  add(async () => verifyNpmIdCrypto(pass))
}
