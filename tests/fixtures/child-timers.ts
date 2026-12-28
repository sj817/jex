import { spawn } from 'node:child_process'
import { join } from 'node:path'
import { StringDecoder } from 'node:string_decoder'
import timers from 'node:timers'
import timersPromises from 'node:timers/promises'

async function testMutableBinary() {
  const ab = new ArrayBuffer(16)
  const dv = new DataView(ab)
  const u8 = new Uint8Array(ab)
  const i32 = new Int32Array(ab)
  const f64 = new Float64Array(ab, 8, 1)

  dv.setInt32(0, 0x12345678, true)
  dv.setFloat64(8, -12.5, true)
  console.log(u8[0], u8[1], u8[2], u8[3], i32[0] === 0x12345678, f64[0])

  i32[1] = -99
  console.log(dv.getInt32(4, true))

  const sub = i32.subarray(0, 2)
  sub[0] = 777
  console.log(i32[0])

  const clamped = new Uint8ClampedArray(3)
  clamped[0] = -10
  clamped[1] = 128
  clamped[2] = 999
  clamped.set([5, 6], 1)
  console.log(clamped.join(','))

  const filled = new Int16Array(4)
  filled.fill(-7, 1, 3)
  console.log(filled.join(','))

  const rand = new Int32Array(4)
  const ret = crypto.getRandomValues(rand)
  console.log(ret === rand, rand.byteLength)

  try {
    crypto.getRandomValues(new Float32Array(2) as any)
    console.log('missed-float-rand')
  } catch (e: any) {
    console.log(e instanceof Error, e.name)
  }
}

async function testBlobAndHttpBody() {
  const blob = new Blob(['hello ', 'blob'], { type: 'text/plain' })
  const txt = await blob.text()
  const bs = await blob.bytes()
  const ab = await blob.arrayBuffer()
  console.log(txt, bs.length, new Uint8Array(ab).toString() === bs.toString(), ab.byteLength)

  const res = new Response(new Blob(['resp-blob'], { type: 'text/x-demo' }))
  const res2 = res.clone()
  const resAb = await res.arrayBuffer()
  const gotBlob = await res2.blob()
  console.log(
    res.headers.get('content-type'),
    Buffer.from(resAb).toString('utf8'),
    gotBlob instanceof Blob,
    await gotBlob.text(),
  )

  const req = new Request('http://example.com/bin', {
    method: 'POST',
    body: new Int32Array([0x01020304]),
  })
  const reqAb = await req.arrayBuffer()
  console.log(reqAb.byteLength, new Int32Array(reqAb)[0] === 0x01020304)
}

function testStringDecoder() {
  const d1 = new StringDecoder('utf8')
  const euro = Buffer.from([0xe2, 0x82, 0xac])
  const p1 = d1.write(euro.subarray(0, 1))
  const p2 = d1.write(euro.subarray(1, 2))
  const p3 = d1.write(euro.subarray(2, 3))
  const p4 = d1.end()
  console.log(d1 instanceof StringDecoder, d1.encoding, p1 === '', p2 === '', p3, p4 === '')

  const d2 = new StringDecoder('utf8')
  const emoji = Buffer.from('😀', 'utf8')
  const e1 = d2.write(emoji.subarray(0, 2))
  const e2 = d2.end(emoji.subarray(2))
  console.log(e1 === '', e2)

  const d3 = new StringDecoder('utf8')
  const bad = d3.write(Buffer.from([0xe2, 0x82])) + d3.end()
  console.log(bad.charCodeAt(0) === 0xfffd)

  const d4 = new StringDecoder('base64')
  const b64 = d4.write(Buffer.from([0x61])) + d4.write(Buffer.from([0x62, 0x63])) + d4.end()
  console.log(b64)
}

