import assert from 'node:assert/strict'
import { mkdirSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { lower } from '../../src/compiler/frontend/frontend.ts'
import { cli, type RunnerHooks, runOk, spawnAsync, win } from '../runner/runner.ts'

function stage16RejectTests(tmp: string) {
  const invalid = [
    'import Module from "node:module"; Module("a")',
    'import "nonexistent-npm-pkg-44"',
  ]

  for (const code of invalid) {
    assert.throws(() => lower('invalid-44.ts', code), /invalid-44\.ts:\d+:\d+/)
  }

  const noArcRejects: [string, RegExp][] = [
    [
      'import { createRequire } from "node:module"; const x = "a"; createRequire(x)',
      /runtime createRequire requires ARC/,
    ],
    [
      'import { registerHooks } from "node:module"; registerHooks({})',
      /module\.registerHooks requires ARC/,
    ],
    ['process.dlopen({}, "a.node")', /process\.dlopen requires ARC/],
    [
      'import { Worker } from "node:worker_threads"; new Worker("w.js")',
      /worker_threads\.Worker requires ARC/,
    ],
  ]
  for (const [code, pattern] of noArcRejects) {
    assert.throws(() => lower('noarc-54.ts', code, { noArc: true }), pattern)
  }

  const badCjsDir = join(tmp, 'bad-cjs-44')
  mkdirSync(badCjsDir, { recursive: true })

  const badCjs = join(badCjsDir, 'dyn.cjs')
  writeFileSync(badCjs, 'const x = "node:path"; const p = require(x); module.exports = p\n')
  assert.throws(() => lower(badCjs), /dynamic require\(\) is not supported/)

  const badCompatDir = join(tmp, 'bad-compat-44')
  mkdirSync(badCompatDir, { recursive: true })

  const badCompatApp = join(badCompatDir, 'app.ts')
  writeFileSync(badCompatApp, 'console.log(1)\n')
  writeFileSync(join(badCompatDir, 'jex.compat.json'), '{ invalid json')
  assert.throws(() => lower(badCompatApp), /invalid jex\.compat\.json/)
  writeFileSync(join(badCompatDir, 'jex.compat.json'), JSON.stringify({ overrides: { a: 123 } }))
  assert.throws(() => lower(badCompatApp), /must be a non-empty string/)
}

function writeStage16NpmProject(root: string): string {
  const write = (rel: string, content: string) => {
    const full = join(root, rel)
    mkdirSync(join(full, '..'), { recursive: true })
    writeFileSync(full, content)
    return full
  }

  write('package.json', JSON.stringify({ name: 'stage16-app', type: 'module' }))
  write(
    'node_modules/esm-math/package.json',
    JSON.stringify({
      name: 'esm-math',
      type: 'module',
      exports: {
        '.': { node: './dist/index.mjs', default: './dist/fallback.mjs' },
        './sub': './dist/sub.mjs',
      },
    }),
  )
  write(
    'node_modules/esm-math/dist/index.mjs',
    "export function triple(n) { return n * 3 }\nexport const tag = 'esm-node'\n",
  )
  write('node_modules/esm-math/dist/sub.mjs', 'export const factor = 7\n')
  write(
    'node_modules/cjs-helper/package.json',
    JSON.stringify({ name: 'cjs-helper', main: './index.js' }),
  )
  write(
    'node_modules/cjs-helper/index.js',
    "var base = 2\nexports.mul = function mul(a, b) { return a * b * base }\nexports.label = 'cjs-h'\n",
  )
  write(
    'node_modules/cjs-kit/package.json',
    JSON.stringify({ name: 'cjs-kit', main: './index.cjs' }),
  )
  write('node_modules/cjs-kit/data.json', JSON.stringify({ offset: 5, items: [1, 2, 3] }))
  write(
    'node_modules/cjs-kit/index.cjs',
    [
      "const path = require('node:path')",
      "const { mul, label } = require('cjs-helper')",
      "const data = require('./data.json')",
      'function compute(n) { return mul(n, data.items.length) + data.offset }',
      "module.exports = { compute, info: () => label + ':' + path.basename(__filename) + ':' + path.basename(__dirname) }",
      '',
    ].join('\n'),
  )
  write(
    'node_modules/@demo/scoped-pkg/package.json',
    JSON.stringify({ name: '@demo/scoped-pkg', type: 'module', main: './index.js' }),
  )
  write('node_modules/@demo/scoped-pkg/index.js', "export const scoped = 'ok-scoped'\n")

  return write(
    'app.ts',
    [
      "import { scoped } from '@demo/scoped-pkg'",
      "import kit, { compute } from 'cjs-kit'",
      "import { tag, triple } from 'esm-math'",
      "import { factor } from 'esm-math/sub'",
      "import Module, { createRequire, findPackageJSON } from 'node:module'",
      "import path from 'node:path'",
      'const req = createRequire(import.meta.url)',
      "const kitReq = req('cjs-kit')",
      "const dataReq = req('./node_modules/cjs-kit/data.json')",
      "const pathReq = req('node:path')",
      "const clean = (p: string | undefined) => (p ?? '').replace(/^\\\\\\\\\\?\\\\/, '')",
      "const scopedPkg = clean(findPackageJSON('@demo/scoped-pkg', import.meta.url))",
      "const selfPkg = clean(findPackageJSON('.', new URL(import.meta.url)))",
      "let missCode = ''",
      'try {',
      "  findPackageJSON('nonexistent-pkg-xyz', import.meta.url)",
      '} catch (e: any) {',
      '  missCode = e.code',
      '}',
      "let schemeCode = ''",
      'try {',
      "  findPackageJSON('node:fs')",
      '} catch (e: any) {',
      '  schemeCode = e.code',
      '}',
      "const rounds = process.argv[2] === 'long' ? 500 : 1",
      'let acc = 0',
      'for (let i = 0; i < rounds; i++) {',
      "  const m = new Module('id-' + i, null)",
      '  if (!(m instanceof Module)) throw new Error("not Module")',
      '  acc += compute(2) + triple(factor)',
      '}',
      'console.log([',
      '  tag,',
      '  scoped,',
      '  compute(4),',
      '  kit.compute(4),',
      '  kitReq.compute(4),',
      '  kit.info(),',
      '  dataReq.offset,',
      "  pathReq.posix.basename('/x/y.js'),",
      '  path.basename(path.dirname(scopedPkg)),',
      '  path.basename(path.dirname(selfPkg)),',
      '  missCode,',
      '  schemeCode,',
      '  acc,',
      "].join('|'))",
      '',
    ].join('\n'),
  )
}

function writeStage16CompatProject(root: string): string {
  const write = (rel: string, content: string) => {
    const full = join(root, rel)
    mkdirSync(join(full, '..'), { recursive: true })
    writeFileSync(full, content)
    return full
  }

  write('package.json', JSON.stringify({ name: 'stage16-compat', type: 'module' }))
  write(
    'node_modules/legacy-eval-pkg/package.json',
    JSON.stringify({ name: 'legacy-eval-pkg', main: './index.js' }),
  )
  write('node_modules/legacy-eval-pkg/index.js', 'module.exports = { calc: (s) => eval(s) }\n')
  write(
    'shims/legacy-eval-pkg.ts',
    "export function calc(s: string) { return 'shimmed:' + s }\nexport default { calc }\n",
  )
  write(
    'jex.compat.json',
    JSON.stringify({
      overrides: {
        'legacy-eval-pkg': './shims/legacy-eval-pkg.ts',
        'virtual-path-alias': 'node:path',
      },
    }),
  )
  return write(
    'compat-app.ts',
    [
      "import { calc } from 'legacy-eval-pkg'",
      "import p from 'virtual-path-alias'",
      "console.log(calc('42') + '|' + p.posix.join('a', 'b'))",
      '',
    ].join('\n'),
  )
}

export function stage16ModuleNpmTests({ tmp, add, pass, compare, checkCollections }: RunnerHooks) {
  stage16RejectTests(tmp)
  compare('examples/npm-module-44.ts', [])

  const npmApp = writeStage16NpmProject(join(tmp, 'stage16-npm'))
  for (const flags of [[], ['--no-arc']]) {
    checkCollections(npmApp, flags, [[], ['long']])
  }

  const compatApp = writeStage16CompatProject(join(tmp, 'stage16-compat'))
  for (const flags of [[], ['--no-arc']]) {
    add(async () => {
      const exe = join(tmp, `compat44-${flags.length ? 'noarc' : 'arc'}${win ? '.exe' : ''}`)
      await runOk(process.execPath, [
        cli,
        'build',
        compatApp,
        ...flags,
        '--memory-stats',
        '-o',
        exe,
      ])
      const res = await spawnAsync(exe, [], { timeout: 60000 })
      assert.equal(res.status, 0, res.stderr)
      assert.equal(res.stdout.trim(), 'shimmed:42|a/b')
      assert.match(res.stderr, /live_bytes=0 /)
      if (res.stderr.includes('JEX_COLLECTIONS')) {
        const m = /JEX_COLLECTIONS created=(\d+) destroyed=(\d+) peak_live=(\d+)/.exec(res.stderr)
        assert.ok(m && m[1] === m[2] && Number(m[3]) < 64, res.stderr)
      }

      pass(`jex.compat.json override ${flags.length ? '--no-arc' : 'arc'}`)
    })
  }
}
