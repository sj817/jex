import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import {
  cpSync,
  existsSync,
  mkdirSync,
  mkdtempSync,
  rmSync,
  symlinkSync,
  writeFileSync,
} from 'node:fs'
import { join, resolve } from 'node:path'
import { cli, type RunnerHooks, runOk, win } from '../runner/runner.ts'

const MITT_KLEUR_ONLY_SRC = [
  "import kleur from 'kleur'",
  "import mitt from 'mitt'",
  'type Events = { ping: number; offMsg: string }',
  'kleur.enabled = true',
  'const emitter = mitt<Events>()',
  'const log: string[] = []',
  'let wild = 0',
  "emitter.on('*', (type) => { if (type === 'ping') wild += 1 })",
  'const onOff = (msg: string): void => { log.push(msg) }',
  "emitter.on('offMsg', onOff)",
  "emitter.emit('offMsg', 'first')",
  "emitter.off('offMsg', onOff)",
  "emitter.emit('offMsg', 'ignored')",
  "emitter.emit('ping', 42)",
  "console.log(kleur.bold().green('OK') + ' wild=' + wild + ' log=' + log.join(','))",
  '',
].join('\n')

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
    if (!existsSync(src)) {
      return false
    }
    symlinkSync(src, join(nm, name), linkType)
  }
  return true
}

async function runPair(
  entry: string,
  exe: string,
  workDir: string,
  flags: string[],
  label: string,
): Promise<void> {
  await runOk(process.execPath, [cli, 'build', entry, ...flags, '-o', exe])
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
  assertZeroLeak(nativeRes.stderr, label)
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
    // 1. mitt@3.0.1 + kleur@4.1.5 under --no-builtin-compat --memory-stats
    const rawEntry = join(workDir, 'mitt-kleur-only.ts')
    writeFileSync(rawEntry, MITT_KLEUR_ONLY_SRC, 'utf8')
    await runPair(
      rawEntry,
      join(workDir, `mitt-kleur-only${win ? '.exe' : ''}`),
      workDir,
      ['--no-builtin-compat', '--memory-stats'],
      'npm-async-events-69 mitt+kleur no-compat',
    )
    // 2. Full mitt + kleur + p-limit in default compat mode --memory-stats
    await runPair(
      join(workDir, 'main.ts'),
      join(workDir, `npm-async-events-69${win ? '.exe' : ''}`),
      workDir,
      ['--memory-stats'],
      'npm-async-events-69',
    )
    pass('npm-async-events-69 mitt+kleur raw & p-limit compat parity & zero-leak')
  } finally {
    rmSync(workDir, { recursive: true, force: true })
  }
}

export function stage47NpmAsyncEvents69Tests({ add, pass }: RunnerHooks): void {
  const root = resolve(import.meta.dirname, '../..')
  add(() => verifyNpmAsyncEvents69(root, pass))
}
