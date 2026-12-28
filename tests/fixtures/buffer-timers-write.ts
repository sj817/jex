// Buffer/Uint8Array in-place mutation + event loop timers & immediates (ARC only).
const mode = process.argv[2]

if (mode === 'uncaught-timer') {
  setTimeout(() => {
    console.log('should-not-run')
  }, 50)
  const iv = setInterval(() => {
    console.log('interval-should-not-run')
  }, 40)
  setTimeout(() => {
    throw new Error('timer-boom')
  }, 1)
  void iv
}

function catchName(fn: () => any): string {
  try {
    fn()
    return 'ok'
  } catch (e: any) {
    return e.name
  }
}

async function main() {
  if (mode === 'uncaught-timer') return

  // In-place byte writes, clamping, shared subarray vs Buffer.slice vs Uint8Array.slice.
  const buf = Buffer.alloc(8)
  buf[0] = 257
  buf[1] = -1
  buf[99] = 123
  const sub = buf.subarray(2, 6)
  sub[0] = 0xaa
  const bSlice = buf.slice(2, 6)
  bSlice[1] = 0xbb

  const u = new Uint8Array([1, 2, 3, 4])
  const uSub = u.subarray(1, 3)
  uSub[0] = 99
  const uSlice = u.slice(1, 3)
  uSlice[1] = 77

  // fill, set (including overlapping), copy (including overlapping), write (UTF-8 boundary), int writes.
  const f1 = Buffer.alloc(6)
  f1.fill('xy', 1, 5)
  const s1 = new Uint8Array([10, 20, 30, 40, 50])
  s1.set(s1.subarray(0, 3), 2)
  const c1 = Buffer.from('abcdef')
  const copied = c1.copy(c1, 2, 0, 4)
  const w1 = Buffer.alloc(6, 0x2e)
  const wn1 = w1.write('你好', 0, 4, 'utf8')
  const w2 = Buffer.alloc(4)
  const wn2 = w2.write('deadbeef', 0, 4, 'hex')

  const ib = Buffer.alloc(11)
  const o1 = ib.writeUInt8(0xfe, 0)
  const o2 = ib.writeUInt16BE(0x1234, o1)
  const o3 = ib.writeUInt16LE(0x5678, o2)
  const o4 = ib.writeUInt32BE(0x89abcdef, o3)
  const o5 = ib.writeUInt32LE(0x01020304, 7)

  console.log(
    'mut',
    buf.toString('hex'),
    u.join(','),
    uSlice.join(','),
    f1.toString('hex'),
    s1.join(','),
    copied,
    c1.toString('utf8'),
    wn1,
    w1.toString('utf8'),
    wn2,
    w2.toString('hex'),
    o5,
    ib.toString('hex'),
    catchName(() => s1.set([1, 2, 3], 4)),
    catchName(() => ib.writeUInt32BE(1, 9)),
  )

  // Timers metadata, error validation, ordering, args forwarding, cancellation, intervals & immediates.
  console.log(
    'tmeta',
    typeof setTimeout,
    typeof clearTimeout,
    typeof setInterval,
    typeof clearInterval,
    typeof setImmediate,
    typeof clearImmediate,
    catchName(() => setTimeout(123 as any)),
    catchName(() => setImmediate(123 as any)),
  )

  const log: string[] = []
  const cancelledId = setTimeout(() => log.push('NEVER-T'), 5)
  clearTimeout(cancelledId)
  clearTimeout(undefined as any)
  clearTimeout(null as any)

  const cancelledImm = setImmediate(() => log.push('NEVER-I'))
  clearImmediate(cancelledImm)

  await new Promise<void>((resolve) => {
    setTimeout(
      (a: string, b: number) => {
        log.push(`t1:${a}:${b}`)
        queueMicrotask(() => log.push('mt-after-t1'))
        setImmediate(() => {
          log.push('imm1')
          setImmediate(() => {
            log.push('imm-next-turn')
            resolve()
          })
        })
        setImmediate(() => log.push('imm2'))
      },
      2,
      'arg',
      7,
    )
    setTimeout(() => log.push('t2'), 80)
  })
  // Wait for t2 to fire as well.
  await new Promise<void>((resolve) => setTimeout(() => resolve(), 110))

  // Interval + clearTimeout interoperability.
  let ivCount = 0
  await new Promise<void>((resolve) => {
    let id = 0
    id = setInterval(() => {
      ivCount++
      log.push('iv' + ivCount)
      if (ivCount === 3) {
        clearTimeout(id)
        resolve()
      }
    }, 2)
  })
  console.log('events', log.join(','))

  // Stress test: 10,000 buffer mutations + 300 immediate ticks.
  const rounds = mode === 'long' ? 10000 : 30
  let sum = 0
  for (let i = 0; i < rounds; i++) {
    const tmp = Buffer.alloc(8)
    tmp.writeUInt32BE(i, 0)
    tmp.writeUInt32LE(i + 1, 4)
    sum += tmp.readUInt32BE(0) % 13
  }
  const immRounds = mode === 'long' ? 300 : 10
  for (let i = 0; i < immRounds; i++) {
    await new Promise<void>((resolve) => setImmediate(() => resolve()))
    sum += 1
  }
  console.log('stress', sum)
}

main()
