// Comprehensive Promise, microtask queue, and async/await differential & stress test.
const mode = process.argv[2]

if (mode === 'unbound') {
  const p: any = Promise.resolve(1)
  console.log(p.then)
}
if (mode === 'self-await') {
  let p: any = null
  p = (async () => {
    await Promise.resolve(0)
    await p
  })()
}
if (mode === 'uncaught-reject') {
  Promise.reject(new Error('unhandled-boom'))
}
if (mode === 'uncaught-async') {
  const run = async () => {
    await Promise.resolve(1)
    throw new Error('async-boom')
  }
  run()
}
if (mode === 'uncaught-mt') {
  queueMicrotask(() => {
    throw new Error('mt-boom')
  })
}

function failNow(msg: string): never {
  throw new Error(msg)
}

class BaseService {
  prefix: string
  constructor(prefix: string) {
    this.prefix = prefix
  }
  async format(v: string): Promise<string> {
    const x = await Promise.resolve(v)
    return `${this.prefix}:${x}`
  }
  static async version(): Promise<string> {
    return await Promise.resolve('v1')
  }
}

class DerivedService extends BaseService {
  async format(v: string): Promise<string> {
    const inner = await super.format(v)
    const arrow = async () => `${this.prefix}->${inner}`
    return await arrow()
  }
}

async function fibAsync(n: number): Promise<number> {
  if (n <= 1) return n
  const a = await fibAsync(n - 1)
  const b = await fibAsync(n - 2)
  return a + b
}

async function throwInDefault(x: number = failNow('def-err')): Promise<number> {
  return x
}

async function testControlFlow(): Promise<string> {
  const log: string[] = []
  const step = async (label: string, val: any = label) => {
    log.push(label)
    return await Promise.resolve(val)
  }

  // Left-to-right expression order and short-circuiting.
  const sum = (await step('L', 10)) + (await step('R', 5))
  const sc1 = false && (await step('NEVER1', 1))
  const sc2 = true || (await step('NEVER2', 2))
  const sc3 = 'kept' ?? (await step('NEVER3', 3))
  const sc4 = null ?? (await step('USED', 'ok'))
  const cond = (await step('C', true)) ? await step('T', 'yes') : await step('F', 'no')
  const maybe: any = null
  const opt1 = maybe?.fn(await step('NEVER4', 4))
  const arr = [1, await step('A', 2), ...(await Promise.resolve([3, 4]))]
  const obj = { a: await step('O1', 7), ...(await Promise.resolve({ b: 8 })) }
  const tpl = `s=${sum}/${sc1}/${sc2}/${sc3}/${sc4}/${cond}/${opt1}/${arr.join('-')}/${obj.a + obj.b}`
  log.push(tpl)

  // Loops + for...of over Array, String (emoji), Map, Set + break/continue.
  let w = 0
  let wSum = 0
  while ((await Promise.resolve(w)) < 4) {
    w++
    if (w === 2) continue
    wSum += await Promise.resolve(w)
  }
  let dw = 0
  do {
    dw += await Promise.resolve(1)
  } while (dw < 2)

  const fns: (() => number)[] = []
  for (let i = 0; i < 3; i++) {
    fns.push(() => i)
    await Promise.resolve(i)
  }
  const captured = fns.map((f) => f()).join(',')

  const chars: string[] = []
  for (const ch of 'a😊b') {
    chars.push(await Promise.resolve(ch))
    if (ch === '😊') break
  }
  const m = new Map([
    ['x', 1],
    ['y', 2],
  ])
  const entries: string[] = []
  for (const [k, v] of m) entries.push(`${k}=${await Promise.resolve(v)}`)

  // Switch across await.
  let sw = ''
  switch (await Promise.resolve(2)) {
    case await Promise.resolve(1):
      sw += 'one'
      break
    case await Promise.resolve(2):
      sw += await Promise.resolve('two')
    default:
      sw += '+def'
  }
  log.push(`loops:${wSum}/${dw}/${captured}/${chars.join('')}/${entries.join('&')}/${sw}`)

  // try / catch / finally with await in every block.
  const fin1 = async () => {
    try {
      return await step('r1', 'retA')
    } finally {
      await step('fin1')
    }
  }
  const fin2 = async () => {
    try {
      return await step('r2', 'dropped')
    } finally {
      return await step('fin2', 'override')
    }
  }
  const fin3 = async () => {
    try {
      await Promise.reject(new Error('boom3'))
    } finally {
      await step('fin3')
    }
  }
  const fin4 = async () => {
    try {
      await Promise.reject(new Error('orig4'))
    } finally {
      throw new Error('fin4-err')
    }
  }
  const loopFin = async () => {
    const out: string[] = []
    for (let i = 0; i < 3; i++) {
      try {
        if (i === 1) continue
        if (i === 2) break
        out.push('b' + i)
      } finally {
        out.push('f' + (await Promise.resolve(i)))
      }
    }
    return out.join(',')
  }
  const r1 = await fin1()
  const r2 = await fin2()
  let r3 = ''
  try {
    await fin3()
  } catch ({ message }: any) {
    r3 = message
  }
  let r4 = ''
  try {
    await fin4()
  } catch (e: any) {
    r4 = e.message
  }
  const lf = await loopFin()
  log.push(`fin:${r1}/${r2}/${r3}/${r4}/${lf}`)
  return log.join('|')
}

