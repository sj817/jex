import {
  ByteLengthQueuingStrategy as WebBLQS,
  CountQueuingStrategy as WebCQS,
  TextDecoderStream as WebTDS,
  TextEncoderStream as WebTES,
} from 'node:stream/web'
import { format as sysFormat } from 'node:sys'

function* range(n: number) {
  for (let i = 1; i <= n; i++) yield i
}

function testIteratorHelpers(): string {
  const r1 = Iterator.from([1, 2, 3, 4, 5, 6])
    .filter((x: number) => x % 2 === 0)
    .map((x: number) => x * 10)
    .drop(1)
    .take(2)
    .toArray()
  const r2 = range(3)
    .flatMap((x: number) => [x, x * 10])
    .reduce((a: number, b: number) => a + b, 0)
  const m = new Map([
    ['a', 1],
    ['b', 2],
    ['c', 3],
  ])
  const r3 = m
    .values()
    .map((v: number) => v + 10)
    .toArray()
  const r4 = new Set([2, 4, 6]).values().every((x: number) => x % 2 === 0)
  const r5 = Iterator.from([1, 3, 4, 5]).some((x: number) => x % 2 === 0)
  const r6 = Iterator.from([1, 3, 4, 5]).find((x: number) => x % 2 === 0)
  const seen: number[] = []
  Iterator.from('abc')
    .map((ch: string) => ch.charCodeAt(0))
    .forEach((n: number) => {
      seen.push(n)
    })
  const forOf: number[] = []
  for (const x of range(5)
    .drop(1)
    .take(3)
    .map((v: number) => v * 2)) {
    forOf.push(x)
  }
  return `${r1.join(',')}|${r2}|${r3.join(',')}|${r4}/${r5}/${r6}|${seen.join(',')}|${forOf.join(',')}`
}

async function testDisposableStacks(): Promise<string> {
  const log: string[] = []
  {
    using s = new DisposableStack()
    s.defer(() => log.push('d1'))
    const adopted = s.adopt('conn', (v: string) => log.push(`ad:${v}`))
    s.use({
      [Symbol.dispose]() {
        log.push(`u:${adopted}`)
      },
    })
    const s2 = s.move()
    log.push(`mv:${s.disposed}/${s2.disposed}/${s instanceof DisposableStack}`)
    s2.dispose()
    log.push(`fin:${s2.disposed}`)
  }
  let refErr = ''
  {
    const s = new DisposableStack()
    s.dispose()
    try {
      s.defer(() => {})
    } catch (e: any) {
      refErr = e.name
    }
  }
  let supSync = ''
  try {
    using s = new DisposableStack()
    s.defer(() => {
      throw new Error('d-outer')
    })
    s.defer(() => {
      throw new Error('d-inner')
    })
  } catch (e: any) {
    supSync = `${e instanceof SuppressedError}/${e.error.message}/${e.suppressed.message}`
  }

  {
    await using as = new AsyncDisposableStack()
    log.push(`as:${as instanceof AsyncDisposableStack}`)
    as.defer(async () => {
      await Promise.resolve()
      log.push('ad1')
    })
    as.adopt(99, async (v: number) => {
      log.push(`aad:${v}`)
    })
    as.use({
      [Symbol.dispose]() {
        log.push('au-sync')
      },
    })
  }
  let supAsync = ''
  try {
    await using as = new AsyncDisposableStack()
    as.defer(async () => {
      throw new Error('ad-outer')
    })
    as.defer(async () => {
      throw new Error('ad-inner')
    })
  } catch (e: any) {
    supAsync = `${e instanceof SuppressedError}/${e.error.message}/${e.suppressed.message}`
  }
  return `${log.join(',')}|${refErr}|${supSync}|${supAsync}`
}

class Box {
  x: number
  constructor(x: number) {
    this.x = x
  }
}

function addWithThis(this: any, a: number, b: number) {
  return this.x + a + b
}

