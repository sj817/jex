import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { mkdirSync, mkdtempSync, readdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { join, resolve } from 'node:path'
import { lower } from '../src/frontend.ts'
import { moduleTests } from './modules.ts'
import { stdlibExtraTests } from './stdlib.ts'

const tempRoot = resolve(import.meta.dirname, '../.jex/tmp')
mkdirSync(tempRoot, { recursive: true })
const tmp = mkdtempSync(join(tempRoot, 'jex test '))
const win = process.platform === 'win32'
const cli = resolve(import.meta.dirname, '../jex.ts')
function run(exe: string, args: string[], opts: { cwd?: string; env?: NodeJS.ProcessEnv } = {}) {
  const p = spawnSync(exe, args, { encoding: 'utf8', windowsHide: true, timeout: 240000, ...opts })
  if (p.error) throw p.error
  assert.equal(p.status, 0, p.stderr)
  return p.stdout
}

try {
  let cases = 0
  function compare(file: string, ...inputs: string[][]) {
    file = resolve(file)
    const dir = join(tmp, `isolated ${cases}`)
    mkdirSync(dir)
    const exe = join(dir, win ? 'test.exe' : 'test')
    run(process.execPath, [cli, 'build', file, '-o', exe])
    assert.equal(readdirSync(dir).length, 1)
    if (win) {
      const bytes = readFileSync(exe)
      assert.equal(bytes.toString('ascii', 0, 2), 'MZ')
      const pe = bytes.readUInt32LE(60)
      assert.equal(bytes.readUInt32LE(pe), 0x4550)
      assert.doesNotMatch(bytes.toString('latin1'), /(?:node|v8|libnode)\.dll/i)
    }
    for (const args of inputs) {
      const expected = run(process.execPath, [file, ...args])
      const actual = run(exe, args, {
        cwd: dir,
        env: win ? { SystemRoot: process.env.SystemRoot, PATH: '' } : { PATH: '' },
      })
      assert.equal(actual, expected)
      console.log('PASS', ++cases, JSON.stringify(actual.trim()))
    }
  }
  compare('examples/fib.ts', [])
  compare('examples/modern.ts', [])
  compare('examples/classes.ts', [])
  compare('examples/errors.ts', [])
  compare('examples/data.ts', [], ['[{"name":"Jex","tag":"native"}]'])
  compare('tests/fixtures/control.ts', [])
  compare('examples/modules/index.ts', [])
  moduleTests(tmp, (file, flags) => {
    const exe = join(tmp, `alias${win ? '.exe' : ''}`)
    run(process.execPath, [cli, 'build', file, ...flags, '--memory-stats', '-o', exe])
    return run(exe, [])
  })
  compare('examples/hello.js', [], ['世界'], ['Native 42'])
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
  // Read counters from stderr so native stdout still has to match Node exactly.
  const memoryFile = resolve('examples/memory.ts')
  const runs = [['short'], ['long'], ['short', '世界'], ['short', '']]
  const baseline = runs.map((args) => run(process.execPath, [memoryFile, ...args]))
  for (const mode of ['arc', 'no-arc']) {
    const exe = join(tmp, mode + (win ? '.exe' : ''))
    const flags = mode === 'arc' ? [] : ['--no-arc']
    run(process.execPath, [cli, 'build', memoryFile, ...flags, '--memory-stats', '-o', exe])
    for (const [idx, args] of runs.entries()) {
      const p = spawnSync(exe, args, { encoding: 'utf8', windowsHide: true, timeout: 60000 })
      assert.equal(p.status, 0, p.error?.message ?? p.stderr)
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
      console.log('PASS', ++cases, args, p.stderr.trim())
    }
  }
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
  function checkCollections(file: string, flags: string[], inputs: string[][]) {
    const exe = join(tmp, `collections${win ? '.exe' : ''}`)
    run(process.execPath, [cli, 'build', file, ...flags, '--memory-stats', '-o', exe])
    for (const args of inputs) {
      const p = spawnSync(exe, args, { encoding: 'utf8', windowsHide: true, timeout: 60000 })
      assert.equal(p.status, 0, p.error?.message ?? p.stderr)
      assert.equal(p.stdout, run(process.execPath, [file, ...args]))
      const stats = /JEX_COLLECTIONS created=(\d+) destroyed=(\d+) peak_live=(\d+)/.exec(p.stderr)
      assert.ok(stats, p.stderr)
      assert.equal(stats[1], stats[2])
      assert.ok(Number(stats[3]) > 0 && Number(stats[3]) < 64, p.stderr)
      console.log('PASS', ++cases, flags, args, stats[0])
    }
    return exe
  }
  for (const flags of [[], ['--no-arc']]) checkCollections(collections, flags, [[], ['long']])
  for (const flags of [[], ['--no-arc']]) {
    const binary = checkCollections('tests/fixtures/standard.ts', flags, [[], [''], ['  Jex  ']])
    const lone = spawnSync(binary, ['😊'], { encoding: 'utf8', windowsHide: true, timeout: 10000 })
    assert.equal(lone.status, 2)
    assert.match(lone.stderr, /isolated UTF-16 surrogate/)
  }
  const writer = checkCollections('tests/fixtures/array-write.ts', [], [[]])
  const loop = spawnSync(writer, ['cycle'], { encoding: 'utf8', windowsHide: true, timeout: 10000 })
  assert.equal(loop.status, 2)
  assert.match(loop.stderr, /cyclic reference/)
  for (const method of ['push', 'pop']) {
    assert.throws(
      () => lower('mutation.ts', `const a=[]; a.${method}()`, { noArc: true }),
      /array mutation requires ARC/,
    )
  }
  function rejectCall(binary: string, arg: string, reason: RegExp) {
    const p = spawnSync(binary, [arg], { encoding: 'utf8', windowsHide: true, timeout: 10000 })
    assert.equal(p.status, 2, p.stderr)
    assert.match(p.stderr, reason)
  }
  for (const flags of [[], ['--no-arc']]) {
    const binary = checkCollections('tests/fixtures/callbacks.ts', flags, [[], ['long']])
    rejectCall(binary, 'empty', /empty reduce/)
    rejectCall(binary, 'bad', /array callback/)
  }
  for (const flags of [[], ['--no-arc']]) {
    const modern = checkCollections('tests/fixtures/modern.ts', flags, [[], ['long']])
    rejectCall(modern, 'bad', /expected iterable/)
    rejectCall(modern, 'null', /invalid destructuring source/)
  }
  const shared = checkCollections('tests/fixtures/capture-write.ts', [], [[]])
  for (const arg of ['cycle', 'self']) rejectCall(shared, arg, /cyclic reference/)
  for (const flags of [[], ['--no-arc']]) {
    const classes = checkCollections('tests/fixtures/classes.ts', flags, [[], ['long']])
    rejectCall(classes, 'bad', /expected class constructor/)
    rejectCall(classes, 'missing', /unknown class method/)
    rejectCall(classes, 'unbound', /class methods require direct calls/)
    rejectCall(classes, 'cycle', /cyclic reference/)
  }
  const boxes = checkCollections('tests/fixtures/class-write.ts', [], [[]])
  for (const arg of ['self', 'back']) rejectCall(boxes, arg, /cyclic reference/)
  assert.throws(
    () => lower('box.ts', 'class Box {x=1; set(){this.x=2}}', { noArc: true }),
    /property writes require ARC/,
  )
  assert.throws(
    () =>
      lower('shared.ts', 'function counter(){let n=0;return ()=>{n++;return n}}', { noArc: true }),
    /shared mutable capture requires ARC/,
  )
  for (const flags of [[], ['--no-arc']]) {
    const binary = checkCollections('tests/fixtures/exceptions.ts', flags, [[], ['long']])
    const p = spawnSync(binary, ['uncaught'], {
      encoding: 'utf8',
      windowsHide: true,
      timeout: 10000,
    })
    assert.equal(p.status, 1, p.stderr)
    assert.match(p.stderr, /Uncaught Error: bad9/)
    assert.match(p.stderr, /live_bytes=0 /)
    assert.match(p.stderr, /JEX_COLLECTIONS created=(\d+) destroyed=\1 /)
  }
  for (const flags of [[], ['--no-arc']]) {
    const binary = checkCollections('tests/fixtures/map-set.ts', flags, [[], ['long']])
    rejectCall(binary, 'badcb', /collection callback/)
    rejectCall(binary, 'thisarg', /thisArg/)
    rejectCall(binary, 'unbound', /collection methods require direct calls/)
    rejectCall(binary, 'surrogate', /isolated UTF-16 surrogate/)
  }
  const mapWrite = checkCollections('tests/fixtures/map-set-write.ts', [], [[], ['long']])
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
    rejectCall(mapWrite, arg, /cyclic reference/)
  rejectCall(mapWrite, 'bad-assign', /Object\.assign target/)
  for (const flags of [[], ['--no-arc']]) {
    const binary = checkCollections('tests/fixtures/json.ts', flags, [[], ['long']])
    rejectCall(binary, 'reviver', /JSON\.parse reviver/)
    rejectCall(binary, 'badinput', /JSON\.parse expects a string/)
    const p = spawnSync(binary, ['uncaught'], {
      encoding: 'utf8',
      windowsHide: true,
      timeout: 10000,
    })
    assert.equal(p.status, 1, p.stderr)
    assert.match(p.stderr, /Uncaught SyntaxError:/)
    assert.match(p.stderr, /live_bytes=0 /)
    assert.match(p.stderr, /JEX_COLLECTIONS created=(\d+) destroyed=\1 /)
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
  const noArcGuard = checkCollections(noArcIterFile, ['--no-arc'], [[]])
  rejectCall(noArcGuard, 'set-add', /collection mutation requires ARC/)
  rejectCall(noArcGuard, 'iter-bind', /iterator variable requires ARC/)
  stdlibExtraTests({ compare, checkCollections, rejectCall })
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
    if (process.argv[2] === "bounds") b[10] = 42
  `
  writeFileSync(mutation, source)
  assert.throws(() => lower('mutation.ts', source, { noArc: true }), /property writes require ARC/)
  const exe = checkCollections(mutation, [], [[]])
  for (const arg of ['cycle', 'direct', 'bounds']) {
    const p = spawnSync(exe, [arg], { encoding: 'utf8', windowsHide: true, timeout: 10000 })
    assert.equal(p.status, 2)
    assert.match(p.stderr, arg === 'bounds' ? /existing property/ : /cyclic reference/)
  }
  const invalid = [
    'eval("1")',
    'new Function("return 1")',
    'class A { #secret=2 }',
    'class A { get x(){return 2} }',
    'class A { static {} }',
    'class A { async constructor(){} }',
    'class A { constructor(){ return {} } }',
    'class A {} class B extends A { constructor(){ this.n=2; super() } }',
    'class A {} class B extends A { constructor(){ super(this.x) } }',
    'class A { [name](){return 1} }',
    'const x=this',
    'outer: while(true){break outer}',
    'switch(1){case 1: const a=1;break}',
    'throw new Error("bad",{})',
    'try {}',
    'break',
    'continue',
    'import("fs")',
    'const x = {get x(){return 1}}',
    'const a = 1; a++',
    'let x = x',
    'const a =',
    'function f(){ return missing }',
    'await 1',
    'async function f() { for await (const x of []) {} }',
    'const f=function*(){}',
    'const a = [1,,3]',
    'const x = {__proto__: null}',
    'const {[x]: y}={}',
    'const [x=x]=[]',
    'function f(a=b,b=2){return a}',
    'const x=1; [x]=[2]',
    'for (var x of []) {}',
    'const text=tag`x`',
    'Math.random()',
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
  console.log(
    'PASS',
    invalid.length + 22,
    'invalid sources, 38 no-ARC writes, 71 invalid runtime operations and 10 uncaught errors verified',
  )
} finally {
  rmSync(tmp, { recursive: true, force: true })
}
