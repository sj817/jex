import { Console } from 'node:console'
import crypto from 'node:crypto'
import { PassThrough } from 'node:stream'
import { CompressionStream as WebCS, DecompressionStream as WebDS } from 'node:stream/web'

const KEY32_HEX = '000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f'
const IV12_HEX = 'a0a1a2a3a4a5a6a7a8a9aaab'
const IV16_HEX = '00112233445566778899aabbccddeeff'

function testGcm() {
  const key32 = Buffer.from(KEY32_HEX, 'hex')
  const key16 = key32.subarray(0, 16)
  const iv12 = Buffer.from(IV12_HEX, 'hex')
  const iv16 = Buffer.from(IV16_HEX, 'hex')

  const cGcm = crypto.createCipheriv('aes-256-gcm', key32, iv12)
  cGcm.setAAD(Buffer.from('meta-aad'))
  const gCt = Buffer.concat([
    cGcm.update('hello '),
    cGcm.update('aes-256-gcm world!'),
    cGcm.final(),
  ])
  const gTag = cGcm.getAuthTag()

  const dGcm = crypto.createDecipheriv('aes-256-gcm', key32, iv12)
  dGcm.setAAD(Buffer.from('meta-aad'))
  dGcm.setAuthTag(gTag)
  const gPt = Buffer.concat([
    dGcm.update(gCt.subarray(0, 5)),
    dGcm.update(gCt.subarray(5)),
    dGcm.final(),
  ])
  console.log('gcm256', gCt.toString('hex'), gTag.toString('hex'), gPt.toString('utf8'))

  const dBad = crypto.createDecipheriv('aes-256-gcm', key32, iv12)
  dBad.setAAD(Buffer.from('wrong-aad'))
  dBad.setAuthTag(gTag)
  dBad.update(gCt)
  let badGcm = false
  try {
    dBad.final()
  } catch (e: any) {
    badGcm = e instanceof Error
  }
  console.log('gcm-bad', badGcm)

  const cG128 = crypto.createCipheriv('aes-128-gcm', key16, iv16, { authTagLength: 12 })
  const cG128Ct = Buffer.concat([cG128.update('non-12-iv-gcm'), cG128.final()])
  const cG128Tag = cG128.getAuthTag()
  const dG128 = crypto.createDecipheriv('aes-128-gcm', key16, iv16, { authTagLength: 12 })
  dG128.setAuthTag(cG128Tag)
  const dG128Pt = Buffer.concat([dG128.update(cG128Ct), dG128.final()]).toString('utf8')
  console.log('gcm128', cG128Tag.length, cG128Ct.toString('hex'), dG128Pt)
}

function testCbcCtrEcb() {
  const key32 = Buffer.from(KEY32_HEX, 'hex')
  const key16 = key32.subarray(0, 16)
  const iv16 = Buffer.from(IV16_HEX, 'hex')

  const cCbc = crypto.createCipheriv('aes-256-cbc', key32, iv16)
  const cbcHex =
    cCbc.update('chunk-one-', 'utf8', 'hex') +
    cCbc.update('chunk-two-12345678', 'utf8', 'hex') +
    cCbc.final('hex')
  const dCbc = crypto.createDecipheriv('aes-256-cbc', key32, iv16)
  const cbcOut =
    dCbc.update(cbcHex.slice(0, 18), 'hex', 'utf8') +
    dCbc.update(cbcHex.slice(18), 'hex', 'utf8') +
    dCbc.final('utf8')
  console.log('cbc256', cbcHex, cbcOut)

  const cNoPad = crypto.createCipheriv('aes-128-cbc', key16, iv16)
  cNoPad.setAutoPadding(false)
  const npCt = Buffer.concat([cNoPad.update('0123456789abcdef'), cNoPad.final()])
  const dNoPad = crypto.createDecipheriv('aes-128-cbc', key16, iv16)
  dNoPad.setAutoPadding(false)
  const npPt = Buffer.concat([dNoPad.update(npCt), dNoPad.final()]).toString('utf8')
  console.log('cbc-nopad', npCt.length, npCt.toString('hex'), npPt)

  const cCtr = crypto.createCipheriv('aes-128-ctr', key16, iv16)
  const ctrCt = Buffer.concat([
    cCtr.update('abc'),
    cCtr.update('defghijklmnopqrstuv'),
    cCtr.final(),
  ])
  const dCtr = crypto.createDecipheriv('aes-128-ctr', key16, iv16)
  const ctrPt = Buffer.concat([
    dCtr.update(ctrCt.subarray(0, 7)),
    dCtr.update(ctrCt.subarray(7)),
    dCtr.final(),
  ]).toString('utf8')
  console.log('ctr128', ctrCt.toString('hex'), ctrPt)

  const cEcb = crypto.createCipheriv('aes-128-ecb', key16, null)
  const ecbCt = Buffer.concat([cEcb.update('ecb-mode'), cEcb.final()])
  const dEcb = crypto.createDecipheriv('aes-128-ecb', key16, null)
  const ecbPt = Buffer.concat([dEcb.update(ecbCt), dEcb.final()]).toString('utf8')
  console.log('ecb128', ecbCt.toString('hex'), ecbPt)
}

