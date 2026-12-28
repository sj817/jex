import { format as sysFormat } from 'node:sys'

class Pair {
  a: number
  b: number
  constructor(a: number, b: number) {
    this.a = a
    this.b = b
  }
}

function addThis(this: any, n: number) {
  return this.base + n
}

function run(rounds: number) {
  let acc = 0
  for (let i = 0; i < rounds; i++) {
    const o = { base: 10, [Symbol.toStringTag]: 'RO' }
    acc += addThis.call(o, 5)
    acc += addThis.apply(o, [3])
    const b = addThis.bind(o, 2)
    acc += b()
    const p = Reflect.construct(Pair, [1, 2]) as Pair
    acc += (Reflect.get(p, 'a') as number) + (Reflect.has(p, 'b') ? 1 : 0)
    const qs = new ByteLengthQueuingStrategy({ highWaterMark: 8 })
    acc += qs.size(new Uint8Array(2))
    const me = new MessageEvent('message', { data: 'ok' })
    if (
      me instanceof MessageEvent &&
      me instanceof Event &&
      Object.prototype.toString.call(o) === '[object RO]' &&
      Object.prototype.hasOwnProperty.call(o, 'base') &&
      globalThis.Math.max(1, 2) === 2 &&
      navigator.hardwareConcurrency > 0 &&
      unescape(escape('a+b')) === 'a+b' &&
      sysFormat('%d', 1) === '1'
    ) {
      acc += 1
    }
  }
  return acc
}

console.log('NOARC34:', run(process.argv[2] === 'long' ? 80 : 5))
