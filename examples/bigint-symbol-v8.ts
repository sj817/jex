import { isAscii, isUtf8 } from 'node:buffer'
import events from 'node:events'
import v8 from 'node:v8'

const big = 123456789012345678901234567890n
const res = big * 2n + 10n
console.log(res, BigInt.asUintN(16, -1n), typeof process.hrtime.bigint())

const sym = Symbol('tag')
const range = {
  [sym]: 'demo',
  [Symbol.iterator]: () => {
    let cur = 1
    return {
      next: () => (cur <= 3 ? { value: cur++, done: false } : { value: undefined, done: true }),
    }
  },
}
console.log(range[sym], [...range].join(','), Object.getOwnPropertySymbols(range).length)

const ac = new AbortController()
let fired = 0
const disp = events.addAbortListener(ac.signal, () => {
  fired += 1
})
disp[Symbol.dispose]()
ac.abort()
console.log('disposed:', fired)

const u16 = Buffer.from('Hi中', 'utf16le')
const b64 = Buffer.alloc(8)
b64.writeBigInt64BE(-9007199254740993n, 0)
console.log(u16.toString('utf16le'), b64.readBigInt64BE(0), isAscii(Buffer.from('ok')), isUtf8(Buffer.from('你好')))

const payload = { id: 99n, items: [1, 2], buf: Buffer.from('v8') }
const raw = v8.serialize(payload)
const back = v8.deserialize(raw) as { id: bigint; items: number[]; buf: Uint8Array }
console.log(back.id, back.items.join('-'), Buffer.from(back.buf).toString('utf8'), typeof v8.getHeapStatistics().used_heap_size)
