// Native Buffer/Uint8Array binary framing + async timer event loop example.
function sleep(ms: number): Promise<void> {
  return new Promise((resolve) => {
    setTimeout(() => resolve(), ms)
  })
}

function encodeFrame(kind: number, text: string): Buffer {
  const payload = Buffer.from(text, 'utf8')
  const frame = Buffer.alloc(6 + payload.length)
  frame.writeUInt16BE(kind, 0)
  frame.writeUInt32BE(payload.length, 2)
  payload.copy(frame, 6)
  return frame
}

function decodeFrame(frame: Buffer): string {
  const kind = frame.readUInt16BE(0)
  const len = frame.readUInt32BE(2)
  const body = frame.subarray(6, 6 + len).toString('utf8')
  return `#${kind}(${len}):${body}`
}

async function main() {
  const msg = process.argv[2] ?? 'Hello Jex 世界'
  const raw = encodeFrame(0x0102, msg)
  const b64 = raw.toString('base64url')
  const restored = Buffer.from(b64, 'base64url')
  console.log('frame', raw.toString('hex').slice(0, 12), raw.equals(restored), decodeFrame(restored))

  const ticks: string[] = []
  const t0 = performance.now()
  await sleep(5)
  ticks.push('after-sleep')
  await new Promise<void>((resolve) => {
    let n = 0
    let id = 0
    id = setInterval(() => {
      n++
      ticks.push('tick' + n)
      if (n === 2) {
        clearInterval(id)
        resolve()
      }
    }, 2)
  })
  const elapsed = performance.now() - t0
  console.log('timers', ticks.join(','), elapsed >= 0)
}

main()
