import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import {
  cpSync,
  existsSync,
  mkdirSync,
  mkdtempSync,
  readFileSync,
  rmSync,
  writeFileSync,
} from 'node:fs'
import { join, resolve } from 'node:path'
import { lower } from '../../src/compiler/frontend/frontend.ts'
import { cli, type RunnerHooks, runOk, spawnAsync, win } from '../runner/runner.ts'

const GFM_SAMPLE = [
  '# Release Notes',
  '',
  '## Features',
  '',
  '- [x] Native CLI compilation',
  '- [ ] Future optimization',
  '',
  '| Module | Status | Score |',
  '| :--- | :---: | ---: |',
  '| Lexer | Ready | 100 |',
  '| Parser | Ready | 99 |',
  '',
  '> Level 1 quote',
  '> > Nested quote with **bold** and `inline`',
  '',
  '```ts',
  'export function greet(name: string): string {',
  // biome-ignore lint/suspicious/noTemplateCurlyInString: markdown code sample
  '  return `hello ${name}`',
  '}',
  '```',
  '',
  'Visit [Marked](https://marked.js.org) & escape <span>tags</span>.',
  '',
].join('\n')

function assertZeroLeak(stderr: string, label: string): void {
  assert.match(stderr, /live_bytes=0 /, `${label}: expected live_bytes=0\n${stderr}`)
  const col = /JEX_COLLECTIONS created=(\d+) destroyed=(\d+) /.exec(stderr)
  assert.ok(col && col[1] === col[2], `${label}: collection leak\n${stderr}`)
}

function stripStats(stderr: string): string {
  const m = stderr.indexOf('JEX_MEMORY ')
  const c = stderr.indexOf('JEX_COLLECTIONS ')
  let cut = c
  if (m !== -1 && c !== -1) {
    cut = Math.min(m, c)
  } else if (m !== -1) {
    cut = m
  }
  return (cut === -1 ? stderr : stderr.slice(0, cut)).trim()
}

function copyMarkedSourceSandbox(srcDir: string, workDir: string): void {
  for (const sub of ['src', 'bin', 'man']) {
    if (existsSync(join(srcDir, sub))) {
      cpSync(join(srcDir, sub), join(workDir, sub), { recursive: true })
    }
  }
  cpSync(join(srcDir, 'package.json'), join(workDir, 'package.json'))
  mkdirSync(join(workDir, 'lib'), { recursive: true })
  writeFileSync(join(workDir, 'lib', 'marked.esm.js'), "export * from '../src/marked.ts'\n", 'utf8')
}

function runCliPair(
  workDir: string,
  nodeEntry: string,
  exe: string,
  args: string[],
  input?: string,
) {
  const nodeRes = spawnSync(process.execPath, [nodeEntry, ...args], {
    cwd: workDir,
    input,
    encoding: 'utf8',
    timeout: 60000,
  })
  const nativeRes = spawnSync(exe, args, {
    cwd: workDir,
    input,
    encoding: 'utf8',
    timeout: 60000,
  })
  return { nodeRes, nativeRes }
}

