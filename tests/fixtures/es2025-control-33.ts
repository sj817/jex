import { Console } from 'node:console'
import { createSecretKey } from 'node:crypto'
import { addAbortListener, EventEmitter, on } from 'node:events'
import { PassThrough } from 'node:stream'
import { setInterval as setIntervalAsync } from 'node:timers/promises'
import { types } from 'node:util'

function testSyncLabels(): string {
  const out: string[] = []
  outer: for (let i = 0; i < 4; i++) {
    for (let j = 0; j < 4; j++) {
      if (i === 1 && j === 1) continue outer
      if (i === 2 && j === 2) break outer
      out.push(`${i}${j}`)
    }
  }
  blk: {
    out.push('b1')
    switch (1) {
      case 1:
        break blk
    }
    out.push('unreachable')
  }
  let finHit = 0
  finLbl: for (let k = 0; k < 3; k++) {
    try {
      for (const x of [10, 20, 30]) {
        if (k === 1 && x === 20) break finLbl
        out.push(`f${k}:${x}`)
      }
    } finally {
      finHit++
    }
  }
  return `${out.join(',')}|fin:${finHit}`
}

async function testAsyncLabels(): Promise<string> {
  const out: string[] = []
  let fin = 0
  outer: for (let i = 0; i < 3; i++) {
    try {
      for await (const v of [1, 2, 3]) {
        const cur = await Promise.resolve(`${i}:${v}`)
        if (i === 0 && v === 2) continue outer
        if (i === 1 && v === 2) break outer
        out.push(cur)
      }
    } finally {
      fin++
    }
  }
  blk: {
    out.push(await Promise.resolve('ab1'))
    if (true) break blk
    out.push('bad')
  }
  return `${out.join(',')}|afin:${fin}`
}

function makeCounterClass() {
  return class Counter {
    #n = 0
    #step = 1
    static tag = 'cnt'
    constructor(init: number, step: number) {
      this.#n = init
      this.#step = step
    }
    inc() {
      this.#n += this.#step
      return this.#n
    }
    static make(init: number, step: number) {
      return new Counter(init, step)
    }
  }
}

function testClassExpressions(): string {
  const Anon = class {
    v: number
    constructor(v: number) {
      this.v = v
    }
    double() {
      return this.v * 2
    }
  }
  const a = new Anon(7)
  const C2 = makeCounterClass()
  const c = C2.make(10, 2)
  const CustomErr = class MyExprErr extends TypeError {
    code: string
    constructor(code: string, msg: string) {
      super(msg)
      this.code = code
    }
    static build(code: string) {
      return new MyExprErr(code, `boom:${code}`)
    }
  }
  const e = CustomErr.build('E_EXPR')
  return [
    a.double(),
    a instanceof Anon,
    C2.tag,
    c.inc(),
    c instanceof C2,
    e.code,
    e.message,
    e instanceof CustomErr,
    e instanceof TypeError,
    e instanceof Error,
    Error.isError(e),
  ].join('|')
}

async function testUsingAndSuppressed(): Promise<string> {
  const events: string[] = []
  const makeSync = (name: string, failMsg = '') => ({
    name,
    [Symbol.dispose]() {
      events.push(`d:${name}`)
      if (failMsg) throw new Error(failMsg)
    },
  })
  const makeAsync = (name: string, failMsg = '') => ({
    name,
    async [Symbol.asyncDispose]() {
      await Promise.resolve()
      events.push(`ad:${name}`)
      if (failMsg) throw new Error(failMsg)
    },
  })

  {
    using _a = makeSync('a')
    using _n = null
    using _u = undefined
    using _b = makeSync('b')
    events.push('sbody')
  }

  let supInfo = ''
  try {
    using _x = makeSync('x', 'disp-x')
    using _y = makeSync('y', 'disp-y')
    throw new Error('body-err')
  } catch (e: any) {
    supInfo = [
      e instanceof SuppressedError,
      e instanceof Error,
      Error.isError(e),
      e.error.message,
      e.suppressed instanceof SuppressedError,
      e.suppressed.error.message,
      e.suppressed.suppressed.message,
    ].join(',')
  }

  {
    await using _p = makeAsync('p')
    await using _q = makeSync('q')
    events.push('abody')
  }

  let asupInfo = ''
  try {
    await using _r = makeAsync('r', 'adisp-r')
    throw new Error('abody-err')
  } catch (e: any) {
    asupInfo = `${e instanceof SuppressedError},${e.error.message},${e.suppressed.message}`
  }

  // Real Node.js addAbortListener integration via `using`
  const ac = new AbortController()
  let abortHits = 0
  {
    using _sub = addAbortListener(ac.signal, () => {
      abortHits++
    })
  }
  ac.abort()

  // for (using x of ...)
  const forLog: string[] = []
  for (using item of [makeSync('f1'), makeSync('f2')]) {
    forLog.push(item.name)
  }

  // Direct SuppressedError constructor
  const direct = new SuppressedError('e1', 'e2', 'custom-sup')
  const direct2 = SuppressedError('a', 'b')

  return [
    events.join(','),
    supInfo,
    asupInfo,
    `abort:${abortHits}`,
    forLog.join(','),
    `${direct.name}/${direct.message}/${direct.error}/${direct.suppressed}/${direct instanceof SuppressedError}/${direct2.message === ''}`,
  ].join('|')
}

