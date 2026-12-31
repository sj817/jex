import assert from 'node:assert/strict'
import { existsSync, mkdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { satisfiesVersionRange } from '../../src/compiler/frontend/compat-config.ts'
import { lower } from '../../src/compiler/frontend/frontend.ts'
import { cli, type RunnerHooks, runOk, spawnAsync, win } from '../runner/runner.ts'

function stage17RejectTests() {
  const noArcRejects: [string, RegExp][] = [
    ['const o = { a: 1 }; const v = (o.a = 2)', /property writes require ARC/],
    ['const o = { a: 1 }; const v = (o.a += 2)', /property writes require ARC/],
    ['const o = { a: null }; const v = (o.a ??= 2)', /property writes require ARC/],
    ['const v = (process.env.JEX_TEST_45 = "1")', /process\.env writes require ARC/],
    [
      'function f() { const g = () => late; const late = 1; return g() }',
      /shared mutable capture requires ARC/,
    ],
  ]
  for (const [code, pattern] of noArcRejects) {
    assert.throws(() => lower('noarc-45.ts', code, { noArc: true }), pattern)
  }

  const invalid = [
    'const x = 1; const y = (x = 2)',
    'const x = (process.unknownProp)',
    'const x = Number.UNKNOWN_45',
    'const s = "x"; s.stillMissing45()',
  ]
  for (const code of invalid) {
    assert.throws(() => lower('invalid-45.ts', code), /invalid-45\.ts:\d+:\d+/)
  }
}

export function stage17NpmIdiomsTests({ compare, checkCollections }: RunnerHooks) {
  stage17RejectTests()
  compare('examples/npm-idioms-45.ts')
  checkCollections('tests/fixtures/npm-idioms-45.ts', [], [[], ['long']])
  for (const flags of [[], ['--no-arc']]) {
    checkCollections('tests/fixtures/npm-idioms-45-noarc.ts', flags, [[], ['long']])
  }
}

function testSemverMatcher() {
  assert.equal(satisfiesVersionRange('1.2.3', '*'), true)
  assert.equal(satisfiesVersionRange('1.2.3', '1.2.3'), true)
  assert.equal(satisfiesVersionRange('1.2.4', '1.2.3'), false)
  assert.equal(satisfiesVersionRange('1.5.0', '^1.2.0'), true)
  assert.equal(satisfiesVersionRange('2.0.0', '^1.2.0'), false)
  assert.equal(satisfiesVersionRange('0.2.5', '^0.2.1'), true)
  assert.equal(satisfiesVersionRange('0.3.0', '^0.2.1'), false)
  assert.equal(satisfiesVersionRange('1.2.9', '~1.2.3'), true)
  assert.equal(satisfiesVersionRange('1.3.0', '~1.2.3'), false)
  assert.equal(satisfiesVersionRange('2.4.1', '>=2.0.0 <3.0.0'), true)
  assert.equal(satisfiesVersionRange('3.0.0', '>=2.0.0 <3.0.0'), false)
  assert.equal(satisfiesVersionRange('4.0.0', '^1.0.0 || >=3.5.0'), true)
}

function testPackageDiagnosticsAndCompatV2(tmp: string) {
  const root = join(tmp, 'pkg-diag-46')
  const wrapDir = join(root, 'node_modules', 'wrapper-pkg')
  const brokenDir = join(root, 'node_modules', '@acme', 'broken-pkg')
  mkdirSync(wrapDir, { recursive: true })
  mkdirSync(brokenDir, { recursive: true })
  writeFileSync(
    join(wrapDir, 'package.json'),
    JSON.stringify({ name: 'wrapper-pkg', version: '2.1.0', type: 'module', main: 'index.js' }),
  )
  writeFileSync(join(wrapDir, 'index.js'), "export { boom } from '@acme/broken-pkg'\n")
  writeFileSync(
    join(brokenDir, 'package.json'),
    JSON.stringify({ name: '@acme/broken-pkg', version: '1.4.2', type: 'module', main: 'bad.js' }),
  )
  writeFileSync(join(brokenDir, 'bad.js'), 'export function boom() { return eval("1") }\n')
  const entry = join(root, 'app.ts')
  writeFileSync(entry, "import { boom } from 'wrapper-pkg'\nconsole.log(boom())\n")

  assert.throws(
    () => lower(entry),
    (err: unknown) => {
      const msg = err instanceof Error ? err.message : String(err)
      assert.match(msg, /package: @acme\/broken-pkg@1\.4\.2/)
      assert.match(
        msg,
        /chain: app\.ts -> wrapper-pkg@2\.1\.0\/index\.js -> @acme\/broken-pkg@1\.4\.2\/bad\.js/,
      )
      assert.match(msg, /hint: add an override for "@acme\/broken-pkg" in jex\.compat\.json/)
      return true
    },
  )

  // Version mismatch skips override and annotates compat reason in diagnostic
  writeFileSync(
    join(root, 'jex.compat.json'),
    JSON.stringify({
      overrides: {
        '@acme/broken-pkg': {
          target: './shim.ts',
          versions: '>=9.0.0',
          platforms: [process.platform],
          notes: 'v9 only',
        },
      },
    }),
  )
  assert.throws(
    () => lower(entry),
    (err: unknown) => {
      const msg = err instanceof Error ? err.message : String(err)
      assert.match(msg, /compat: override for "@acme\/broken-pkg" targets versions ">=9\.0\.0"/)
      return true
    },
  )

  // Invalid v2 config errors cleanly
  const badCfgDir = join(tmp, 'bad-compat-46')
  mkdirSync(badCfgDir, { recursive: true })
  writeFileSync(
    join(badCfgDir, 'jex.compat.json'),
    JSON.stringify({ overrides: { foo: { versions: '^1.0.0' } } }),
  )
  const badEntry = join(badCfgDir, 'index.ts')
  writeFileSync(badEntry, 'console.log(1)\n')
  assert.throws(() => lower(badEntry), /requires a non-empty "target" string/)
}

export function stage18CircularAndCompatTests({ tmp, add, pass, compare }: RunnerHooks) {
  testSemverMatcher()
  testPackageDiagnosticsAndCompatV2(tmp)
  compare('examples/circular-compat-46/index.ts')

  add(async () => {
    // Verify circular example in --no-arc mode too with zero leaks
    const circExe = join(tmp, `circ-46-noarc${win ? '.exe' : ''}`)
    await runOk(process.execPath, [
      cli,
      'build',
      'examples/circular-compat-46/index.ts',
      '--no-arc',
      '--memory-stats',
      '-o',
      circExe,
    ])
    const circOut = await runOk(circExe, [])
    assert.equal(circOut, 'true true false E/O:true O/E:true 14 12\n')
    pass('circular ESM live bindings --no-arc build')

    // Verify jex.compat.json v2 structured override works end-to-end in both ARC and --no-arc
    const dir = join(tmp, 'compat-v2-46')
    const pkgDir = join(dir, 'node_modules', 'demo-v2-pkg')
    mkdirSync(pkgDir, { recursive: true })
    writeFileSync(
      join(pkgDir, 'package.json'),
      JSON.stringify({ name: 'demo-v2-pkg', version: '2.3.1', type: 'module', main: 'index.js' }),
    )
    writeFileSync(join(pkgDir, 'index.js'), 'export default () => eval("bad")\n')
    writeFileSync(join(dir, 'shim.ts'), 'export default (s: string) => "v2-shim:" + s\n')
    writeFileSync(
      join(dir, 'jex.compat.json'),
      JSON.stringify({
        overrides: {
          'demo-v2-pkg': {
            target: './shim.ts',
            versions: '^2.0.0',
            platforms: [process.platform],
            notes: 'native replacement',
          },
        },
      }),
    )
    const app = join(dir, 'index.ts')
    writeFileSync(app, "import fn from 'demo-v2-pkg'\nconsole.log(fn('ok'))\n")
    for (const [label, flags] of [
      ['arc', []],
      ['--no-arc', ['--no-arc']],
    ] as const) {
      const exe = join(dir, `app-${label}${win ? '.exe' : ''}`)
      await runOk(process.execPath, [cli, 'build', app, ...flags, '--memory-stats', '-o', exe])
      assert.equal(await runOk(exe, []), 'v2-shim:ok\n')
      pass(`jex.compat.json v2 structured override ${label}`)
    }
  })
}

export function stage19VarArgsCjsTests({ tmp, add, pass, compare, checkCollections }: RunnerHooks) {
  compare('examples/npm-var-args-47.ts')
  for (const flags of [[], ['--no-arc']]) {
    checkCollections('tests/fixtures/npm-var-args-47.ts', flags, [[], ['long']])
  }

  for (const code of [
    'class A {} class B extends A { constructor() { const x = 1 } }',
    'class A {} class B extends A { constructor() { const x = this.y; super() } }',
    'Math.notAMethod47()',
    'const x = Math.NOT_A_CONST_47',
  ]) {
    assert.throws(() => lower('invalid-47.ts', code), /invalid-47\.ts:\d+:\d+/)
  }

  add(async () => {
    const dir = join(tmp, 'cjs-try-req-47')
    mkdirSync(dir, { recursive: true })
    writeFileSync(
      join(dir, 'helper.cjs'),
      `
var loaded = 'none'
try {
  loaded = require('nonexistent-optional-dep-47')
} catch (err) {
  loaded = err.code
}
var items = [10, 20]
var sum = 0
for (var i = 0; i < items.length; i++) {
  var module = items[i]
  sum += module
}
exports.info = loaded + ':' + sum + ':' + i
;(function () {
  this.tagged = 'ok'
}).call(this)
`,
    )
    const entry = join(dir, 'index.ts')
    writeFileSync(entry, "import h from './helper.cjs'\nconsole.log(h.info, h.tagged)\n")
    const exe = join(dir, `cjs47${win ? '.exe' : ''}`)
    await runOk(process.execPath, [cli, 'build', entry, '--memory-stats', '-o', exe])
    assert.equal(await runOk(exe, []), 'MODULE_NOT_FOUND:30:2 ok\n')
    pass('CJS optional try-require, var module & top-level this')
  })
}

export function stage20FnPropsProtoTests({
  compare,
  checkCollections,
  rejectCall,
  checkUncaught,
}: RunnerHooks) {
  compare('examples/fn-props-proto-48.ts')
  for (const flags of [[], ['--no-arc']]) {
    checkCollections('tests/fixtures/fn-props-proto-48-noarc.ts', flags, [[], ['long']])
  }
  checkCollections('tests/fixtures/fn-props-proto-48.ts', [], [[], ['long']], async (bin) => {
    await rejectCall(bin, 'fn-cycle', /cyclic reference/)
    await rejectCall(bin, 'assign-cycle', /cyclic reference/)
    await checkUncaught(bin, 'proto-cycle', /Uncaught TypeError: Cyclic __proto__/)
  })
}

export function stage21WebIdiomsTests({ compare, checkCollections, rejectCall }: RunnerHooks) {
  compare('examples/web-idioms-49.ts')
  for (const flags of [[], ['--no-arc']]) {
    checkCollections('tests/fixtures/web-idioms-49-noarc.ts', flags, [[], ['long']])
  }
  checkCollections('tests/fixtures/web-idioms-49.ts', [], [[], ['long']], async (bin) => {
    await rejectCall(bin, 'class-self', /cyclic reference/)
    await rejectCall(bin, 'self-fn-cycle', /cyclic reference/)
  })
}

export function stage22RouteATests({ tmp, add, pass, compare, checkCollections }: RunnerHooks) {
  compare('examples/fullstack-api-50.ts')
  checkCollections('tests/fixtures/route-a-compat-50.ts', [], [[], ['long']])
  for (const flags of [[], ['--no-arc']]) {
    checkCollections('tests/fixtures/route-a-compat-50-noarc.ts', flags, [[], ['long']])
  }

  add(async () => {
    // Verify built-in compat/ resolves debug & depd zero-config, user jex.compat.json overrides it,
    // and --no-builtin-compat disables built-in compat cleanly.
    const dir = join(tmp, 'builtin-compat-50')
    const pkgDir = join(dir, 'node_modules', 'depd')
    mkdirSync(pkgDir, { recursive: true })
    writeFileSync(
      join(pkgDir, 'package.json'),
      JSON.stringify({ name: 'depd', version: '2.0.0', main: 'index.js' }),
    )
    writeFileSync(join(pkgDir, 'index.js'), 'module.exports = function () { return eval("bad") }\n')
    const app = join(dir, 'app.ts')
    writeFileSync(
      app,
      "import depd from 'depd'\nconst d = depd('demo')\nconsole.log(typeof d, d._namespace)\n",
    )

    // 1. Default: built-in compat/depd.ts handles it cleanly with 0 leaks
    const exe1 = join(dir, `builtin${win ? '.exe' : ''}`)
    await runOk(process.execPath, [cli, 'build', app, '--memory-stats', '-o', exe1])
    assert.equal(await runOk(exe1, []), 'function demo\n')
    pass('built-in compat/ zero-config override')

    // 2. --no-builtin-compat disables built-in compat/ so the raw node_modules eval() rejects
    assert.throws(() => lower(app, undefined, { builtinCompat: false }), /eval/)
    pass('--no-builtin-compat opt-out')

    // 3. User project jex.compat.json takes precedence over built-in compat/
    writeFileSync(
      join(dir, 'user-depd.ts'),
      'export default function (ns: string) { const f = () => {}; f._namespace = "user:" + ns; return f }\n',
    )
    writeFileSync(
      join(dir, 'jex.compat.json'),
      JSON.stringify({ overrides: { depd: { target: './user-depd.ts', exact: true } } }),
    )
    const exe2 = join(dir, `user-override${win ? '.exe' : ''}`)
    await runOk(process.execPath, [cli, 'build', app, '--memory-stats', '-o', exe2])
    assert.equal(await runOk(exe2, []), 'function user:demo\n')
    pass('user jex.compat.json overrides built-in compat/')
  })
}

export function stage23RouteBAndGreenTests({ compare, checkCollections }: RunnerHooks) {
  compare('examples/perf-native-51.ts')
  for (const flags of [[], ['--no-arc']]) {
    checkCollections('tests/fixtures/perf-native-51.ts', flags, [[], ['long']])
  }
  checkCollections('tests/fixtures/green-wave1-51.ts', [], [[], ['long']])
}

export function stage24Wave2GreenTests({ tmp, add, pass, checkCollections }: RunnerHooks) {
  checkCollections('tests/fixtures/green-wave2-52.ts', [], [[], ['long']])
  for (const flags of [[], ['--no-arc']]) {
    checkCollections('tests/fixtures/green-wave2-52-noarc.ts', flags, [[], ['long']])
  }
  add(async () => {
    const exe = join(tmp, `wave2-native${win ? '.exe' : ''}`)
    await runOk(process.execPath, [
      cli,
      'build',
      'tests/fixtures/green-wave2-52-native.ts',
      '--memory-stats',
      '-o',
      exe,
    ])
    const mainOut = await runOk(exe, ['main'])
    assert.equal(
      mainOut,
      'NATIVE_52_OK true false 4 ESC[3;5H|ESC[2CESC[1A|ESC[2K|ESC[0J true fs:ping true 4 UNREF_TIMER_OK false\n',
    )
    const t0 = Date.now()
    const unrefOut = await runOk(exe, ['unref-timer'])
    assert.equal(unrefOut, 'UNREF_TIMER_OK false\n')
    assert.ok(Date.now() - t0 < 5000, 'unref timer should exit promptly')

    const marker = join(tmp, `detached-marker-${process.pid}.txt`)
    rmSync(marker, { force: true })
    const t1 = Date.now()
    const detOut = await runOk(exe, ['detached-unref', marker])
    assert.equal(detOut, 'DETACHED_OK true 3\n')
    assert.ok(Date.now() - t1 < 5000, 'detached+unref parent should exit promptly')
    const deadline = Date.now() + 3000
    while (!existsSync(marker) && Date.now() < deadline) {
      await new Promise((r) => setTimeout(r, 40))
    }
    assert.equal(readFileSync(marker, 'utf8'), 'survived-52')
    rmSync(marker, { force: true })
    pass('Wave-2 native tty/UDS/unref-timer/detached+multi-FD ARC')

    const noArcExe = join(tmp, `wave2-native-noarc${win ? '.exe' : ''}`)
    const noArcSrc = join(tmp, 'wave2-tty-noarc.ts')
    writeFileSync(
      noArcSrc,
      [
        "import tty from 'node:tty'",
        'const rs = new tty.ReadStream(0)',
        'const ws = new tty.WriteStream(1)',
        'const win = ws.getWindowSize()',
        "console.log('TTY_NOARC_OK', rs instanceof tty.ReadStream, ws instanceof tty.WriteStream, rs.isRaw, win.length === 2, ws.getColorDepth({ NO_COLOR: '1' }), ws.getColorDepth({ FORCE_COLOR: '3' }), ws.hasColors(16, { NO_COLOR: '1' }), ws.hasColors(256, { FORCE_COLOR: '2' }))",
        '',
      ].join('\n'),
    )
    await runOk(process.execPath, [
      cli,
      'build',
      noArcSrc,
      '--no-arc',
      '--memory-stats',
      '-o',
      noArcExe,
    ])
    assert.equal(await runOk(noArcExe, []), 'TTY_NOARC_OK true true false true 1 24 false true\n')
    pass('Wave-2 native tty.ReadStream/WriteStream --no-arc')
  })
}

export function stage25Wave3GreenTests({ tmp, add, pass, checkCollections }: RunnerHooks) {
  checkCollections('tests/fixtures/green-wave3-53.ts', [], [[], ['long']])
  for (const flags of [[], ['--no-arc']]) {
    checkCollections('tests/fixtures/green-wave3-53-noarc.ts', flags, [[], ['long']])
  }
  add(async () => {
    const file = 'tests/fixtures/green-wave3-53-testconc.ts'
    const exe = join(tmp, `wave3-testconc${win ? '.exe' : ''}`)
    await runOk(process.execPath, [cli, 'build', file, '--memory-stats', '-o', exe])
    const traceLine = (s: string) => s.split(/\r?\n/).find((l) => l.startsWith('TRACE:'))
    const [nPass, jPass] = await Promise.all([
      spawnAsync(process.execPath, [file, 'pass'], { timeout: 30000 }),
      spawnAsync(exe, ['pass'], { timeout: 30000 }),
    ])
    assert.equal(nPass.status, 0, nPass.stderr)
    assert.equal(jPass.status, 0, jPass.stderr)
    assert.equal(traceLine(jPass.stdout), traceLine(nPass.stdout))
    assert.equal(traceLine(jPass.stdout), 'TRACE:2|true|1|fast,med,slow')
    assert.match(jPass.stderr, /live_bytes=0 /)
    const m1 = /JEX_COLLECTIONS created=(\d+) destroyed=(\d+) peak_live=(\d+)/.exec(jPass.stderr)
    assert.ok(m1 && m1[1] === m1[2] && Number(m1[3]) < 64, jPass.stderr)
    pass(`Wave-3 node:test concurrency ${m1[0]}`)

    const [nTo, jTo] = await Promise.all([
      spawnAsync(process.execPath, [file, 'timeout'], { timeout: 30000 }),
      spawnAsync(exe, ['timeout'], { timeout: 30000 }),
    ])
    assert.equal(nTo.status, 1, nTo.stderr)
    assert.equal(jTo.status, 1, jTo.stderr)
    assert.equal(traceLine(jTo.stdout), traceLine(nTo.stdout))
    assert.match(jTo.stderr, /live_bytes=0 /)
    const m2 = /JEX_COLLECTIONS created=(\d+) destroyed=(\d+) peak_live=(\d+)/.exec(jTo.stderr)
    assert.ok(m2 && m2[1] === m2[2] && Number(m2[3]) < 64, jTo.stderr)
    pass(`Wave-3 node:test timeout ${m2[0]}`)
  })
}

const demoNapiC = `
#include <stddef.h>
#include <stdint.h>
#include <string.h>
#ifdef _WIN32
#include <windows.h>
static void* get_sym(const char* name) { return (void*)GetProcAddress(GetModuleHandleA(NULL), name); }
#define EXPORT __declspec(dllexport)
#else
#include <dlfcn.h>
static void* get_sym(const char* name) { return dlsym(RTLD_DEFAULT, name); }
#define EXPORT __attribute__((visibility("default")))
#endif
typedef void* napi_env;
typedef void* napi_value;
typedef void* napi_callback_info;
typedef int napi_status;
typedef napi_value (*napi_callback)(napi_env, napi_callback_info);
static napi_status (*p_get_cb_info)(napi_env, napi_callback_info, size_t*, napi_value*, napi_value*, void**);
static napi_status (*p_get_int32)(napi_env, napi_value, int32_t*);
static napi_status (*p_create_int32)(napi_env, int32_t, napi_value*);
static napi_status (*p_get_str)(napi_env, napi_value, char*, size_t, size_t*);
static napi_status (*p_create_str)(napi_env, const char*, size_t, napi_value*);
static napi_status (*p_get_buf)(napi_env, napi_value, void**, size_t*);
static napi_status (*p_create_fn)(napi_env, const char*, size_t, napi_callback, void*, napi_value*);
static napi_status (*p_set_prop)(napi_env, napi_value, const char*, napi_value);
static napi_value fn_add(napi_env env, napi_callback_info info) {
  size_t argc = 2; napi_value argv[2]; p_get_cb_info(env, info, &argc, argv, NULL, NULL);
  int32_t a = 0, b = 0; p_get_int32(env, argv[0], &a); p_get_int32(env, argv[1], &b);
  napi_value out = NULL; p_create_int32(env, a + b, &out); return out;
}
static napi_value fn_greet(napi_env env, napi_callback_info info) {
  size_t argc = 1; napi_value argv[1]; p_get_cb_info(env, info, &argc, argv, NULL, NULL);
  char name[64]; size_t len = 0; p_get_str(env, argv[0], name, sizeof(name), &len);
  char buf[96] = "hello "; memcpy(buf + 6, name, len); buf[6 + len] = 0;
  napi_value out = NULL; p_create_str(env, buf, 6 + len, &out); return out;
}
static napi_value fn_sum_buf(napi_env env, napi_callback_info info) {
  size_t argc = 1; napi_value argv[1]; p_get_cb_info(env, info, &argc, argv, NULL, NULL);
  void* data = NULL; size_t len = 0; p_get_buf(env, argv[0], &data, &len);
  int32_t sum = 0; for (size_t i = 0; i < len; i++) sum += ((uint8_t*)data)[i];
  napi_value out = NULL; p_create_int32(env, sum, &out); return out;
}
EXPORT napi_value napi_register_module_v1(napi_env env, napi_value exports) {
  p_get_cb_info = get_sym("napi_get_cb_info"); p_get_int32 = get_sym("napi_get_value_int32");
  p_create_int32 = get_sym("napi_create_int32"); p_get_str = get_sym("napi_get_value_string_utf8");
  p_create_str = get_sym("napi_create_string_utf8"); p_get_buf = get_sym("napi_get_buffer_info");
  p_create_fn = get_sym("napi_create_function"); p_set_prop = get_sym("napi_set_named_property");
  napi_value f1, f2, f3;
  p_create_fn(env, "add", 3, fn_add, NULL, &f1); p_set_prop(env, exports, "add", f1);
  p_create_fn(env, "greet", 5, fn_greet, NULL, &f2); p_set_prop(env, exports, "greet", f2);
  p_create_fn(env, "sumBuf", 6, fn_sum_buf, NULL, &f3); p_set_prop(env, exports, "sumBuf", f3);
  return exports;
}
`

export function stage26Wave4GreenTests({ tmp, add, pass, checkCollections }: RunnerHooks) {
  checkCollections('tests/fixtures/green-wave4-54.ts', [], [[], ['long']])
  for (const flags of [[], ['--no-arc']]) {
    checkCollections('tests/fixtures/green-wave4-54-noarc.ts', flags, [[], ['long']])
  }
  add(async () => {
    const file = 'tests/fixtures/green-wave4-54-handle.ts'
    const exe = join(tmp, `wave4-handle${win ? '.exe' : ''}`)
    const addonC = join(tmp, 'wave4-napi.c')
    const addonNode = join(tmp, 'wave4-napi.node')
    writeFileSync(addonC, demoNapiC)
    await Promise.all([
      runOk('zig', ['cc', '-shared', '-O2', addonC, '-o', addonNode]),
      runOk(process.execPath, [cli, 'build', file, '--memory-stats', '-o', exe]),
    ])
    for (const [label, args] of [
      ['handle passing', []],
      ['N-API dlopen', ['dlopen', addonNode]],
    ] as const) {
      const [nr, jr] = await Promise.all([
        spawnAsync(process.execPath, [file, ...args], { timeout: 30000 }),
        spawnAsync(exe, [...args], { timeout: 30000 }),
      ])
      assert.equal(nr.status, 0, nr.stderr)
      assert.equal(jr.status, 0, jr.stderr)
      assert.equal(jr.stdout, nr.stdout)
      for (const m of jr.stderr.matchAll(/allocated=(\d+) freed=(\d+) live_bytes=(\d+)/g)) {
        assert.equal(m[1], m[2], jr.stderr)
        assert.equal(m[3], '0', jr.stderr)
      }
      for (const m of jr.stderr.matchAll(/created=(\d+) destroyed=(\d+) peak_live=(\d+)/g)) {
        assert.equal(m[1], m[2], jr.stderr)
        assert.ok(Number(m[3]) < 64, jr.stderr)
      }
      pass(`Wave-4 ${label}`)
    }
  })
}

export function stage27MultiVersionCompatTests({ tmp, add, pass }: RunnerHooks) {
  add(async () => {
    const base = join(tmp, 'semver-multi-57')
    for (const [sub, ver, expectOut] of [
      ['v4', '4.21.2', 'shim-v4\n'],
      ['v5', '5.3.0', 'shim-v5\n'],
      ['v3', '3.1.0', 'raw-v3\n'],
    ] as const) {
      const dir = join(base, sub)
      const pkg = join(dir, 'node_modules', 'demo-fw')
      mkdirSync(pkg, { recursive: true })
      writeFileSync(
        join(pkg, 'package.json'),
        JSON.stringify({ name: 'demo-fw', version: ver, main: 'index.js' }),
      )
      writeFileSync(join(pkg, 'index.js'), "module.exports = 'raw-v3'\n")
      writeFileSync(join(dir, 'fw4.ts'), "export default 'shim-v4'\n")
      writeFileSync(join(dir, 'fw5.ts'), "export default 'shim-v5'\n")
      writeFileSync(
        join(dir, 'jex.compat.json'),
        JSON.stringify({
          overrides: {
            'demo-fw': [
              { target: './fw5.ts', versions: '5.x', exact: true },
              { target: './fw4.ts', versions: '4.0.0 - 4.99.99', exact: true },
            ],
          },
        }),
      )
      const app = join(dir, 'app.ts')
      writeFileSync(app, "import fw from 'demo-fw'\nconsole.log(fw)\n")
      const exe = join(dir, `app${win ? '.exe' : ''}`)
      await runOk(process.execPath, [cli, 'build', app, '--memory-stats', '-o', exe])
      assert.equal(await runOk(exe, []), expectOut)
    }

    // Built-in commander compat zero-config test
    const cmdDir = join(base, 'commander-15')
    const cmdPkg = join(cmdDir, 'node_modules', 'commander')
    mkdirSync(cmdPkg, { recursive: true })
    writeFileSync(
      join(cmdPkg, 'package.json'),
      JSON.stringify({ name: 'commander', version: '15.1.0', main: 'index.js' }),
    )
    writeFileSync(join(cmdPkg, 'index.js'), 'module.exports = eval("bad")\n')
    const cmdApp = join(cmdDir, 'cli.ts')
    writeFileSync(
      cmdApp,
      "import { Command } from 'commander'\nconst p = new Command().name('jex')\nlet got = ''\np.option('-v, --verbose').command('serve <port>').action((port: unknown) => { got = String(port) })\np.parse(['node', 'jex', '--verbose', 'serve', '9000'])\nconsole.log(p.opts().verbose, got)\n",
    )
    const cmdExe = join(cmdDir, `cli${win ? '.exe' : ''}`)
    await runOk(process.execPath, [cli, 'build', cmdApp, '--memory-stats', '-o', cmdExe])
    assert.equal(await runOk(cmdExe, []), 'true 9000\n')
    pass('SemVer multi-version jex.compat.json array dispatch & built-in commander@15')
  })
}
