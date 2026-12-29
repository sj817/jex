import { fork } from 'node:child_process'
import { dot, spec, tap } from 'node:test/reporters'
import util from 'node:util'

function testProxyTraps(): string {
  const base: any = { a: 1, b: 2, secret: 99 }
  const log: string[] = []
  const p = new Proxy(base, {
    get(t: any, k: string) {
      if (k === 'a') return t.a * 10
      return Reflect.get(t, k)
    },
    set(t: any, k: string, v: any) {
      log.push(`set:${k}`)
      if (k === 'deny') return false
      return Reflect.set(t, k, v)
    },
    has(t: any, k: string) {
      if (k === 'secret') return false
      return k in t
    },
    deleteProperty(t: any, k: string) {
      log.push(`del:${k}`)
      return Reflect.deleteProperty(t, k)
    },
    ownKeys(t: any) {
      return Reflect.ownKeys(t).filter((k: any) => k !== 'secret')
    },
  })
  p.a = 3
  let setFail = false
  try {
    p.deny = 1
  } catch (e: any) {
    setFail = e instanceof TypeError
  }
  const hasA = 'a' in p
  const hasSecret = 'secret' in p
  delete p.b
  const keys = Object.keys(p).join(',')
  const spread = { ...p }
  const { a } = p

  const add = (x: number, y: number) => x + y
  const fnProxy = new Proxy(add, {
    apply(fn: any, _thisArg: any, args: any[]) {
      return fn(args[0], args[1]) * 2
    },
  })
  const applied = fnProxy(4, 5)
  const arrProxy = new Proxy([10, 20], {
    get(t: any, k: string) {
      return t[k]
    },
  })
  const rev = Proxy.revocable({ v: 123 }, {})
  const rv1 = rev.proxy.v
  rev.revoke()
  let revThrew = false
  try {
    void rev.proxy.v
  } catch (e: any) {
    revThrew = e instanceof TypeError
  }
  const protoTarget: any = {}
  const customProto = { tag: 'P' }
  const protoProxy = new Proxy(protoTarget, {
    getPrototypeOf() {
      return customProto
    },
  })
  const gotProto = Object.getPrototypeOf(protoProxy) === customProto

  return [
    p.a,
    base.a,
    setFail,
    hasA,
    hasSecret,
    keys,
    spread.a,
    a,
    applied,
    typeof fnProxy,
    typeof p,
    Array.isArray(arrProxy),
    util.types.isProxy(p),
    util.types.isProxy(base),
    rv1,
    revThrew,
    gotProto,
    log.join(','),
  ].join('|')
}

async function testForkIpc(): Promise<string> {
  return await new Promise<string>((resolve, reject) => {
    const child = fork(process.argv[1], ['--child'], { silent: true })
    const replies: string[] = []
    let sawDisc = false
    const pidOk = typeof child.pid === 'number' && child.pid > 0
    const conn0 = child.connected
    child.on('message', (m: any) => {
      replies.push(`${m.echo}:${m.ok}`)
      if (replies.length === 1) child.send({ v: 'second' })
      else child.send({ stop: true })
    })
    child.on('disconnect', () => {
      sawDisc = true
    })
    child.on('error', reject)
    child.on('exit', (code: any) => {
      resolve(`${pidOk}|${conn0}|${child.connected}|${sawDisc}|${code}|${replies.join(',')}`)
    })
    child.send({ v: 'first' })
  })
}

async function testReporters(): Promise<string> {
  const events = [
    { type: 'test:pass', data: { name: 'p1', nesting: 0, testNumber: 1, details: { duration_ms: 1 } } },
    { type: 'test:fail', data: { name: 'f1', nesting: 0, testNumber: 2, details: { duration_ms: 2, error: 'boom' } } },
    { type: 'test:diagnostic', data: { nesting: 0, message: 'diag-line' } },
    { type: 'test:plan', data: { nesting: 0, count: 2 } },
  ]
  let tapStr = ''
  for await (const c of tap(events)) tapStr += c
  let dotStr = ''
  for await (const c of dot(events)) dotStr += c
  const sp: any = new spec()
  let specStr = ''
  sp.on('data', (c: any) => {
    specStr += typeof c === 'string' ? c : c.toString()
  })
  for (const ev of events) sp.write(ev)
  await new Promise<void>((r) => {
    sp.on('end', () => r())
    sp.end()
  })
  return [
    tapStr.startsWith('TAP version 13\n'),
    tapStr.includes('ok 1 - p1'),
    tapStr.includes('not ok 2 - f1'),
    tapStr.includes('# diag-line'),
    tapStr.includes('1..2'),
    dotStr.startsWith('.X\n'),
    specStr.includes('p1'),
    specStr.includes('f1'),
  ].join('|')
}

if (process.argv[2] === '--child') {
  process.on('message', (msg: any) => {
    if (msg.stop) {
      process.disconnect()
    } else {
      process.send!({ echo: msg.v, ok: process.connected })
    }
  })
} else {
  const isLong = process.argv[2] === 'long'
  const rounds = isLong ? 3 : 1
  if (isLong) {
    let sum = 0
    for (let i = 0; i < 1000; i++) {
      const r = Proxy.revocable({ v: i }, { get(t: any, k: string) { return t[k] + 1 } })
      sum += r.proxy.v
      r.revoke()
    }
    if (sum !== 500500) throw new Error(`bad proxy sum ${sum}`)
  }
  let out1 = ''
  let out2 = ''
  let out3 = ''
  for (let i = 0; i < rounds; i++) {
    out1 = testProxyTraps()
    out2 = await testForkIpc()
    out3 = await testReporters()
  }
  console.log(out1)
  console.log(out2)
  console.log(out3)
}