async function testGlobalsAndBinary(): Promise<string> {
  // Error.isError
  const isErr = [
    Error.isError(new Error('a')),
    Error.isError(new TypeError('b')),
    Error.isError(new DOMException('c')),
    Error.isError(new SuppressedError(1, 2)),
    Error.isError({ name: 'Error', message: 'fake' }),
    Error.isError(null),
    Error.isError('err'),
  ].join(',')

  // Promise.try
  const pt1 = await Promise.try((x: number, y: number) => x * y, 6, 7)
  const pt2 = await Promise.try(() => Promise.resolve('async-ok'))
  const pt3 = await Promise.try(() => {
    throw new Error('sync-boom')
  }).catch((e: any) => e.message)
  const pt4 = await Promise.try(123 as any).catch((e: any) => e.name)

  // Object.defineProperties & Object.getOwnPropertyDescriptors
  const sym = Symbol('k')
  const target: any = { a: 1, [sym]: 9 }
  Object.defineProperties(target, {
    b: { value: 2, enumerable: true, writable: true, configurable: true },
    c: { value: 3, enumerable: true },
  })
  const descs: any = Object.getOwnPropertyDescriptors(target)
  const descInfo = `${target.a},${target.b},${target.c}|${descs.b.value}/${descs.b.writable}/${descs[sym].value}`

  // ArrayBuffer.prototype.transfer & transferToFixedLength
  const ab = new ArrayBuffer(4)
  new Uint8Array(ab).set([10, 20, 30, 40])
  const pre = `${ab.detached}/${ab.resizable}/${ab.maxByteLength}`
  const ab2 = ab.transfer(6)
  const ab3 = ab2.transferToFixedLength(2)
  let detErr = ''
  try {
    ab.transfer()
  } catch (e: any) {
    detErr = e.name
  }
  let sliceErr = ''
  try {
    ab.slice(0)
  } catch (e: any) {
    sliceErr = e.name
  }
  const abInfo = `${pre}|${ab.detached}/${ab.byteLength}|${ab2.detached}/${ab2.byteLength}|${ab3.detached}/${ab3.byteLength}/${[...new Uint8Array(ab3)].join(',')}|${detErr}/${sliceErr}`

  return `${isErr}|${pt1}/${pt2}/${pt3}/${pt4}|${descInfo}|${abInfo}`
}

async function testUtilTypesAndConsole(): Promise<string> {
  const af = async () => 1
  const gf = function* () {
    yield 1
  }
  const agf = async function* () {
    yield 1
  }
  const gObj = gf()
  const mIt = new Map([['a', 1]]).keys()
  const sIt = new Set([1]).values()
  const sk = createSecretKey(Buffer.from('0123456789abcdef'))
  const ck = await crypto.subtle.generateKey({ name: 'HMAC', hash: 'SHA-256' }, true, ['sign'])

  const tChecks = [
    types.isWeakMap(new WeakMap()),
    types.isWeakSet(new WeakSet()),
    types.isAsyncFunction(af),
    types.isAsyncFunction(agf),
    types.isAsyncFunction(() => {}),
    types.isGeneratorFunction(gf),
    types.isGeneratorFunction(agf),
    types.isGeneratorFunction(af),
    types.isGeneratorObject(gObj),
    types.isMapIterator(mIt),
    types.isSetIterator(sIt),
    types.isInt8Array(new Int8Array(1)),
    types.isUint8ClampedArray(new Uint8ClampedArray(1)),
    types.isInt16Array(new Int16Array(1)),
    types.isUint16Array(new Uint16Array(1)),
    types.isInt32Array(new Int32Array(1)),
    types.isUint32Array(new Uint32Array(1)),
    types.isFloat32Array(new Float32Array(1)),
    types.isFloat64Array(new Float64Array(1)),
    types.isKeyObject(sk),
    types.isCryptoKey(ck),
    types.isProxy({}),
    types.isSharedArrayBuffer(new ArrayBuffer(1)),
    types.isArgumentsObject([]),
  ].map((b) => (b ? '1' : '0'))

  const out = new PassThrough()
  let captured = ''
  out.on('data', (chunk: any) => {
    captured += chunk.toString()
  })
  const c = new Console(out, out)
  c.count('hit')
  c.count('hit')
  c.countReset('hit')
  c.count('hit')
  c.group('G')
  c.log('in')
  c.groupCollapsed('G2')
  c.log('deep')
  c.groupEnd()
  c.groupEnd()
  c.log('out')
  c.table([{ k: 1, v: 'x' }])

  return `${tChecks.join('')}|${JSON.stringify(captured)}`
}

