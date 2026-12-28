import { tracingChannel } from 'node:diagnostics_channel'
import { mkdtempSync, rmSync, watch, writeFileSync } from 'node:fs'
import { watch as watchAsync } from 'node:fs/promises'
import { maxHeaderSize, validateHeaderName, validateHeaderValue } from 'node:http'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { PerformanceObserver, performance } from 'node:perf_hooks'
import { Readable, Writable } from 'node:stream'
import { URLPattern as UrlURLPattern } from 'node:url'
import { aborted, transferableAbortController, transferableAbortSignal } from 'node:util'

function testJsonAndRegex(): string {
  const obj = JSON.parse('{"a":1,"b":[2,3],"drop":4,"nested":{"x":5,"skip":6}}', (k: string, v: any) => {
    if (k === 'drop' || k === 'skip') return undefined
    return typeof v === 'number' ? v * 10 : v
  })
  const m1: any = '2026-12-28'.match(/(?<y>\d{4})-(?<m>\d{2})-(?<d>\d{2})/)
  const m2: any = 'foo=foo'.match(/(?<w>[a-z]+)=\k<w>/)
  const r1 = '2026-12-28'.replace(/(?<y>\d{4})-(?<m>\d{2})-(?<d>\d{2})/, '$<d>/$<m>/$<y>')
  const r2 = 'a1 b2'.replaceAll(/(?<ch>[a-z])(?<n>\d)/g, '$<n>:$<ch>')
  const rCb = 'x9'.replace(/(?<k>[a-z])(?<v>\d)/, (...args: any[]) => {
    const g = args[args.length - 1]
    return `${g.v}-${g.k}`
  })
  const m3 = 'price:$42 cost:99'.match(/(?<=\$)\d+/)
  const m4 = 'price:$42 cost:99'.match(/(?<!\$)\b\d+/)
  const optM: any = 'ac'.match(/(?<a>a)(?<b>z)?c/)
  return [
    JSON.stringify(obj),
    JSON.stringify(m1.groups),
    `${m2[0]}/${m2.groups.w}`,
    r1,
    r2,
    rCb,
    `${m3?.[0]}/${m4?.[0]}`,
    `${optM.groups.a}/${optM.groups.b}`,
  ].join('|')
}

async function* genChunks() {
  yield 'a'
  await Promise.resolve()
  yield 'b'
  yield 'c'
}

async function testReadableWeb(): Promise<string> {
  let s1 = ''
  for await (const c of Readable.from(genChunks())) s1 += c
  let s2 = ''
  {
    const webR = Readable.toWeb(Readable.from(['x', 'y']))
    const reader = webR.getReader()
    while (true) {
      const { value, done } = await reader.read()
      if (done) break
      s2 += String(value)
    }
  }
  {
    const rawWeb = new ReadableStream({
      start(ctrl: any) {
        ctrl.enqueue('z')
        ctrl.close()
      },
    })
    for await (const c of Readable.fromWeb(rawWeb)) s2 += c.toString()
  }
  return `${s1}|${s2}`
}

async function testWritableWeb(): Promise<string> {
  const got: string[] = []
  {
    const nodeW = new Writable({
      write(chunk: any, _enc: any, cb: any) {
        got.push(typeof chunk === 'string' ? chunk : chunk.toString())
        cb()
      },
    })
    const webW = Writable.toWeb(nodeW)
    const writer = webW.getWriter()
    await writer.write('w1')
    await writer.write('w2')
    await writer.close()
  }
  const webChunks: string[] = []
  {
    const rawWebW = new WritableStream({
      write(chunk: any) {
        webChunks.push(String(chunk))
      },
    })
    const wrappedNodeW = Writable.fromWeb(rawWebW)
    await new Promise((resolve) => {
      wrappedNodeW.on('finish', () => resolve(undefined))
      wrappedNodeW.write('n1')
      wrappedNodeW.end('n2')
    })
  }
  return `${got.join(',')}|${webChunks.join(',')}`
}

async function testHttpUtil(): Promise<string> {
  validateHeaderName('x-valid-header_1')
  validateHeaderValue('x-valid', 'ok-value')
  let e1 = ''
  let e2 = ''
  let e3 = ''
  try {
    validateHeaderName('Bad Name')
  } catch (e: any) {
    e1 = e.code
  }
  try {
    validateHeaderValue('x-test', undefined as any)
  } catch (e: any) {
    e2 = e.code
  }
  try {
    validateHeaderValue('x-test', 'bad\r\nval')
  } catch (e: any) {
    e3 = e.code
  }

  const ac = transferableAbortController()
  const sig = transferableAbortSignal(ac.signal)
  const abP = aborted(sig, {})
  ac.abort()
  const abEv: any = await abP
  return `${maxHeaderSize}/${e1}/${e2}/${e3}|${abEv?.type}`
}

