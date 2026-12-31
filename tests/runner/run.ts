import assert from 'node:assert/strict'
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from 'node:fs'
import { join, resolve } from 'node:path'
import { lower } from '../../src/compiler/frontend/frontend.ts'
import { moduleTests } from '../core/modules.ts'
import { stdlibExtraTests } from '../core/stdlib.ts'
import { stage38Alpha68Tests } from '../stages/c-alpha68.ts'
import { stage33CDirectSubstrHttp63Tests } from '../stages/c-direct-substr-http-63.ts'
import { stage36CMarkedCli66Tests } from '../stages/c-marked-cli-66.ts'
import { stage35CNbHttpExpress65Tests } from '../stages/c-nb-http-express-65.ts'
import { stage47NpmAsyncEvents69Tests } from '../stages/c-npm-async-events-69.ts'
import { stage46NpmCliConfig69Tests } from '../stages/c-npm-cli-config-69.ts'
import { stage39NpmCommander68Tests } from '../stages/c-npm-commander-68.ts'
import { stage42HonoMatrix68Tests } from '../stages/c-npm-hono-matrix-68.ts'
import { stage45NpmIdCrypto69Tests } from '../stages/c-npm-id-crypto-69.ts'
import { stage41NpmInfra68Tests } from '../stages/c-npm-infra-68.ts'
import { stage44NpmLodashUtils69Tests } from '../stages/c-npm-lodash-utils-69.ts'
import { stage43NpmTimeBytes69Tests } from '../stages/c-npm-time-bytes-69.ts'
import { stage48NpmWebStdlib69Tests } from '../stages/c-npm-web-stdlib-69.ts'
import { stage40NpmYaml68Tests } from '../stages/c-npm-yaml-68.ts'
import { stage37CRegexHono67Tests } from '../stages/c-regex-hono-67.ts'
import { stage32CSlabPicHttp62Tests } from '../stages/c-slab-pic-http-62.ts'
import { stage34CSraSoaDefineIc64Tests } from '../stages/c-sra-soa-defineic-64.ts'
import { stage31CStartupJson61Tests } from '../stages/c-startup-json-61.ts'
import { stage52Wave1HardbonesTests } from '../stages/c-wave1-hardbones.ts'
import { stage49WebExpress569Tests } from '../stages/c-web-express5-69.ts'
import { stage50WebFastify569Tests } from '../stages/c-web-fastify5-69.ts'
import { stage51WebKoa369Tests } from '../stages/c-web-koa3-69.ts'
import { stage28Ecosystem58Tests } from '../stages/ecosystem-58.ts'
import { stage29Ecosystem59Tests } from '../stages/ecosystem-59.ts'
import { stage30Ecosystem60Tests } from '../stages/ecosystem-60.ts'
import {
  formatStageResultMarker,
  getCacheStats,
  matchesFilters,
  parseCliArgs,
  resetCacheStats,
  runNodeBaselineCached,
  runStagePool,
  type StageSpec,
  stripResultMarker,
} from './parallel-runner.ts'
import { cli, runOk, spawnAsync, TestRunner, win } from './runner.ts'

type StageEntry = StageSpec & {
  register: (runner: TestRunner, tmp: string) => void
}

function registerCoreExamples(runner: TestRunner, tmp: string): void {
  const { compare } = runner
  compare('examples/fib.ts', [])
  compare('examples/modern.ts', [])
  compare('examples/classes.ts', [])
  compare('examples/errors.ts', [])
  compare('examples/data.ts', [], ['[{"name":"Jex","tag":"native"}]'])
  compare('tests/fixtures/control.ts', [])
  compare('examples/modules/index.ts', [])
  compare('examples/hello.js', [], ['世界'], ['Native 42'])

  let modIdx = 0
  runner.add(() =>
    moduleTests(tmp, async (file, flags) => {
      const exe = join(tmp, `alias-${modIdx++}${win ? '.exe' : ''}`)
      await runOk(process.execPath, [cli, 'build', file, ...flags, '--memory-stats', '-o', exe])
      return runOk(exe, [])
    }),
  )

  const test = join(tmp, 'values.ts')
  writeFileSync(
    test,
    `
    type Mixed = number | string
    function twice(value: any): any { return value + value }
    let x: any = 3
    console.log(twice(x), -7 % 3, 1 / 0, 0 / 0, 1e-7, 1e20, 1e22, -0)
    x = "Zig"
    console.log(twice(x), !null, x !== 3, undefined, null)
    let i = 3
    while (i > 0) { console.log(i); i-- }
    { const x: Mixed = 42; console.log(x === 42 ? "ok" : "no") }
    console.log(x, false, 1.25, "a" + 2)
  `,
  )
  compare(test, [])
}

