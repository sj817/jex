import http from 'node:http'
import net from 'node:net'

// 1. CollectionPool inline-tail (0, 1..4, 5..8, >8), in-place growth, delete, splice/shift
function testCollectionPool(): string {
  const emptyArr: number[] = []
  const emptyObj: Record<string, number> = {}
  const midArr = [1, 2, 3, 4, 5, 6]
  const bigArr = [1, 2, 3, 4, 5, 6, 7, 8, 9, 10]

  const growArr = [10, 20]
  for (let i = 2; i < 30; i++) growArr.push(i * 10)
  const shifted = growArr.shift()
  const spliced = growArr.splice(2, 3, 99, 100)

  const obj: Record<string, number> = { k0: 0 }
  for (let i = 1; i < 12; i++) obj[`k${i}`] = i * 3
  const del3 = delete obj.k3
  const del9 = delete obj.k9

  return [
    emptyArr.length,
    Object.keys(emptyObj).length,
    midArr.length,
    bigArr.length,
    shifted,
    spliced.join(','),
    growArr.length,
    growArr[2],
    del3,
    del9,
    'k3' in obj,
    Object.keys(obj).length,
    obj.k11,
  ].join('|')
}

// 2. 4-way polymorphic PropIC read/write & MethodIC + 6-shape megamorphic fallback
type ShapeObj = {
  x: number
  tag: string
  score: (d: number) => number
}

function readX(o: ShapeObj): number {
  return o.x
}

function writeX(o: ShapeObj, v: number): void {
  o.x = v
}

function callScore(o: ShapeObj, d: number): number {
  return o.score(d)
}

function megaRead(o: ShapeObj): string {
  return `${o.tag}:${o.x}:${o.score(2)}`
}

function testPolymorphicIC(): string {
  const poly: ShapeObj[] = [
    { x: 1, tag: 's0', a: 1, score: (d: number) => d + 1 } as ShapeObj,
    { tag: 's1', x: 2, b: 2, score: (d: number) => d + 2 } as ShapeObj,
    { c: 3, x: 3, tag: 's2', score: (d: number) => d + 3 } as ShapeObj,
    { d: 4, tag: 's3', x: 4, score: (d: number) => d + 4 } as ShapeObj,
  ]
  let polySum = 0
  for (let i = 0; i < 100; i++) {
    const o = poly[i & 3]
    writeX(o, readX(o) + 1)
    polySum += readX(o) + callScore(o, i & 7)
  }

  const mega: ShapeObj[] = [
    ...poly,
    { e: 5, f: 6, x: 5, tag: 's4', score: (d: number) => d + 5 } as ShapeObj,
    { g: 7, tag: 's5', h: 8, x: 6, score: (d: number) => d + 6 } as ShapeObj,
  ]
  const megaOut: string[] = []
  for (let i = 0; i < mega.length; i++) {
    megaOut.push(megaRead(mega[i]))
  }
  return `${polySum}|${megaOut.join(',')}`
}

// 3. PromiseState & AsyncFrame pooling + await 42 non-Promise fast-path
async function innerAsync(n: number): Promise<number> {
  const base = await 42
  return base + n
}

async function outerAsync(n: number): Promise<number> {
  const a = await innerAsync(n)
  const b = await (n * 2)
  return a + b
}

async function testAsyncPool(): Promise<string> {
  let total = 0
  for (let i = 0; i < 20; i++) {
    total += await outerAsync(i)
  }
  const batch = await Promise.all([outerAsync(1), outerAsync(2), outerAsync(3)])
  return `${total}|${batch.join(',')}`
}

// 4. noThrow helpers coexisting with try/catch + Symbol.toPrimitive throw + Error.stack
function noThrowHelper(a: number, b: number): number {
  return a * 3 + b
}

function chainLeaf(n: number): number {
  if (n > 0) throw new Error('boom62')
  return n
}

function chainMid(n: number): number {
  return chainLeaf(n) + 1
}

function chainTop(n: number): number {
  return chainMid(n) + 1
}

function testNoThrowAndStack(): string {
  const pureVal = noThrowHelper(7, 5)
  let stackOk = false
  let errMsg = ''
  try {
    chainTop(1)
  } catch (e: unknown) {
    const err = e as Error
    errMsg = err.message
    const s = err.stack ?? ''
    stackOk = s.includes('chainLeaf') && s.includes('chainMid') && s.includes('chainTop')
  }

  let caughtHelper = 0
  try {
    caughtHelper = noThrowHelper(10, 4)
  } catch {
    caughtHelper = -1
  }

  const badPrim = {
    [Symbol.toPrimitive]() {
      throw new RangeError('prim62')
    },
  }
  let primErr = ''
  try {
    const n = (badPrim as unknown as number) - 0
    primErr = String(n)
  } catch (e: unknown) {
    const err = e as Error
    primErr = `${err.name}:${err.message}`
  }

  return `${pureVal}|${caughtHelper}|${errMsg}|${stackOk}|${primErr}`
}