async function testDc(): Promise<string> {
  const tc: any = tracingChannel('jex.trace35')
  const tlog: string[] = []
  const subs = {
    start(m: any) {
      tlog.push(`s:${m.op}`)
    },
    end(m: any) {
      tlog.push(`e:${m.result}`)
    },
    error(m: any) {
      tlog.push(`err:${m.error.message}`)
    },
    asyncStart(m: any) {
      tlog.push(`as:${m.result}`)
    },
    asyncEnd() {
      tlog.push('ae')
    },
  }
  tc.subscribe(subs)
  const has1 = tc.hasSubscribers
  const rSync = tc.traceSync((a: number, b: number) => a + b, { op: 'add' }, null, 3, 4)
  let syncErr = ''
  try {
    tc.traceSync(
      () => {
        throw new Error('boom-s')
      },
      { op: 'fail' },
      null,
    )
  } catch (e: any) {
    syncErr = e.message
  }
  const rAsync = await tc.tracePromise(async (x: number) => x * 2, { op: 'dbl' }, null, 5)
  tc.unsubscribe(subs)
  const has2 = tc.hasSubscribers
  return `${has1}/${has2}/${rSync}/${syncErr}/${rAsync}/${tlog.join(',')}`
}

async function testPerfObs(): Promise<string> {
  const obsLog: string[] = []
  let obsRef: any = null
  await new Promise((resolve) => {
    obsRef = new PerformanceObserver((list: any) => {
      for (const e of list.getEntries()) obsLog.push(`${e.name}:${e.entryType}`)
      resolve(undefined)
    })
    obsRef.observe({ entryTypes: ['mark'] })
    performance.mark('m-obs-35')
  })
  obsRef.disconnect()
  const supTypes = PerformanceObserver.supportedEntryTypes.includes('mark')
  performance.clearMarks()
  return `${obsLog.join(',')}/${supTypes}`
}

function testUrlPattern(): string {
  let part1 = ''
  {
    const p1 = new URLPattern('https://example.com/users/:id/posts/*')
    const ex1: any = p1.exec('https://example.com/users/42/posts/hello/world')
    part1 = [
      p1 instanceof URLPattern,
      p1.test('https://example.com/users/42/posts/a'),
      p1.test('https://other.com/users/42/posts/a'),
      ex1.pathname.groups.id,
      ex1.pathname.groups['0'],
    ].join('|')
  }
  let part2 = ''
  {
    const p2 = new UrlURLPattern({ pathname: '/items/:cat/:num(\\d+)' })
    const ex2: any = p2.exec({ pathname: '/items/books/108' })
    part2 = [
      p2.test({ pathname: '/items/books/108' }),
      p2.test({ pathname: '/items/books/abc' }),
      ex2.pathname.groups.cat,
      ex2.pathname.groups.num,
    ].join('|')
  }
  return `${part1}|${part2}`
}

async function testFsWatch(): Promise<string> {
  const dir = mkdtempSync(join(tmpdir(), 'jex-watch-fix35-'))
  try {
    const f1 = join(dir, 'a.txt')
    writeFileSync(f1, 'init')
    let gotSync = false
    let wRef: any = null
    await new Promise((resolve) => {
      wRef = watch(f1, (ev: string) => {
        if (ev === 'change' || ev === 'rename') gotSync = true
        resolve(undefined)
      })
      setTimeout(() => writeFileSync(f1, 'updated-sync'), 25)
    })
    wRef.close()

    const f2 = join(dir, 'b.txt')
    writeFileSync(f2, 'init2')
    let gotAsync = false
    setTimeout(() => writeFileSync(f2, 'updated-async'), 25)
    for await (const ev of watchAsync(f2)) {
      if (ev.eventType === 'change' || ev.eventType === 'rename') gotAsync = true
      break
    }
    return `${gotSync}/${gotAsync}`
  } finally {
    rmSync(dir, { recursive: true, force: true })
  }
}

async function stress(rounds: number): Promise<number> {
  let acc = 0
  const pat = new URLPattern('https://a.test/k/:id')
  for (let i = 0; i < rounds; i++) {
    const o = JSON.parse('{"n":2,"x":1}', (k: string, v: any) =>
      k === 'x' ? undefined : typeof v === 'number' ? v + 1 : v,
    )
    acc += o.n
    const m: any = 'v=7'.match(/(?<k>[a-z])=(?<v>\d)/)
    acc += Number(m.groups.v)
    if (pat.test('https://a.test/k/9')) acc += 1
  }
  return acc
}

console.log('JRE:', testJsonAndRegex())
console.log('STR:', `${await testReadableWeb()}|${await testWritableWeb()}`)
console.log('N35:', `${await testHttpUtil()}|${await testDc()}|${await testPerfObs()}`)
console.log('PAT:', testUrlPattern())
console.log('WTC:', await testFsWatch())
console.log('STRESS:', await stress(process.argv[2] === 'long' ? 80 : 5))