async function testAsyncIterApis(): Promise<string> {
  // timers/promises.setInterval with break & with AbortSignal
  const t1: string[] = []
  for await (const v of setIntervalAsync(1, 'ok')) {
    t1.push(v)
    if (t1.length === 2) break
  }
  const ac = new AbortController()
  const t2: number[] = []
  let abortInfo = ''
  try {
    for await (const v of setIntervalAsync(1, 7, { signal: ac.signal })) {
      t2.push(v)
      if (t2.length === 2) ac.abort('bye')
    }
  } catch (e: any) {
    abortInfo = `${e.name}/${e.code}/${e.cause}`
  }

  // events.on with multi-arg, break, error forwarding, and AbortSignal
  const ee = new EventEmitter()
  setTimeout(() => {
    ee.emit('data', 1, 'a')
    ee.emit('data', 2, 'b')
    ee.emit('data', 3, 'c')
  }, 1)
  const ev1: string[] = []
  for await (const pair of on(ee, 'data')) {
    ev1.push(`${pair[0]}:${pair[1]}`)
    if (ev1.length === 2) break
  }
  const left1 = ee.listenerCount('data')

  const ee2 = new EventEmitter()
  setTimeout(() => {
    ee2.emit('tick', 'first')
    ee2.emit('error', new Error('stream-fail'))
  }, 1)
  const ev2: string[] = []
  let errMsg = ''
  try {
    for await (const row of on(ee2, 'tick')) {
      ev2.push(row[0])
    }
  } catch (e: any) {
    errMsg = e.message
  }
  const left2 = ee2.listenerCount('tick') + ee2.listenerCount('error')

  const ee3 = new EventEmitter()
  const ac3 = new AbortController()
  setTimeout(() => {
    ee3.emit('msg', 'm1')
    ac3.abort('cancel3')
  }, 1)
  const ev3: string[] = []
  let onAbort = ''
  try {
    for await (const row of on(ee3, 'msg', { signal: ac3.signal })) {
      ev3.push(row[0])
    }
  } catch (e: any) {
    onAbort = `${e.name}/${e.code}/${e.cause}`
  }
  const left3 = ee3.listenerCount('msg')

  return `${t1.join(',')}|${t2.join(',')}|${abortInfo}|${ev1.join(',')}/${left1}|${ev2.join(',')}/${errMsg}/${left2}|${ev3.join(',')}/${onAbort}/${left3}`
}

async function stress(rounds: number): Promise<number> {
  let acc = 0
  for (let i = 0; i < rounds; i++) {
    const Cls = class {
      v: number
      constructor(v: number) {
        this.v = v
      }
    }
    acc += new Cls(i).v
    {
      using _r = {
        [Symbol.dispose]() {
          acc += 1
        },
      }
      await using _a = {
        async [Symbol.asyncDispose]() {
          acc += 2
        },
      }
    }
    const ab = new ArrayBuffer(4)
    const ab2 = ab.transfer(2)
    acc += ab2.byteLength
    acc += await Promise.try((x: number) => x + 1, 1)
  }
  return acc
}

console.log('LBL:', testSyncLabels(), '|', await testAsyncLabels())
console.log('CLS:', testClassExpressions())
console.log('USE:', await testUsingAndSuppressed())
console.log('GLB:', await testGlobalsAndBinary())
console.log('UTL:', await testUtilTypesAndConsole())
console.log('AIT:', await testAsyncIterApis())
console.log('STRESS:', await stress(process.argv[2] === 'long' ? 80 : 5))