// 5. HTTP Keep-Alive: route without req.headers + route with headers/rawHeaders/headersDistinct
function sendRawHttp(
  sock: net.Socket,
  payload: string,
): Promise<{ status: number; body: string }> {
  return new Promise((resolve, reject) => {
    let buf = ''
    const onData = (chunk: Buffer) => {
      buf += chunk.toString('utf8')
      const headEnd = buf.indexOf('\r\n\r\n')
      if (headEnd < 0) return
      const head = buf.slice(0, headEnd)
      const status = Number(head.split(' ')[1])
      const clMatch = /content-length:\s*(\d+)/i.exec(head)
      const cl = clMatch ? Number(clMatch[1]) : 0
      const bodyStart = headEnd + 4
      if (buf.length < bodyStart + cl) return
      sock.off('data', onData)
      sock.off('error', onErr)
      resolve({ status, body: buf.slice(bodyStart, bodyStart + cl) })
    }
    const onErr = (err: Error) => {
      sock.off('data', onData)
      reject(err)
    }
    sock.on('data', onData)
    sock.on('error', onErr)
    sock.write(payload)
  })
}

async function testHttpKeepAliveHeaders(): Promise<string> {
  let seenFast = 0
  const server = http.createServer((req, res) => {
    if (req.url === '/fast') {
      seenFast++
      const body = `fast:${req.method}:${req.url}:${seenFast}`
      res.statusCode = 200
      res.setHeader('content-type', 'text/plain')
      res.end(body)
      return
    }
    if (req.url === '/inspect') {
      const wirePairs: string[] = []
      for (let i = 0; i < req.rawHeaders.length; i += 2) {
        const k = req.rawHeaders[i]
        if (k.toLowerCase().startsWith('x-')) {
          wirePairs.push(`${k}=${req.rawHeaders[i + 1]}`)
        }
      }
      const out = JSON.stringify({
        wireCase: req.headers['x-wire-case'],
        dupJoined: req.headers['x-dup'],
        wirePairs,
        distinctDup: req.headersDistinct['x-dup'],
      })
      res.statusCode = 200
      res.setHeader('content-type', 'application/json')
      res.end(out)
      return
    }
    res.writeHead(404)
    res.end('miss')
  })

  await new Promise<void>((r) => server.listen(0, '127.0.0.1', () => r()))
  const port = (server.address() as { port: number }).port
  const sock = net.connect(port, '127.0.0.1')
  await new Promise<void>((r) => sock.on('connect', () => r()))
  try {
    const r1 = await sendRawHttp(
      sock,
      'GET /fast HTTP/1.1\r\nHost: 127.0.0.1\r\nX-Unused: SkipHeaders\r\nConnection: keep-alive\r\n\r\n',
    )
    const r2 = await sendRawHttp(
      sock,
      'GET /inspect HTTP/1.1\r\nHost: 127.0.0.1\r\nX-Wire-Case: Alpha\r\nX-Dup: First\r\nx-dup: Second\r\nConnection: close\r\n\r\n',
    )
    return `${r1.status}:${r1.body}|${r2.status}:${r2.body}`
  } finally {
    sock.destroy()
    await new Promise<void>((r) => server.close(() => r()))
  }
}

// 6. Min-heap timers: 100 out-of-order + equal-delay FIFO + clearTimeout + .unref() + .refresh()
async function testMinHeapTimers(): Promise<string> {
  const fifoOrder: number[] = []
  const bandLog: number[] = []
  let cancelledHit = false
  let refreshedCount = 0

  const unrefTimer = setTimeout(() => {}, 60000)
  unrefTimer.unref()

  const toCancel = setTimeout(() => {
    cancelledHit = true
  }, 1)
  clearTimeout(toCancel)

  await new Promise<void>((resolve) => {
    let pending = 101
    const done = () => {
      pending--
      if (pending === 0) resolve()
    }

    const rTimer = setTimeout(() => {
      refreshedCount++
      if (refreshedCount === 1) {
        rTimer.refresh()
        return
      }
      done()
    }, 2)
    rTimer.refresh()

    for (let i = 0; i < 60; i++) {
      setTimeout(() => {
        fifoOrder.push(i)
        done()
      }, 5)
    }

    for (let i = 0; i < 40; i++) {
      const band = i % 2 === 0 ? 45 : 5
      setTimeout(() => {
        bandLog.push(band)
        done()
      }, band)
    }
  })

  let fifoOk = fifoOrder.length === 60
  for (let i = 0; i < fifoOrder.length; i++) {
    if (fifoOrder[i] !== i) fifoOk = false
  }
  let seenHigh = false
  let bandOrderOk = bandLog.length === 40
  for (const b of bandLog) {
    if (b === 45) seenHigh = true
    else if (seenHigh) bandOrderOk = false
  }
  return `${fifoOrder.length + bandLog.length}|${fifoOk}|${bandOrderOk}|${cancelledHit}|${refreshedCount}`
}

console.log('POOL:', testCollectionPool())
console.log('PIC:', testPolymorphicIC())
console.log('ASYNC:', await testAsyncPool())
console.log('NOTHROW:', testNoThrowAndStack())
console.log('HTTP:', await testHttpKeepAliveHeaders())
console.log('TIMERS:', await testMinHeapTimers())
