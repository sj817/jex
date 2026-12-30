import http from 'node:http'

// 1. Direct C register-argument ABI (0..6 args, omitted/extra args, first-class refs, throwing args)
function f0(): string {
  return 'z0'
}
function f1(a: number): number {
  return a + 10
}
function f2(a: number, b: string): string {
  return `${a}:${b}`
}
function f3(a: string, b: number, c: string): string {
  return `${a}-${b}-${c}`
}
function f4(a: number, b: number, c: number, d: number): number {
  return a + b * 2 + c * 3 + d * 4
}
function f5(a: number, b: number, c: number, d: number, e: string): string {
  return `${a + b + c + d}:${e}`
}
function f6(a: number, b: number, c: number, d: number, e: number, f: string): string {
  return `${a + b + c + d + e}:${f}`
}

function makeBox(tag: string): { tag: string } {
  return { tag }
}

function throwArg(): { tag: string } {
  throw new Error('argBoom63')
}

function useBoxes(a: { tag: string }, b: { tag: string }, c: { tag: string }): string {
  return `${a.tag}+${b.tag}+${c.tag}`
}

function testDirectAbi(): string {
  const omitFn = f3 as unknown as (a: string) => string
  const extraFn = f2 as unknown as (a: number, b: string, c: number, d: number) => string
  const ref4: (a: number, b: number, c: number, d: number) => number = f4
  const applyRef = (fn: (a: number, b: number, c: number, d: number) => number) => fn(1, 2, 3, 4)

  let caught = ''
  try {
    useBoxes(makeBox('L'), throwArg(), makeBox('R'))
  } catch (e: unknown) {
    caught = (e as Error).message
  }

  return [
    f0(),
    f1(5),
    f2(7, 'ok'),
    f3('x', 9, 'y'),
    f4(1, 2, 3, 4),
    f5(1, 2, 3, 4, 'five'),
    f6(1, 2, 3, 4, 5, 'six'),
    omitFn('only'),
    extraFn(8, 'hi', 99, 100),
    applyRef(ref4),
    caught,
  ].join('|')
}

// 2. Zero-copy String.sliceOf (literal, heap concat, Buffer.toString, >8KB fallback) & UTF-8 / emoji
function makeConcatSlice(): string {
  const parent = `${'alpha-beta-gamma-'.repeat(3)}end`
  return parent.slice(6, 16)
}

function makeTinyOver8KSlice(): string {
  const huge = `${'x'.repeat(8500)}TARGET_63_${'y'.repeat(500)}`
  return huge.slice(8500, 8509)
}

function testZeroCopyStrings(): string {
  const lit = 'prefix-hello-world-suffix'
  const litSub = lit.slice(7, 18)
  const concatSub = makeConcatSlice()
  const bufSub = Buffer.from('hdr:payload63:tail-padding-bytes', 'utf8').toString('utf8').slice(4, 13)
  const bigSub = makeTinyOver8KSlice()

  const utf = '  \t你好,Jex,世界\n  '
  const trimmed = utf.trim()
  const tStart = '  abc'.trimStart()
  const tEnd = 'abc  '.trimEnd()
  const sw = trimmed.startsWith('你好')
  const ew = trimmed.endsWith('世界')
  const inc = trimmed.includes('Jex')
  const splitParts = trimmed.split(',')

  const utfParts = 'a中b'.split('')
  const emojiSplit = 'a😀b'.split('😀')

  return [
    litSub,
    concatSub,
    bufSub,
    bigSub,
    trimmed,
    `${tStart}:${tEnd}`,
    `${sw}:${ew}:${inc}`,
    splitParts.join('/'),
    `${utfParts.length}:${utfParts.join(',')}`,
    `${emojiSplit.length}:${emojiSplit.join(':')}`,
  ].join('|')
}

// 3. Async HTTP server: 10 concurrent Keep-Alive + Connection: close churn + close() & re-listen()
async function testHttpLifecycleAndConcurrency(): Promise<string> {
  let reqId = 0
  const server = http.createServer(async (req, res) => {
    await Promise.resolve()
    const id = ++reqId
    res.statusCode = 200
    res.setHeader('content-type', 'text/plain')
    res.end(`${req.url}:${id}`)
  })

  await new Promise<void>((r) => server.listen(0, '127.0.0.1', () => r()))
  const port1 = (server.address() as { port: number }).port
  const base1 = `http://127.0.0.1:${port1}`

  const kaRes = await Promise.all(
    Array.from({ length: 10 }, (_, i) => fetch(`${base1}/ka/${i}`).then((r) => r.text())),
  )

  const closeRes: string[] = []
  for (let i = 0; i < 6; i++) {
    const r = await fetch(`${base1}/churn/${i}`, { headers: { connection: 'close' } })
    closeRes.push(await r.text())
  }

  let closedCount = 0
  await new Promise<void>((r) =>
    server.close(() => {
      closedCount++
      r()
    }),
  )
  const listeningAfterClose = server.listening

  await new Promise<void>((r) => server.listen(0, '127.0.0.1', () => r()))
  const port2 = (server.address() as { port: number }).port
  const relistenText = await fetch(`http://127.0.0.1:${port2}/relisten`).then((r) => r.text())

  await new Promise<void>((r) =>
    server.close(() => {
      closedCount++
      r()
    }),
  )

  return [
    kaRes.length,
    kaRes.every((t) => t.startsWith('/ka/')),
    closeRes.length,
    closeRes.every((t) => t.startsWith('/churn/')),
    listeningAfterClose,
    relistenText,
    closedCount,
    reqId,
  ].join('|')
}

console.log('DIRECT:', testDirectAbi())
console.log('STR63:', testZeroCopyStrings())
console.log('HTTP63:', await testHttpLifecycleAndConcurrency())
