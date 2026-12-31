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
import { cli, type RunnerHooks, runOk, win } from './runner.ts'

interface CliCase {
  name: string
  args: string[]
  extraEnv?: Record<string, string>
}

const CLI_CASES: CliCase[] = [
  { name: 'version', args: ['--version'] },
  {
    name: 'deploy-live',
    args: ['-v', 'deploy', '-e', 'prod', '-p', '3000', 'dist/a.js', 'dist/b.js'],
    extraEnv: { NODE_ENV: 'production' },
  },
  { name: 'deploy-dry', args: ['deploy', '--env', 'staging', '--dry-run', 'app.js'] },
  { name: 'inspect-config', args: ['-v', 'inspect', 'config', 'host', 'port'] },
  { name: 'inspect-json', args: ['inspect', 'config', '--json', 'a', 'b'] },
  { name: 'help-dump', args: ['inspect', 'help-dump'] },
  { name: 'invalid-port', args: ['deploy', '-e', 'prod', '-p', '99999', 'a.js'] },
  { name: 'missing-env', args: ['deploy', 'a.js'] },
]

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

function stripStats(stderr: string): string {
  const m = stderr.indexOf('JEX_MEMORY ')
  const c = stderr.indexOf('JEX_COLLECTIONS ')
  const cut = m !== -1 && c !== -1 ? Math.min(m, c) : m !== -1 ? m : c
  return cut === -1 ? stderr : stderr.slice(0, cut)
}

function makeColorEnv(extra?: Record<string, string>): NodeJS.ProcessEnv {
  const env: NodeJS.ProcessEnv = { ...process.env, FORCE_COLOR: '1', ...extra }
  delete env.NO_COLOR
  return env
}

function linkNpmBenchPackages(root: string, workDir: string, names: string[]): boolean {
  const benchNm = join(root, '.jex', 'cache', 'npm-bench', 'node_modules')
  for (const name of names) {
    if (!existsSync(join(benchNm, name))) return false
  }
  const nm = join(workDir, 'node_modules')
  mkdirSync(nm, { recursive: true })
  const linkType = win ? 'junction' : 'dir'
  for (const name of names) {
    symlinkSync(join(benchNm, name), join(nm, name), linkType)
  }
  return true
}

function verifyCommanderCases(workDir: string, entry: string, exe: string): void {
  for (const tc of CLI_CASES) {
    const env = makeColorEnv(tc.extraEnv)
    const nodeRes = spawnSync(process.execPath, [entry, ...tc.args], {
      cwd: workDir,
      env,
      encoding: 'utf8',
      timeout: 30000,
    })
    const nativeRes = spawnSync(exe, tc.args, {
      cwd: workDir,
      env,
      encoding: 'utf8',
      timeout: 30000,
    })
    assert.equal(nativeRes.status, nodeRes.status, `${tc.name}: exit code mismatch`)
    assert.equal(nativeRes.stdout, nodeRes.stdout, `${tc.name}: stdout mismatch`)
    assert.equal(stripStats(nativeRes.stderr), nodeRes.stderr, `${tc.name}: stderr mismatch`)
    assertZeroLeak(nativeRes.stderr, `commander-68 ${tc.name}`)
  }
}

async function verifyPicocolorsStandalone(
  root: string,
  pass: (label: string) => void,
): Promise<void> {
  const tmpRoot = join(root, '.jex', 'tmp')
  mkdirSync(tmpRoot, { recursive: true })
  const workDir = mkdtempSync(join(tmpRoot, 'w2-cmd-pico-'))
  try {
    if (!linkNpmBenchPackages(root, workDir, ['picocolors'])) {
      pass('picocolors@1.1.1 skipped (npm-bench cache unavailable)')
      return
    }
    const entry = join(workDir, 'pico.ts')
    writeFileSync(entry, "import pc from 'picocolors'\nconsole.log(pc.yellow('ok'))\n", 'utf8')
    const exe = join(workDir, `pico${win ? '.exe' : ''}`)
    await runOk(process.execPath, [
      cli,
      'build',
      entry,
      '--no-builtin-compat',
      '--memory-stats',
      '-o',
      exe,
    ])
    const env = makeColorEnv()
    const nodeRes = spawnSync(process.execPath, [entry], {
      cwd: workDir,
      env,
      encoding: 'utf8',
      timeout: 30000,
    })
    const nativeRes = spawnSync(exe, [], { cwd: workDir, env, encoding: 'utf8', timeout: 30000 })
    assert.equal(nativeRes.status, 0, nativeRes.stderr)
    assert.equal(nativeRes.stdout, nodeRes.stdout)
    assert.equal(stripStats(nativeRes.stderr), nodeRes.stderr)
    assertZeroLeak(nativeRes.stderr, 'picocolors@1.1.1 standalone')
    pass('picocolors@1.1.1 --no-builtin-compat parity & zero-leak verified')
  } finally {
    rmSync(workDir, { recursive: true, force: true })
  }
}

async function verifyCommanderCli68(root: string, pass: (label: string) => void): Promise<void> {
  const fixtureDir = join(root, 'tests', 'fixtures', 'npm-commander-68')
  const tmpRoot = join(root, '.jex', 'tmp')
  mkdirSync(tmpRoot, { recursive: true })
  const workDir = mkdtempSync(join(tmpRoot, 'w2-cmd-'))
  try {
    cpSync(fixtureDir, workDir, { recursive: true })
    if (!linkNpmBenchPackages(root, workDir, ['commander', 'chalk', 'picocolors'])) {
      pass(
        'commander@15.1.0 + chalk@6.0.1 + picocolors@1.1.1 skipped (npm-bench cache unavailable)',
      )
      return
    }
    const entry = join(workDir, 'cli.ts')
    const exe = join(workDir, `jex-ctl${win ? '.exe' : ''}`)
    await runOk(process.execPath, [
      cli,
      'build',
      entry,
      '--no-builtin-compat',
      '--memory-stats',
      '-o',
      exe,
    ])
    verifyCommanderCases(workDir, entry, exe)
    pass('commander@15.1.0 + chalk@6.0.1 + picocolors@1.1.1 --no-builtin-compat parity & zero-leak')
  } finally {
    rmSync(workDir, { recursive: true, force: true })
  }
}

export function stage39NpmCommander68Tests({ add, pass }: RunnerHooks): void {
  const root = resolve(import.meta.dirname, '..')
  add(() => verifyPicocolorsStandalone(root, pass))
  add(() => verifyCommanderCli68(root, pass))
}