function testChaChaAndErrors() {
  const key32 = Buffer.from(KEY32_HEX, 'hex')
  const key16 = key32.subarray(0, 16)
  const iv12 = Buffer.from(IV12_HEX, 'hex')
  const iv16 = Buffer.from(IV16_HEX, 'hex')

  const cCha = crypto.createCipheriv('chacha20-poly1305', key32, iv12, { authTagLength: 16 })
  cCha.setAAD(Buffer.from('cha-aad'))
  const chaCt = Buffer.concat([
    cCha.update('chacha '),
    cCha.update('poly1305 stream!'),
    cCha.final(),
  ])
  const chaTag = cCha.getAuthTag()
  const dCha = crypto.createDecipheriv('chacha20-poly1305', key32, iv12, { authTagLength: 16 })
  dCha.setAAD(Buffer.from('cha-aad'))
  dCha.setAuthTag(chaTag)
  const chaPt = Buffer.concat([
    dCha.update(chaCt.subarray(0, 10)),
    dCha.update(chaCt.subarray(10)),
    dCha.final(),
  ]).toString('utf8')
  console.log('chacha', chaCt.toString('hex'), chaTag.toString('hex'), chaPt)

  const errs: string[] = []
  try {
    crypto.createCipheriv('no-such-cipher', key16, iv16)
  } catch (e: any) {
    errs.push(e.code)
  }
  try {
    crypto.createCipheriv('aes-128-cbc', Buffer.alloc(8), iv16)
  } catch (e: any) {
    errs.push(e.code)
  }
  try {
    crypto.createCipheriv('aes-128-cbc', key16, Buffer.alloc(4))
  } catch (e: any) {
    errs.push(e.code)
  }
  console.log('cipher-err', errs.join(','))
}

async function roundtripFormat(fmt: 'gzip' | 'deflate' | 'deflate-raw', text: string) {
  const cs = new CompressionStream(fmt)
  const ds = new DecompressionStream(fmt)
  const src = new ReadableStream({
    start: (ctrl) => {
      const bytes = new TextEncoder().encode(text)
      ctrl.enqueue(bytes.subarray(0, 6))
      ctrl.enqueue(bytes.subarray(6))
      ctrl.close()
    },
  })
  const out = src.pipeThrough(cs).pipeThrough(ds)
  const reader = out.getReader()
  const parts: Uint8Array[] = []
  let allU8 = true
  while (true) {
    const step = await reader.read()
    if (step.done) break
    if (!(step.value instanceof Uint8Array)) allU8 = false
    parts.push(step.value)
  }
  reader.releaseLock()
  return { text: Buffer.concat(parts).toString('utf8'), allU8 }
}

