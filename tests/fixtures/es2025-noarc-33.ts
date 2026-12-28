import { types } from 'node:util'

function run(rounds: number) {
  let total = 0
  let printed = false
  for (let r = 0; r < rounds; r++) {
    outer: for (let i = 0; i < 3; i++) {
      for (let j = 0; j < 3; j++) {
        if (i === 1 && j === 1) continue outer
        if (i === 2 && j === 1) break outer
        total += i + j
      }
    }
    const Box = class NamedBox {
      v: number
      constructor(v: number) {
        this.v = v
      }
      static make(v: number) {
        return new NamedBox(v)
      }
    }
    const b = Box.make(3)
    total += b.v
    const show = !printed
    printed = true
    {
      using _d = {
        [Symbol.dispose]() {
          if (show) console.log('DISPOSED_NOARC')
        },
      }
    }
    const e = new SuppressedError('e1', 'e2', 'm')
    const descs: any = Object.getOwnPropertyDescriptors({ a: 1 })
    if (
      Error.isError(e) &&
      e instanceof SuppressedError &&
      descs.a.value === 1 &&
      types.isInt32Array(new Int32Array(2)) &&
      !types.isProxy({})
    ) {
      total += 1
    }
  }
  return total
}

console.log('NOARC33:', run(process.argv[2] === 'long' ? 80 : 5))