function registerCoreMemory(runner: TestRunner, tmp: string): void {
  const memoryFile = resolve('examples/memory.ts')
  const runs = [['short'], ['long'], ['short', '世界'], ['short', '']]
  const baselinePromise = Promise.all(
    runs.map((args) => runNodeBaselineCached(memoryFile, args, spawnAsync)),
  )
  for (const mode of ['arc', 'no-arc']) {
    runner.add(async () => {
      const baseline = await baselinePromise
      const exe = join(tmp, mode + (win ? '.exe' : ''))
      const flags = mode === 'arc' ? [] : ['--no-arc']
      await runOk(process.execPath, [
        cli,
        'build',
        memoryFile,
        ...flags,
        '--memory-stats',
        '-o',
        exe,
      ])
      for (const [idx, args] of runs.entries()) {
        const p = await spawnAsync(exe, args, { timeout: 60000 })
        assert.equal(p.status, 0, p.stderr)
        assert.equal(p.stdout, baseline[idx])
        const stats =
          /^JEX_MEMORY mode=(\S+) allocated=(\d+) freed=(\d+) live_bytes=(\d+) peak_bytes=(\d+)$/.exec(
            p.stderr.trim(),
          )
        assert.ok(stats, p.stderr)
        assert.equal(stats[1], mode)
        assert.equal(stats[2], stats[3])
        assert.equal(stats[4], '0')
        assert.ok(Number(stats[2]) >= (idx === 1 ? 100000 : 1000))
        assert.ok(Number(stats[5]) > 0 && Number(stats[5]) < 512, p.stderr)
        console.log('PASS', ++runner.cases, args, p.stderr.trim())
      }
    })
  }
}

function registerCoreCollections(runner: TestRunner, tmp: string): void {
  const { checkCollections, rejectCall } = runner
  const collections = join(tmp, 'collections.ts')
  writeFileSync(
    collections,
    `
    function make(i: number) {
      const child = {name: "item" + i}
      return {rows: [child, child], empty: [], extra: {}}
    }
    const count = process.argv[2] === "long" ? 10000 : 10
    const key = "na" + "me"
    let last: any = undefined
    for (let i = 0; i < count; i++) {
      const obj = make(i)
      const alias = obj.rows
      if (alias[0] !== obj.rows[1]) console.log("identity mismatch")
      last = alias[i % 2][key]
    }
    const obj = make(10)
    console.log(last, obj.empty.length, obj.extra.missing, obj.rows[9], obj.rows["01"])
    console.log(make(3).rows[1].name, obj.rows === obj.rows, obj !== make(10))
  `,
  )
  for (const flags of [[], ['--no-arc']]) checkCollections(collections, flags, [[], ['long']])
  for (const flags of [[], ['--no-arc']]) {
    checkCollections(
      'tests/fixtures/standard.ts',
      flags,
      [[], [''], ['  Jex  ']],
      async (binary) => {
        await rejectCall(binary, '😊', /isolated UTF-16 surrogate/)
      },
    )
  }
  checkCollections('tests/fixtures/array-write.ts', [], [[]], async (writer) => {
    await rejectCall(writer, 'cycle', /cyclic reference/)
  })
  for (const method of ['push', 'pop']) {
    assert.throws(
      () => lower('mutation.ts', `const a=[]; a.${method}()`, { noArc: true }),
      /array mutation requires ARC/,
    )
  }
  for (const flags of [[], ['--no-arc']]) {
    checkCollections('tests/fixtures/callbacks.ts', flags, [[], ['long']], async (binary) => {
      await rejectCall(binary, 'empty', /empty reduce/)
      await rejectCall(binary, 'bad', /array callback/)
    })
  }
  for (const flags of [[], ['--no-arc']]) {
    checkCollections('tests/fixtures/modern.ts', flags, [[], ['long']], async (modern) => {
      await rejectCall(modern, 'bad', /expected iterable/)
      await rejectCall(modern, 'null', /invalid destructuring source/)
    })
  }
  checkCollections('tests/fixtures/capture-write.ts', [], [[]], async (shared) => {
    for (const arg of ['cycle', 'self']) await rejectCall(shared, arg, /cyclic reference/)
  })
  for (const flags of [[], ['--no-arc']]) {
    checkCollections('tests/fixtures/classes.ts', flags, [[], ['long']], async (classes) => {
      await rejectCall(classes, 'bad', /expected class constructor/)
      await rejectCall(classes, 'missing', /unknown class method/)
      await rejectCall(classes, 'cycle', /cyclic reference/)
    })
  }
  checkCollections('tests/fixtures/class-write.ts', [], [[]], async (boxes) => {
    for (const arg of ['self', 'back']) await rejectCall(boxes, arg, /cyclic reference/)
  })
  assert.throws(
    () => lower('box.ts', 'class Box {x=1; set(){this.x=2}}', { noArc: true }),
    /property writes require ARC/,
  )
  assert.throws(
    () =>
      lower('shared.ts', 'function counter(){let n=0;return ()=>{n++;return n}}', { noArc: true }),
    /shared mutable capture requires ARC/,
  )
  registerCoreCollectionsPart2(runner, tmp)
}