async function runMain() {
  if (mode === 'uncaught-reject' || mode === 'uncaught-async' || mode === 'uncaught-mt') return

  // Basic metadata, identity, shadowing, and microtask order.
  const p0 = Promise.resolve(42)
  console.log(
    'meta',
    typeof Promise,
    typeof queueMicrotask,
    p0 instanceof Promise,
    Promise.resolve(p0) === p0,
    JSON.stringify(p0),
    JSON.stringify(Object.keys(p0)),
  )
  {
    const Promise = (x: number) => x + 1
    console.log('shadow', Promise(9))
  }

  // Exact microtask interleaving order vs Node.js.
  const order: string[] = []
  queueMicrotask(() => order.push('mt1'))
  const pSync = new Promise<string>((resolve) => {
    order.push('exec')
    resolve('v1')
    resolve('ignored')
  })
  pSync
    .then((v) => {
      order.push('t1:' + v)
      return Promise.resolve('v2')
    })
    .then((v) => order.push('t2:' + v))
  const pDirect = Promise.resolve('d1')
  pDirect.then((v) => order.push('d:' + v))
  const asyncTick = async () => {
    order.push('a0')
    const x = await Promise.resolve('a1')
    order.push(x)
  }
  const pAsync = asyncTick()
  order.push('sync-end')
  await Promise.all([pSync, pDirect, pAsync])
  await Promise.resolve()
  await Promise.resolve()
  console.log('order', order.join(','))

  // .then / .catch / .finally edge cases.
  const finLog: string[] = []
  const fOk = await Promise.resolve(10)
    .then(null as any, null as any)
    .finally(async () => {
      finLog.push('f1')
      return 999
    })
  const fRej = await Promise.reject('e1')
    .finally(async () => {
      finLog.push('f2')
    })
    .catch((e) => 'caught:' + e)
  const fOver = await Promise.resolve(1)
    .finally(() => Promise.reject('f-err'))
    .catch((e) => 'over:' + e)
  const execThrow = await new Promise(() => {
    throw new Error('exec-err')
  }).catch((e: any) => e.message)
  let badExec = ''
  try {
    new Promise(123 as any)
  } catch (e: any) {
    badExec = e.name
  }
  let badMt = ''
  try {
    queueMicrotask(123 as any)
  } catch (e: any) {
    badMt = e.name
  }
  console.log('chain', fOk, fRej, fOver, execThrow, badExec, badMt, finLog.join(','))

  // Self-resolution chaining cycle TypeError + withResolvers.
  const wr = Promise.withResolvers<any>()
  wr.resolve(wr.promise)
  const selfCycle = await wr.promise.catch((e: any) => e.name)
  console.log('selfCycle', selfCycle)

  // Combinators: all, allSettled, race, any + AggregateError.
  const allOk = await Promise.all([Promise.resolve(1), 2, Promise.resolve(3)])
  const allEmpty = await Promise.all([])
  const allFail = await Promise.all([Promise.resolve(1), Promise.reject('bad-all')]).catch((e) => e)
  const allNonIter = await Promise.all(123 as any).catch((e: any) => e.name)
  const settled = await Promise.allSettled([Promise.resolve('ok'), Promise.reject('no')])
  const raceOk = await Promise.race([new Promise(() => {}), Promise.resolve('win')])
  const raceRej = await Promise.race([Promise.reject('lose'), Promise.resolve('late')]).catch((e) => e)
  const raceEmpty = Promise.race([])
  const anyOk = await Promise.any([Promise.reject('a'), Promise.resolve('hit')])
  const anyFail = await Promise.any([Promise.reject('e1'), Promise.reject('e2')]).catch((e: any) => ({
    isErr: e instanceof Error,
    name: e.name,
    errors: e.errors,
  }))
  const anyEmpty = await Promise.any([]).catch((e: any) => `${e.name}:${e.errors.length}`)
  console.log(
    'comb',
    JSON.stringify(allOk),
    allEmpty.length,
    allFail,
    allNonIter,
    JSON.stringify(settled),
    raceOk,
    raceRej,
    raceEmpty instanceof Promise,
    anyOk,
    JSON.stringify(anyFail),
    anyEmpty,
  )

  // Async classes, recursion, default parameter throw, and control flow.
  const svc = new DerivedService('svc')
  const svcOut = await svc.format('hi')
  const ver = await BaseService.version()
  const fib6 = await fibAsync(6)
  const defRej = await throwInDefault().catch((e: any) => e.message)
  const cf = await testControlFlow()
  console.log('async', svcOut, ver, fib6, defRej)
  console.log('cf', cf)

  // Orphaned forever-pending coroutine cleans up deterministically on drain exit.
  const orphan = async () => {
    const never = new Promise(() => {})
    await never
  }
  orphan()

  // Stress test (10,000 async iterations in long mode).
  const rounds = mode === 'long' ? 10000 : 30
  let total = 0
  for (let i = 0; i < rounds; i++) {
    const v = await Promise.resolve(i % 7)
    total += v
    if (i % 5 === 0) {
      try {
        await Promise.reject(i % 3)
      } catch (e: any) {
        total += e
      }
    }
  }
  console.log('stress', total)
}

runMain()