function verifyMarkedCliCases(
  workDir: string,
  nodeEntry: string,
  exe: string,
  pass: (label: string) => void,
): void {
  const v = runCliPair(workDir, nodeEntry, exe, ['--version'])
  assert.equal(v.nativeRes.status, 0, v.nativeRes.stderr)
  assert.equal(v.nativeRes.stdout, v.nodeRes.stdout)
  assert.equal(v.nativeRes.stdout, '18.4.5\n')
  assertZeroLeak(v.nativeRes.stderr, 'marked --version')

  const s = runCliPair(workDir, nodeEntry, exe, ['-s', '# Title\n\nHello **Jex** & `code`'])
  assert.equal(s.nativeRes.status, 0, s.nativeRes.stderr)
  assert.equal(s.nativeRes.stdout, s.nodeRes.stdout)
  assertZeroLeak(s.nativeRes.stderr, 'marked -s')

  const p = runCliPair(workDir, nodeEntry, exe, [], GFM_SAMPLE)
  assert.equal(p.nativeRes.status, 0, p.nativeRes.stderr)
  assert.equal(p.nativeRes.stdout, p.nodeRes.stdout)
  assertZeroLeak(p.nativeRes.stderr, 'marked stdin')

  const inFile = join(workDir, 'input.md')
  const nodeOut = join(workDir, 'node-out.html')
  const jexOut = join(workDir, 'jex-out.html')
  writeFileSync(inFile, GFM_SAMPLE, 'utf8')
  const nWrite = spawnSync(process.execPath, [nodeEntry, '-i', inFile, '-o', nodeOut], {
    cwd: workDir,
    encoding: 'utf8',
    timeout: 60000,
  })
  const jWrite = spawnSync(exe, ['-i', inFile, '-o', jexOut], {
    cwd: workDir,
    encoding: 'utf8',
    timeout: 60000,
  })
  assert.equal(nWrite.status, 0, nWrite.stderr)
  assert.equal(jWrite.status, 0, jWrite.stderr)
  assert.equal(readFileSync(jexOut, 'utf8'), readFileSync(nodeOut, 'utf8'))
  assertZeroLeak(jWrite.stderr, 'marked -i -o')

  const nClob = spawnSync(process.execPath, [nodeEntry, '-s', 'x', '-n', '-o', nodeOut], {
    cwd: workDir,
    encoding: 'utf8',
    timeout: 60000,
  })
  const jClob = spawnSync(exe, ['-s', 'x', '-n', '-o', jexOut], {
    cwd: workDir,
    encoding: 'utf8',
    timeout: 60000,
  })
  assert.notEqual(jClob.status, 0)
  assert.equal(jClob.status, nClob.status)
  assert.equal(
    stripStats(jClob.stderr).replace(jexOut, 'OUT'),
    nClob.stderr.trim().replace(nodeOut, 'OUT'),
  )
  assertZeroLeak(jClob.stderr, 'marked -n -o')

  const tok = runCliPair(workDir, nodeEntry, exe, ['--tokens', '-s', '# AST\n\n- a\n- b'])
  assert.equal(tok.nativeRes.status, 0, tok.nativeRes.stderr)
  assert.equal(tok.nativeRes.stdout, tok.nodeRes.stdout)
  assertZeroLeak(tok.nativeRes.stderr, 'marked --tokens')

  const cfgFile = join(workDir, 'custom-config.json')
  writeFileSync(cfgFile, JSON.stringify({ breaks: true, gfm: true }), 'utf8')
  const cfg = runCliPair(workDir, nodeEntry, exe, ['-c', cfgFile, '-s', 'hello\nworld'])
  assert.equal(cfg.nativeRes.status, 0, cfg.nativeRes.stderr)
  assert.equal(cfg.nativeRes.stdout, cfg.nodeRes.stdout)
  assert.equal(cfg.nativeRes.stdout, '<p>hello<br>world</p>\n\n')
  assertZeroLeak(cfg.nativeRes.stderr, 'marked -c')

  const miss = runCliPair(workDir, nodeEntry, exe, ['missing-66.md'])
  assert.equal(miss.nativeRes.status, 1)
  assert.equal(miss.nativeRes.status, miss.nodeRes.status)
  assert.equal(stripStats(miss.nativeRes.stderr), miss.nodeRes.stderr.trim())
  assertZeroLeak(miss.nativeRes.stderr, 'marked missing file')

  pass('marked@18.4.5 CLI 7 workflows parity & zero-leak verified')
}