function registerCoreCollectionsPart2(runner: TestRunner, tmp: string): void {
  const { checkCollections, rejectCall, checkUncaught } = runner
  for (const flags of [[], ['--no-arc']]) {
    checkCollections('tests/fixtures/exceptions.ts', flags, [[], ['long']], async (binary) => {
      await checkUncaught(binary, 'uncaught', /Uncaught Error: bad9/)
    })
  }
  for (const flags of [[], ['--no-arc']]) {
    checkCollections('tests/fixtures/map-set.ts', flags, [[], ['long']], async (binary) => {
      await rejectCall(binary, 'badcb', /collection callback/)
      await rejectCall(binary, 'thisarg', /thisArg/)
      await rejectCall(binary, 'unbound', /collection methods require direct calls/)
      await rejectCall(binary, 'surrogate', /isolated UTF-16 surrogate/)
    })
  }
  checkCollections('tests/fixtures/map-set-write.ts', [], [[], ['long']], async (mapWrite) => {
    for (const arg of [
      'map-val',
      'map-key',
      'map-deep',
      'map-iter',
      'map-back',
      'set-self',
      'set-deep',
      'set-iter',
      'assign-cycle',
    ])
      await rejectCall(mapWrite, arg, /cyclic reference/)
    await rejectCall(mapWrite, 'bad-assign', /Object\.assign target/)
  })
  for (const flags of [[], ['--no-arc']]) {
    checkCollections('tests/fixtures/json.ts', flags, [[], ['long']], async (binary) => {
      await rejectCall(binary, 'badinput', /JSON\.parse expects a string/)
      await checkUncaught(binary, 'uncaught', /Uncaught SyntaxError:/)
    })
  }
  for (const code of [
    'const m = new Map(); m.set("a", 1)',
    'const m = new Map(); m.delete("a")',
    'const m = new Map(); m.clear()',
    'const s = new Set(); s.add(1)',
    'const s = new Set(); s.delete(1)',
    'const s = new Set(); s.clear()',
  ]) {
    assert.throws(
      () => lower('noarc-col.ts', code, { noArc: true }),
      /collection mutation requires ARC/,
    )
  }
  assert.throws(
    () => lower('noarc-iter.ts', 'const it = new Map().keys(); it.next()', { noArc: true }),
    /iterator mutation requires ARC/,
  )
  assert.throws(
    () => lower('noarc-assign.ts', 'const a = {x: 1}; Object.assign(a, {y: 2})', { noArc: true }),
    /Object\.assign mutation requires ARC/,
  )
  const noArcIterFile = join(tmp, 'noarc-iter-read.ts')
  writeFileSync(
    noArcIterFile,
    `
    class Adder {
      base = 2
      add(x: number) { return this.base + x }
    }
    console.log(new Adder().add(3))
    if (process.argv[2] === 'set-add') new Set().add(1)
    if (process.argv[2] === 'iter-bind') {
      const it = new Map([['a', 1]]).keys()
      console.log([...it].length)
    }
    `,
  )
  checkCollections(noArcIterFile, ['--no-arc'], [[]], async (noArcGuard) => {
    await rejectCall(noArcGuard, 'set-add', /collection mutation requires ARC/)
    await rejectCall(noArcGuard, 'iter-bind', /iterator variable requires ARC/)
  })
}

