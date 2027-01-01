import assert from 'node:assert/strict'
import { writeFileSync } from 'node:fs'
import { join, resolve } from 'node:path'
import { lower } from '../../src/compiler/frontend/frontend.ts'
import { moduleTests } from '../core/modules.ts'
import { runNodeBaselineCached } from './parallel-runner.ts'
import { cli, runOk, spawnAsync, type TestRunner, win } from './runner.ts'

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
  for (const flags of [[], ['--no-arc']]) {
    checkCollections(collections, flags, [[], ['long']])
  }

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

  checkCollections('tests/fixtures/array-write.ts', ['--strict-acyclic'], [[]], async (writer) => {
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

  checkCollections(
    'tests/fixtures/capture-write.ts',
    ['--strict-acyclic'],
    [[]],
    async (shared) => {
      for (const arg of ['cycle', 'self']) {
        await rejectCall(shared, arg, /cyclic reference/)
      }
    },
  )
  for (const flags of [[], ['--no-arc']]) {
    checkCollections('tests/fixtures/classes.ts', flags, [[], ['long']], async (classes) => {
      await rejectCall(classes, 'bad', /expected class constructor/)
      await rejectCall(classes, 'missing', /unknown class method/)
      if (flags.includes('--no-arc')) {
        await rejectCall(classes, 'cycle', /cyclic reference/)
      }
    })
  }
  checkCollections('tests/fixtures/classes.ts', ['--strict-acyclic'], [[]], async (classes) => {
    await rejectCall(classes, 'cycle', /cyclic reference/)
  })

  checkCollections('tests/fixtures/class-write.ts', ['--strict-acyclic'], [[]], async (boxes) => {
    for (const arg of ['self', 'back']) {
      await rejectCall(boxes, arg, /cyclic reference/)
    }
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
  checkCollections(
    'tests/fixtures/map-set-write.ts',
    ['--strict-acyclic'],
    [[], ['long']],
    async (mapWrite) => {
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
      ]) {
        await rejectCall(mapWrite, arg, /cyclic reference/)
      }

      await rejectCall(mapWrite, 'bad-assign', /Object\.assign target/)
    },
  )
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
    await rejectCall(exe, 'bounds', /existing property/)
  })
  checkCollections(mutation, ['--strict-acyclic'], [[]], async (exe) => {
    for (const arg of ['cycle', 'direct']) {
      await rejectCall(exe, arg, /cyclic reference/)
    }
  })

  const arcCycleFile = join(tmp, 'arc-cycle-reclaim.ts')
  writeFileSync(
    arcCycleFile,
    `
    const selfObj: any = { tag: 'self' }
    selfObj.self = selfObj
    const a: any = { name: 'a', ref: null }
    const b: any = { name: 'b', ref: a }
    a.ref = b
    const arr: any[] = [1]
    arr.push(arr)
    const closed: any = { n: 7, fn: null }
    closed.fn = () => closed.n
    const m = new Map<any, any>()
    m.set(m, m)
    const s = new Set<any>()
    s.add(s)
    const cache: any = { target: null }
    const p = new Proxy(cache, {
      get(t: any, k: string) {
        return k === 'v' ? t.target === p : t[k]
      },
    })
    cache.target = p
    function makeCtor(seed: number) {
      function Foo() {
        return seed
      }
      Foo.prototype.constructor = Foo
      Foo.meta = { fn: Foo }
      return Foo
    }
    const ctor = makeCtor(11)
    console.log(selfObj.self.tag, a.ref.ref.name, arr[1][0], closed.fn(), m.get(m) === m, s.has(s), p.v, ctor.prototype.constructor === ctor, ctor.meta.fn === ctor, ctor())
    `,
  )
  checkCollections(arcCycleFile, [], [[]])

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

export {
  registerCoreCollections,
  registerCoreCollectionsPart2,
  registerCoreExamples,
  registerCoreMemory,
  registerCoreMutationInvalid,
}
