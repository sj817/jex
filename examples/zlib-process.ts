import { execFileSync, spawn } from 'node:child_process'
import { join } from 'node:path'
import { performance } from 'node:perf_hooks'
import { StringDecoder } from 'node:string_decoder'
import { setTimeout as delay } from 'node:timers/promises'
import { crc32, gunzipSync, gzipSync } from 'node:zlib'

async function main() {
  const label = process.argv[2] ?? 'Jex'

  const ab = new ArrayBuffer(12)
  const dv = new DataView(ab)
  dv.setInt32(0, 0x01020304, false)
  dv.setFloat64(4, 3.5, true)
  const u8 = new Uint8Array(ab)
  const i32 = new Int32Array(ab, 0, 1)

  const blob = new Blob([`hello:${label}`], { type: 'text/plain' })
  const file = new File([blob, '!'], 'greeting.txt', { type: 'text/plain', lastModified: 1000 })
  const payload = await file.text()

  const gz = gzipSync(payload)
  const raw = gunzipSync(gz).toString('utf8')
  const sum = crc32(raw)

  const dec = new StringDecoder('utf8')
  const utf8Bytes = Buffer.from('你好', 'utf8')
  const decoded = dec.write(utf8Bytes.subarray(0, 4)) + dec.end(utf8Bytes.subarray(4))

  const cmd =
    process.platform === 'win32'
      ? join(process.env.SystemRoot ?? 'C:\\Windows', 'System32', 'cmd.exe')
      : '/bin/sh'
  const syncArgs =
    process.platform === 'win32'
      ? ['/d', '/c', 'echo', `sync-${label}`]
      : ['-c', `echo sync-${label}`]
  const syncOut = execFileSync(cmd, syncArgs, { encoding: 'utf8' }).trim()

  const spawnArgs =
    process.platform === 'win32'
      ? ['/d', '/c', 'echo', `async-${label}`]
      : ['-c', `echo async-${label}`]
  const asyncOut = await new Promise<string>((resolve) => {
    const child = spawn(cmd, spawnArgs)
    let out = ''
    child.stdout.on('data', (chunk: Buffer) => {
      out += chunk.toString('utf8')
    })
    child.on('close', (code: number) => {
      resolve(`${out.trim()}:${code}`)
    })
  })

  const delayed = await delay(5, 'ok')
  const perfOk = performance.timeOrigin > 0 && performance.now() >= 0

  console.log(
    u8[0],
    u8[3],
    dv.getFloat64(4, true),
    i32.length,
    file.name,
    raw,
    sum,
    decoded,
    syncOut,
    asyncOut,
    delayed,
    perfOk,
  )
}

main()