async function testTimersModules() {
  const order: string[] = []
  const t = timers.setTimeout(() => order.push('cancel-me'), 50)
  timers.clearTimeout(t)
  const v1 = await timersPromises.setImmediate('imm-ok')
  const v2 = await timers.promises.setTimeout(5, 'to-ok')
  console.log(v1, v2, order.length)

  const ac = new AbortController()
  const p = timersPromises.setTimeout(500, 'never', { signal: ac.signal })
  ac.abort()
  try {
    await p
    console.log('missed-abort')
  } catch (e: any) {
    console.log(e instanceof Error, e.name)
  }

  const ac2 = new AbortController()
  ac2.abort()
  try {
    await timersPromises.setImmediate('never', { signal: ac2.signal })
    console.log('missed-imm-abort')
  } catch (e: any) {
    console.log(e instanceof Error, e.name)
  }
}

async function testChildSpawn() {
  const cmd =
    process.platform === 'win32'
      ? join(process.env.SystemRoot ?? 'C:\\Windows', 'System32', 'cmd.exe')
      : '/bin/sh'

  const outArgs =
    process.platform === 'win32'
      ? ['/d', '/c', 'echo out-line & echo err-line 1>&2']
      : ['-c', 'echo out-line; echo err-line 1>&2']
  const res1 = await new Promise<string>((resolve) => {
    const child = spawn(cmd, outArgs)
    let out = ''
    let err = ''
    let exited = -1
    child.stdout.on('data', (c: Buffer) => {
      out += c.toString('utf8')
    })
    child.stderr.on('data', (c: Buffer) => {
      err += c.toString('utf8')
    })
    child.on('exit', (code: number) => {
      exited = code
    })
    child.on('close', (code: number) => {
      resolve(`${child.pid > 0}:${out.trim()}:${err.trim()}:${exited}:${code}`)
    })
  })
  console.log(res1)

  const catCmd =
    process.platform === 'win32'
      ? join(process.env.SystemRoot ?? 'C:\\Windows', 'System32', 'findstr.exe')
      : '/bin/cat'
  const catArgs = process.platform === 'win32' ? ['.*'] : []
  const res2 = await new Promise<string>((resolve) => {
    const child = spawn(catCmd, catArgs)
    let out = ''
    child.stdout.on('data', (c: Buffer) => {
      out += c.toString('utf8')
    })
    child.on('close', (code: number) => {
      resolve(`${out.trim()}:${code}`)
    })
    child.stdin.write('hello-stdin\n')
    child.stdin.end()
  })
  console.log(res2)

  const killRes = await new Promise<string>((resolve) => {
    const child = spawn(catCmd, catArgs)
    let exitInfo = ''
    child.on('exit', (code: number | null, sig: string | null) => {
      exitInfo = `${code}:${sig}`
    })
    child.on('close', (code: number | null, sig: string | null) => {
      resolve(`${child.killed}:${exitInfo}:${code}:${sig}`)
    })
    child.kill()
  })
  console.log(killRes)

  const errRes = await new Promise<string>((resolve) => {
    const child = spawn('jex_definitely_missing_binary_xyz_999', [])
    child.on('error', (e: any) => {
      resolve(`${e instanceof Error}:${e.code}`)
    })
  })
  console.log(errRes)
}

async function run() {
  if (process.argv[2] === 'long') {
    let acc = 0
    for (let i = 0; i < 1000; i++) {
      const ab = new ArrayBuffer(8)
      const dv = new DataView(ab)
      dv.setInt32(0, i, true)
      acc += new Int32Array(ab)[0]
      const dec = new StringDecoder('utf8')
      acc += (dec.write(Buffer.from('ab')) + dec.end()).length
      const b = new Blob(['x'])
      acc += (await b.arrayBuffer()).byteLength
    }
    const v = await timersPromises.setImmediate(acc)
    console.log('long', v)
    return
  }
  await testMutableBinary()
  await testBlobAndHttpBody()
  testStringDecoder()
  await testTimersModules()
  await testChildSpawn()
}

run()