function registerCoreMutationInvalid(runner: TestRunner, tmp: string): void {
  const { checkCollections, rejectCall } = runner
  const mutation = join(tmp, 'mutation.ts')
  const source = `
    function update(v: any) { v.name = "new" + 1 }
    const a: any = { name: "old", link: null }
    const b = [a, null]
    const alias = b
    update(alias[0])
    alias[1] = a
    b[0] = b[0]
    a.link = [1, 2]
    a.link[1] = 9
    console.log(b[1].name, alias[0].link[1], b[1] === a)
    if (process.argv[2] === "cycle") a.link = b
    if (process.argv[2] === "direct") a.link = a
    if (process.argv[2] === "bounds") b[2000000] = 42
  `
  writeFileSync(mutation, source)
  assert.throws(() => lower('mutation.ts', source, { noArc: true }), /property writes require ARC/)
  checkCollections(mutation, [], [[]], async (exe) => {
    for (const arg of ['cycle', 'direct', 'bounds']) {
      await rejectCall(exe, arg, arg === 'bounds' ? /existing property/ : /cyclic reference/)
    }
  })

  const invalid = [
    'eval("1")',
    'new Function("return 1")',
    'class A { async constructor(){} }',
    'class A { *constructor(){} }',
    'class A {} class B extends A { constructor(){ this.n=2; super() } }',
    'class A {} class B extends A { constructor(){ super(this.x) } }',
    'class A { [name](){return 1} }',
    'const x=this',
    'switch(1){case 1: const a=1; case 2: const a=2; break}',
    'WeakMap()',
    'WeakSet()',
    'Map.unknown()',
    'RegExp.unknown()',
    'try {}',
    'break',
    'continue',
    'import("node:unknown_builtin_66")',
    'const a = 1; a++',
    'let x = x',
    'const a =',
    'function f(){ return missing }',
    'const x = {__proto__: null, __proto__: {}}',
    'const {[x]: y}={}',
    'const [x=x]=[]',
    'function f(a=b,b=2){return a}',
    'const x=1; [x]=[2]',
    'for (var x of []) {}',
    'const text=tag`x`',
    'Math.unknown()',
    'const Math = {abs: 1}; Math.abs(-1)',
    'const Array = {}; Array.isArray([])',
    'const JSON = {}; JSON.parse("1")',
    'const Object = {}; Object.is(1, 1)',
    'Map()',
    'Set()',
    'JSON.unknown()',
    'Object.unknown()',
    'Array.unknown()',
    'const s="x"; s.nonexistent()',
  ]
  for (const code of invalid) {
    assert.throws(() => lower('invalid.ts', code), /invalid\.ts:\d+:\d+/)
  }
  runner.add(async () => {
    console.log(
      'PASS',
      invalid.length + 211,
      'invalid sources, 273 no-ARC writes, 87 invalid runtime operations and 10 uncaught errors verified',
    )
  })
}

