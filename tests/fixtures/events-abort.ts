// Mutable node:events, EventTarget, AbortController/AbortSignal, fetch({ signal }), util.promisify/callbackify, assert.rejects, crypto.getRandomValues (ARC only).
import assert from 'node:assert/strict'
import EventEmitter, { once } from 'node:events'
import http from 'node:http'
import util from 'node:util'

const mode = process.argv[2]

async function main() {
  // 1. EventEmitter full semantics.
  const ee = new EventEmitter()
  const log: string[] = []
  const onMsg = (v: string) => log.push(`on:${v}`)
  const onceMsg = (v: string) => log.push(`once:${v}`)
  ee.on('msg', onMsg)
  ee.once('msg', onceMsg)
  ee.prependListener('msg', (v: string) => log.push(`pre:${v}`))
  ee.setMaxListeners(20)
  const had1 = ee.emit('msg', 'a')
  const countAfter1 = ee.listenerCount('msg')
  ee.off('msg', onMsg)
  const had2 = ee.emit('msg', 'b')
  const names = ee.eventNames().join(',')
  ee.removeAllListeners('msg')
  const had3 = ee.emit('msg', 'c')

  let unhandledErr = 'none'
  try {
    ee.emit('error', new Error('unhandled-ev'))
  } catch (e: any) {
    unhandledErr = e.message
  }

  // events.once() resolution & error rejection.
  const ee2 = new EventEmitter()
  const pOk = once(ee2, 'done')
  queueMicrotask(() => ee2.emit('done', 1, 'two'))
  const okVals = await pOk

  const ee3 = new EventEmitter()
  const pErr = once(ee3, 'done')
  queueMicrotask(() => ee3.emit('error', new Error('once-boom')))
  const errMsg = await pErr.then(
    () => 'ok',
    (e: any) => e.message,
  )

  console.log(
    'ee',
    ee instanceof EventEmitter,
    ee.getMaxListeners(),
    had1,
    countAfter1,
    had2,
    had3,
    names,
    log.join('|'),
    unhandledErr,
    okVals.join(':'),
    errMsg,
  )

  // 2. Web EventTarget, Event, CustomEvent.
  const et = new EventTarget()
  const etLog: string[] = []
  const h1 = (e: any) => {
    etLog.push(`h1:${e.type}:${e.detail}`)
    e.preventDefault()
  }
  const h2 = (e: any) => {
    etLog.push(`h2:${e.type}`)
    e.stopImmediatePropagation()
  }
  const h3 = () => etLog.push('h3-skip')
  et.addEventListener('ping', h1)
  et.addEventListener('ping', h1) // deduplicated per WHATWG spec
  et.addEventListener('ping', h2, { once: true })
  et.addEventListener('ping', h3)
  const ce = new CustomEvent('ping', { detail: 99, cancelable: true })
  const notCancelled = et.dispatchEvent(ce)
  et.removeEventListener('ping', h1)
  const ce2 = new CustomEvent('ping', { detail: 100, cancelable: true })
  const notCancelled2 = et.dispatchEvent(ce2)
  console.log('et', et instanceof EventTarget, notCancelled, ce.defaultPrevented, notCancelled2, etLog.join('|'))

  // 3. AbortController, AbortSignal (abort, timeout, any) & fetch({ signal }).
  const ac = new AbortController()
  let abortFired = 0
  ac.signal.addEventListener('abort', () => {
    abortFired += 1
  })
  const ac2 = new AbortController()
  const combined = AbortSignal.any([ac.signal, ac2.signal])
  ac.abort()
  ac.abort('ignored-second')

  const tSig = AbortSignal.timeout(20)
  await new Promise<void>((resolve) => {
    const keep = setTimeout(() => resolve(), 500)
    tSig.addEventListener('abort', () => {
      clearTimeout(keep)
      resolve()
    })
  })

  // fetch with pre-aborted signal + live AbortSignal.timeout against slow loopback server.
  const preFetchErr = await fetch('http://127.0.0.1:1/', { signal: AbortSignal.abort('pre-cancel') }).then(
    () => 'ok',
    (e: any) => String(e),
  )

  const slowSrv = http.createServer((_req, res) => {
    setTimeout(() => {
      if (!res.writableEnded) res.end('too-late')
    }, 150)
  })
  await new Promise<void>((resolve) => slowSrv.listen(0, '127.0.0.1', () => resolve()))
  const addr: any = slowSrv.address()
  let liveTimeoutName = 'ok'
  try {
    await fetch(`http://127.0.0.1:${addr.port}/slow`, { signal: AbortSignal.timeout(25) })
  } catch (e: any) {
    liveTimeoutName = e.name
  } finally {
    await new Promise<void>((resolve) => slowSrv.close(() => resolve()))
  }

  console.log(
    'abort',
    ac instanceof AbortController,
    ac.signal instanceof AbortSignal,
    ac.signal === ac.signal,
    ac.signal.aborted,
    ac.signal.reason.name,
    abortFired,
    combined.aborted,
    combined.reason.name,
    tSig.aborted,
    tSig.reason.name,
    preFetchErr,
    liveTimeoutName,
  )

  // 4. util.promisify, util.callbackify, assert.rejects, crypto.getRandomValues.
  const asyncAdd = util.promisify((a: number, b: number, cb: (err: any, res?: number) => void) => {
    queueMicrotask(() => cb(null, a + b))
  })
  const asyncFail = util.promisify((cb: (err: any) => void) => {
    queueMicrotask(() => cb(new Error('cb-fail')))
  })
  const cbMul = util.callbackify(async (x: number, y: number) => x * y)
  const cbRes = await new Promise<number>((resolve, reject) => {
    cbMul(6, 7, (err: any, val: number) => (err ? reject(err) : resolve(val)))
  })

  await assert.rejects(async () => {
    await asyncFail()
  }, /cb-fail/)
  await assert.doesNotReject(async () => 42)
  const rejFail = await assert.rejects(Promise.resolve(1)).then(
    () => 'ok',
    (e: any) => e.code,
  )

  const bytes = new Uint8Array(16)
  const sameRef = crypto.getRandomValues(bytes)
  let quotaErr = 'ok'
  try {
    crypto.getRandomValues(new Uint8Array(65537))
  } catch (e: any) {
    quotaErr = e.name
  }

  console.log('util-arc', await asyncAdd(10, 32), cbRes, rejFail, sameRef === bytes, quotaErr)

  // Self-referential EventEmitter listener (auto-detached on drop).
  if (mode === 'ee-cycle') {
    const c = new EventEmitter()
    c.on('self', () => c.listenerCount('self'))
    console.log('ee-cycle', c.emit('self'), c.listenerCount('self'))
  }

  // Stress loop (ARC zero-leak verification).
  const rounds = mode === 'long' ? 1500 : 25
  let acc = 0
  for (let i = 0; i < rounds; i++) {
    const e = new EventEmitter()
    let hit = 0
    e.once('tick', (n: number) => {
      hit = n
    })
    e.emit('tick', i)
    const c = new AbortController()
    c.abort(i)
    acc += hit + (c.signal.aborted ? 1 : 0)
  }
  console.log('stress', acc)
}

main()