async function verifyRaw16ModuleBuild(root: string, pass: (label: string) => void): Promise<void> {
  const srcDir = join(root, '.jex', 'cache', 'oss-bench', 'marked-18.4.5')
  if (!existsSync(join(srcDir, 'src', 'marked.ts'))) {
    pass('marked@18.4.5 16-module raw build skipped (source cache unavailable)')
    return
  }
  const tmpRoot = join(root, '.jex', 'tmp')
  mkdirSync(tmpRoot, { recursive: true })
  const workDir = mkdtempSync(join(tmpRoot, 'marked-raw-16-'))
  try {
    copyMarkedSourceSandbox(srcDir, workDir)
    const exe = join(workDir, `marked-raw${win ? '.exe' : ''}`)
    await runOk(process.execPath, [
      cli,
      'build',
      join(workDir, 'bin', 'marked.js'),
      '--no-builtin-compat',
      '--memory-stats',
      '-o',
      exe,
    ])
    const ver = spawnSync(exe, ['--version'], { cwd: workDir, encoding: 'utf8', timeout: 60000 })
    assert.equal(ver.status, 0, ver.stderr)
    assert.equal(ver.stdout, '18.4.5\n')
    assertZeroLeak(ver.stderr, 'marked raw 16-module --version')

    const exeStrict = join(workDir, `marked-raw-strict${win ? '.exe' : ''}`)
    await runOk(process.execPath, [
      cli,
      'build',
      join(workDir, 'bin', 'marked.js'),
      '--no-builtin-compat',
      '--strict-acyclic',
      '--memory-stats',
      '-o',
      exeStrict,
    ])
    const cyc = spawnSync(exeStrict, ['-s', '# cycle'], {
      cwd: workDir,
      encoding: 'utf8',
      timeout: 60000,
    })
    assert.notEqual(cyc.status, 0)
    assert.match(cyc.stderr, /cyclic reference/)
    pass(
      'marked@18.4.5 raw 16-module --no-builtin-compat build, exit(0) 0-leak & strict cycle guard',
    )
  } finally {
    rmSync(workDir, { recursive: true, force: true })
  }
}

async function verifyNpmCliWorkflows(root: string, pass: (label: string) => void): Promise<void> {
  const entry = join(
    root,
    '.jex',
    'cache',
    'npm-bench',
    'node_modules',
    'marked',
    'bin',
    'marked.js',
  )
  if (!existsSync(entry)) {
    pass('marked npm CLI 7 workflows skipped (npm cache unavailable)')
    return
  }
  const tmpRoot = join(root, '.jex', 'tmp')
  mkdirSync(tmpRoot, { recursive: true })
  const workDir = mkdtempSync(join(tmpRoot, 'marked-npm-66-'))
  try {
    const exe = join(workDir, `marked-cli${win ? '.exe' : ''}`)
    await runOk(process.execPath, [cli, 'build', entry, '--memory-stats', '-o', exe])
    verifyMarkedCliCases(workDir, entry, exe, pass)
  } finally {
    rmSync(workDir, { recursive: true, force: true })
  }
}

async function verifyExample66ZeroLeak(tmp: string, pass: (label: string) => void): Promise<void> {
  const dir = join(tmp, 'marked-cli-66-mem')
  mkdirSync(dir, { recursive: true })
  const exe = join(dir, `cli-66${win ? '.exe' : ''}`)
  await runOk(process.execPath, [
    cli,
    'build',
    'examples/c-marked-cli-66.ts',
    '--memory-stats',
    '-o',
    exe,
  ])
  const [expected, actual] = await Promise.all([
    runOk(process.execPath, ['examples/c-marked-cli-66.ts']),
    spawnAsync(exe, [], { timeout: 60000 }),
  ])
  assert.equal(actual.status, 0, actual.stderr)
  assert.equal(actual.stdout, expected)
  assertZeroLeak(actual.stderr, 'examples/c-marked-cli-66.ts')
  pass('examples/c-marked-cli-66.ts zero-leak memory & collections parity')
}

export function stage36CMarkedCli66Tests({
  tmp,
  add,
  pass,
  compare,
  checkCollections,
}: RunnerHooks): void {
  const root = resolve(import.meta.dirname, '../..')
  compare('examples/c-marked-cli-66.ts', [])
  checkCollections('tests/fixtures/c-marked-66-noarc.ts', ['--no-arc'], [[]])

  assert.throws(
    () =>
      lower('noarc-imp.ts', 'async function f() { return await import("node:path") }', {
        noArc: true,
      }),
    /Promise and async require ARC/,
  )
  assert.throws(
    () =>
      lower('noarc-stdin.ts', 'import process from "node:process"; process.stdin.resume()', {
        noArc: true,
      }),
    /process\.stdin stream requires ARC/,
  )
  assert.ok(lower('rt-ns.ts', 'namespace RuntimeNs { export const x = 1 }'))

  add(() => verifyExample66ZeroLeak(tmp, pass))
  add(() => verifyRaw16ModuleBuild(root, pass))
  add(() => verifyNpmCliWorkflows(root, pass))
}