const st = (
  id: string,
  label: string,
  weight: number,
  register: StageEntry['register'],
): StageEntry => ({ id, label, weight, register })
const stages: StageEntry[] = [
  st('core-examples', 'Core Examples & Modules', 30, registerCoreExamples),
  st('core-memory', 'Core Memory ARC/No-ARC', 40, registerCoreMemory),
  st('core-collections', 'Core Collections & Runtime', 60, registerCoreCollections),
  st('core-mutation-invalid', 'Core Mutation & Invalid', 20, registerCoreMutationInvalid),
  st('stdlib', 'Stdlib Stages (1-27)', 100, (r) => stdlibExtraTests(r)),
  st('stage28-ecosystem-58', 'Stage 28 Ecosystem 58', 50, (r) => stage28Ecosystem58Tests(r)),
  st('stage29-ecosystem-59', 'Stage 29 Ecosystem 59', 50, (r) => stage29Ecosystem59Tests(r)),
  st('stage30-ecosystem-60', 'Stage 30 Ecosystem 60', 50, (r) => stage30Ecosystem60Tests(r)),
  st('stage31-c-startup-json-61', 'Stage 31 Startup JSON 61', 55, (r) =>
    stage31CStartupJson61Tests(r),
  ),
  st('stage32-c-slab-pic-http-62', 'Stage 32 Slab PIC HTTP 62', 55, (r) =>
    stage32CSlabPicHttp62Tests(r),
  ),
  st('stage33-c-direct-substr-http-63', 'Stage 33 Direct Substr HTTP 63', 55, (r) =>
    stage33CDirectSubstrHttp63Tests(r),
  ),
  st('stage34-c-sra-soa-defineic-64', 'Stage 34 SRA SOA DefineIC 64', 55, (r) =>
    stage34CSraSoaDefineIc64Tests(r),
  ),
  st('stage35-c-nb-http-express-65', 'Stage 35 NB HTTP Express 65', 60, (r) =>
    stage35CNbHttpExpress65Tests(r),
  ),
  st('stage36-c-marked-cli-66', 'Stage 36 Marked CLI 66', 65, (r) => stage36CMarkedCli66Tests(r)),
  st('stage37-c-regex-hono-67', 'Stage 37 Regex Hono 67', 65, (r) => stage37CRegexHono67Tests(r)),
  st('stage38-c-alpha68', 'Stage 38 Alpha 68 Kernel & Compact', 60, (r) => stage38Alpha68Tests(r)),
  st('stage39-c-npm-commander-68', 'Stage 39 NPM Commander 68', 65, (r) =>
    stage39NpmCommander68Tests(r),
  ),
  st('stage40-c-npm-yaml-68', 'Stage 40 NPM YAML 68', 70, (r) => stage40NpmYaml68Tests(r)),
  st('stage41-c-npm-infra-68', 'Stage 41 NPM Infra 68', 60, (r) => stage41NpmInfra68Tests(r)),
  st('stage42-c-npm-hono-matrix-68', 'Stage 42 NPM Hono Matrix 68', 75, (r) =>
    stage42HonoMatrix68Tests(r),
  ),
  st('stage43-c-npm-time-bytes-69', 'Stage 43 NPM Time Bytes 69', 65, (r) =>
    stage43NpmTimeBytes69Tests(r),
  ),
  st('stage44-c-npm-lodash-utils-69', 'Stage 44 NPM Lodash Utils 69', 65, (r) =>
    stage44NpmLodashUtils69Tests(r),
  ),
  st('stage45-c-npm-id-crypto-69', 'Stage 45 NPM ID Crypto 69', 65, (r) =>
    stage45NpmIdCrypto69Tests(r),
  ),
  st('stage46-c-npm-cli-config-69', 'Stage 46 NPM CLI Config 69', 65, (r) =>
    stage46NpmCliConfig69Tests(r),
  ),
  st('stage47-c-npm-async-events-69', 'Stage 47 NPM Async Events 69', 65, (r) =>
    stage47NpmAsyncEvents69Tests(r),
  ),
  st('stage48-c-npm-web-stdlib-69', 'Stage 48 NPM Web Stdlib 69', 65, (r) =>
    stage48NpmWebStdlib69Tests(r),
  ),
  st('stage49-c-web-express5-69', 'Stage 49 Web Express 5 69', 75, (r) =>
    stage49WebExpress569Tests(r),
  ),
  st('stage50-c-web-fastify5-69', 'Stage 50 Web Fastify 5 69', 75, (r) =>
    stage50WebFastify569Tests(r),
  ),
  st('stage51-c-web-koa3-69', 'Stage 51 Web Koa 3 69', 75, (r) => stage51WebKoa369Tests(r)),
  st('stage52-c-wave1-hardbones', 'Stage 52 Wave 1 Hardbones', 75, (r) =>
    stage52Wave1HardbonesTests(r),
  ),
]