function testWebCompressionInstance() {
  const cs = new WebCS('gzip')
  const ds = new WebDS('gzip')
  console.log(
    'wcomp-inst',
    cs instanceof CompressionStream,
    cs instanceof WebCS,
    cs instanceof TransformStream,
    ds instanceof DecompressionStream,
    ds instanceof WebDS,
  )
}

async function testWebCompression() {
  testWebCompressionInstance()
  const rGzip = await roundtripFormat('gzip', 'gzip-stream-payload-你好!')
  const rDef = await roundtripFormat('deflate', 'deflate-stream-payload-123')
  const rRaw = await roundtripFormat('deflate-raw', 'raw-deflate-payload-xyz')
  console.log('wcomp-rt', rGzip.text, rGzip.allU8, rDef.text, rDef.allU8, rRaw.text, rRaw.allU8)
  let badFmt = false
  try {
    new CompressionStream('brotli-bad' as any)
  } catch (e: any) {
    badFmt = e.name === 'TypeError'
  }
  console.log('wcomp-err', badFmt)
}

async function testConsoleAndNextTick() {
  const out = new PassThrough()
  const err = new PassThrough()
  const outs: string[] = []
  const errs: string[] = []
  out.setEncoding('utf8')
  err.setEncoding('utf8')
  out.on('data', (s: string) => outs.push(s))
  err.on('data', (s: string) => errs.push(s))

  const con = new Console(out, err)
  console.log('con-inst', con instanceof Console)
  con.log('hello %s %d', 'jex', 23)
  con.info('info-line')
  con.warn('warn-%s', 'msg')
  con.error('err-line')
  con.assert(true, 'skip')
  con.assert(false, 'boom', 7)
  con.time('t1')
  con.timeEnd('t1')
  out.end()
  err.end()

  const outLines = outs.join('').trim().split('\n')
  const errLines = errs.join('').trim().split('\n')
  console.log('con-out', outLines[0], outLines[1], outLines[2].startsWith('t1: '), errLines.join('|'))

  let badCon = ''
  try {
    new Console(123 as any)
  } catch (e: any) {
    badCon = `${e.name}:${e.code}`
  }
  console.log('con-err', badCon)

  const order: string[] = []
  const done = new Promise<void>((resolve) => {
    setTimeout(() => {
      Promise.resolve().then(() => {
        order.push('promise')
        resolve()
      })
      process.nextTick(
        (a: string, b: number) => {
          order.push(`nt:${a}:${b}`)
          process.nextTick(() => order.push('nt2'))
        },
        'ok',
        42,
      )
    }, 0)
  })
  await done
  console.log('nextTick', order.join(','))
}

function cipherRoundtripLen(key: Buffer, iv: Buffer, i: number): number {
  const c = crypto.createCipheriv('aes-256-gcm', key, iv)
  const ct = Buffer.concat([c.update(`msg-${i}`), c.final()])
  const tag = c.getAuthTag()
  const d = crypto.createDecipheriv('aes-256-gcm', key, iv)
  d.setAuthTag(tag)
  return Buffer.concat([d.update(ct), d.final()]).length
}

async function runLong() {
  const key = Buffer.from(KEY32_HEX, 'hex')
  const iv = Buffer.from(IV12_HEX, 'hex')
  let total = 0
  for (let i = 0; i < 150; i++) {
    total += cipherRoundtripLen(key, iv, i)
    const r = await roundtripFormat('gzip', `zip-${i}`)
    total += r.text.length
    const ptStream = new PassThrough()
    const con = new Console(ptStream)
    con.log('n=%d', i)
    await new Promise<void>((resolve) => {
      ptStream.on('close', () => resolve())
      ptStream.resume()
      ptStream.end()
    })
    await new Promise<void>((resolve) => process.nextTick(() => resolve()))
  }
  console.log('long', total)
}

if (process.argv[2] === 'long') {
  runLong()
} else {
  testGcm()
  testCbcCtrEcb()
  testChaChaAndErrors()
  testWebCompression().then(() => testConsoleAndNextTick())
}