function testReflectFuncAndGlobals(): string {
  const sym = Symbol('s')
  const obj: any = { x: 10, [sym]: 7, [Symbol.toStringTag]: 'MyTag' }
  const fExpr = function (this: any, k: number) {
    return this.x * k
  }
  const bound = addWithThis.bind(obj, 5)
  const fnRes = [
    addWithThis.call(obj, 1, 2),
    addWithThis.apply(obj, [3, 4]),
    bound(6),
    fExpr.call(obj, 3),
    Reflect.apply(addWithThis, obj, [2, 8]),
  ].join(',')

  const b = Reflect.construct(Box, [42]) as Box
  const rSet = Reflect.set(obj, 'y', 20)
  const rHas1 = Reflect.has(obj, 'y')
  const rOwn = Reflect.ownKeys(obj).length
  const rDef = Reflect.defineProperty(obj, 'z', { value: 30, enumerable: true, writable: true })
  const rDesc: any = Reflect.getOwnPropertyDescriptor(obj, 'z')
  const rDel = Reflect.deleteProperty(obj, 'y')
  const rHas2 = Reflect.has(obj, 'y')
  const frozen = Object.freeze({ k: 1 })
  const rFrozenSet = Reflect.set(frozen, 'k', 2)
  const rExt1 = Reflect.isExtensible(obj)
  const rPrev = Reflect.preventExtensions(obj)
  const rExt2 = Reflect.isExtensible(obj)

  const tags = [
    Object.prototype.toString.call(obj),
    Object.prototype.toString.call([1]),
    Object.prototype.toString.call(new Map()),
    Object.prototype.toString.call(new Set()),
    Object.prototype.toString.call(null),
    Object.prototype.toString.call(undefined),
    Object.prototype.toString.call(async () => {}),
    Object.prototype.toString.call(range),
    Object.prototype.toString.call(new Int32Array(1)),
    Object.prototype.hasOwnProperty.call(obj, 'z'),
    Object.prototype.hasOwnProperty.call(obj, 'missing'),
  ].join('|')

  const gInfo = [
    typeof globalThis,
    globalThis === global,
    globalThis.globalThis === globalThis,
    globalThis.Math.abs(-9),
    globalThis.parseInt('2a', 16),
    globalThis.Number.isNaN(globalThis.NaN),
    globalThis.undefined === undefined,
    typeof Reflect,
    typeof navigator,
    typeof navigator.hardwareConcurrency,
    navigator.hardwareConcurrency > 0,
    navigator.userAgent.startsWith('Node.js/'),
    escape('a b+中'),
    unescape(escape('a b+中')),
    sysFormat('%s=%d', 'v', 34),
  ].join('|')

  return `${fnRes}|${b.x}/${b instanceof Box}/${rSet}/${rHas1}/${rOwn}/${rDef}/${rDesc.value}/${rDel}/${rHas2}/${rFrozenSet}/${rExt1}/${rPrev}/${rExt2}|${tags}|${gInfo}`
}

async function testWebExtras(): Promise<string> {
  const qs1 = new ByteLengthQueuingStrategy({ highWaterMark: 16 })
  const qs2 = new CountQueuingStrategy({ highWaterMark: 4 })
  const qs3 = new WebBLQS({ highWaterMark: 8 })
  const qs4 = new WebCQS({ highWaterMark: 2 })
  const qsInfo = [
    qs1.highWaterMark,
    qs1.size(new Uint8Array(5)),
    qs1 instanceof ByteLengthQueuingStrategy,
    qs2.highWaterMark,
    qs2.size('x'),
    qs2 instanceof CountQueuingStrategy,
    qs3.highWaterMark,
    qs4.highWaterMark,
  ].join(',')

  const me = new MessageEvent('message', {
    data: 'payload',
    origin: 'https://a.test',
    lastEventId: '9',
  })
  const ce = new CloseEvent('close', { code: 1000, reason: 'done', wasClean: true })
  const evInfo = [
    me.type,
    me.data,
    me.origin,
    me.lastEventId,
    me instanceof MessageEvent,
    me instanceof Event,
    ce.type,
    ce.code,
    ce.reason,
    ce.wasClean,
    ce instanceof CloseEvent,
    ce instanceof Event,
  ].join(',')

  let tsMeta = ''
  {
    const encW = new WebTES()
    const decW = new WebTDS()
    tsMeta = `${encW instanceof TextEncoderStream}/${decW instanceof TextDecoderStream}`
  }
  const enc = new TextEncoderStream()
  const dec = new TextDecoderStream()
  const w = enc.writable.getWriter()
  const r = enc.readable.pipeThrough(dec).getReader()
  w.write('hello ')
  w.write('世界🚀')
  w.close()
  let out = ''
  while (true) {
    const { value, done } = await r.read()
    if (done) break
    out += value
  }
  const tsInfo = `${out}|${enc.encoding}/${dec.encoding}/${dec.fatal}/${dec.ignoreBOM}/${enc instanceof TextEncoderStream}/${dec instanceof TextDecoderStream}/${tsMeta}`

  return `${qsInfo}|${evInfo}|${tsInfo}`
}

async function stress(rounds: number): Promise<number> {
  let total = 0
  for (let i = 0; i < rounds; i++) {
    total += Iterator.from([1, 2, 3, 4])
      .filter((x: number) => x > 1)
      .map((x: number) => x * 2)
      .take(2)
      .reduce((a: number, b: number) => a + b, 0)
    {
      using s = new DisposableStack()
      s.defer(() => {
        total += 1
      })
    }
    const obj: any = { x: 2 }
    total += addWithThis.call(obj, 1, 1)
    const qs = new ByteLengthQueuingStrategy({ highWaterMark: 4 })
    total += qs.size(new Uint8Array(3))
  }
  return total
}

console.log('ITR:', testIteratorHelpers())
console.log('STK:', await testDisposableStacks())
console.log('RFL:', testReflectFuncAndGlobals())
console.log('WEB:', await testWebExtras())
console.log('STRESS:', await stress(process.argv[2] === 'long' ? 80 : 5))