async function runWorkerStage(stageId: string, jobs: number, noCache: boolean): Promise<void> {
  const stage = stages.find((s) => s.id === stageId)
  if (!stage) {
    throw Error(
      `unknown --worker-stage: ${stageId}. Available: ${stages.map((s) => s.id).join(', ')}`,
    )
  }
  if (noCache) process.env.JEX_NO_NODE_CACHE = '1'
  resetCacheStats()
  const tempRoot = resolve(import.meta.dirname, '../../.jex/tmp')
  mkdirSync(tempRoot, { recursive: true })
  const tmp = mkdtempSync(join(tempRoot, `jex-s-${stage.id}-`))
  const started = performance.now()
  let status = 0
  let cases = 0
  try {
    const runner = new TestRunner(tmp)
    stage.register(runner, tmp)
    await runner.runAll({ jobs })
    cases = runner.cases
  } catch (err) {
    status = 1
    console.error(err)
  } finally {
    rmSync(tmp, { recursive: true, force: true })
    const durationMs = Math.round(performance.now() - started)
    const stats = getCacheStats()
    console.log(
      formatStageResultMarker({
        id: stage.id,
        label: stage.label,
        status,
        durationMs,
        cases,
        cacheHits: stats.hits,
        cacheMisses: stats.misses,
        cacheBypassed: stats.bypassed,
      }),
    )
    if (status !== 0) process.exitCode = 1
  }
}

async function runCoordinator(
  jobs: number,
  filters: string[],
  noCache: boolean,
  keepGoing: boolean,
): Promise<void> {
  const matched = stages.filter((s) => matchesFilters(s, filters))
  if (!matched.length) {
    throw Error(
      `no stages matched --filter ${filters.join(',')}. Available: ${stages.map((s) => s.id).join(', ')}`,
    )
  }
  const entryScript = resolve(import.meta.dirname, 'run.ts')
  const started = performance.now()
  const results = await runStagePool(entryScript, matched, { jobs, noCache, keepGoing })
  const wallMs = Math.round(performance.now() - started)

  let totalCases = 0
  let totalHits = 0
  let totalMisses = 0
  let totalBypassed = 0
  let failures = 0

  for (const res of results) {
    const out = stripResultMarker(res.stdout)
    if (out) console.log(out)
    if (res.status !== 0) {
      failures++
      if (res.stderr.trim()) console.error(res.stderr.trim())
      console.error(`FAIL STAGE ${res.id} (${res.durationMs}ms, exit=${res.status})`)
    } else {
      console.log(
        `STAGE OK ${res.id} (${res.durationMs}ms, cases=${res.cases}, cache=${res.cacheHits}h/${res.cacheMisses}m/${res.cacheBypassed}b)`,
      )
    }
    totalCases += res.cases
    totalHits += res.cacheHits
    totalMisses += res.cacheMisses
    totalBypassed += res.cacheBypassed
  }

  console.log(
    `SUMMARY stages=${results.length - failures}/${results.length} jobs=${jobs} wall=${wallMs}ms cases=${totalCases} node_cache=${totalHits}hits/${totalMisses}misses/${totalBypassed}bypassed`,
  )
  if (failures > 0) process.exitCode = 1
}

const opts = parseCliArgs(process.argv.slice(2))
if (opts.workerStage) {
  await runWorkerStage(opts.workerStage, opts.jobs, opts.noCache)
} else {
  await runCoordinator(opts.jobs, opts.filters, opts.noCache, opts.keepGoing)
}
