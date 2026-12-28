import { EventEmitter, on } from 'node:events'
import { setInterval as setIntervalAsync } from 'node:timers/promises'
import { types } from 'node:util'

const log: string[] = []

// 1. Labeled break / continue
outer: for (let i = 0; i < 3; i++) {
  for (let j = 0; j < 3; j++) {
    if (i === 1 && j === 1) continue outer
    if (i === 2 && j === 1) break outer
    log.push(`${i}:${j}`)
  }
}

// 2. Class expression & Error.isError
const TagError = class CustomTag extends Error {
  tag: string
  constructor(tag: string, msg: string) {
    super(msg)
    this.tag = tag
  }
  static of(tag: string) {
    return new CustomTag(tag, `err:${tag}`)
  }
}
const te = TagError.of('net')

// 3. Explicit resource management (using / await using)
const order: string[] = []
{
  using _a = {
    [Symbol.dispose]() {
      order.push('a')
    },
  }
  await using _b = {
    async [Symbol.asyncDispose]() {
      order.push('b')
    },
  }
  order.push('body')
}

// 4. Promise.try, ArrayBuffer.transfer & util.types
const sum = await Promise.try((a: number, b: number) => a + b, 19, 23)
const ab = new ArrayBuffer(3)
new Uint8Array(ab).set([7, 8, 9])
const ab2 = ab.transfer(5)

// 5. timers/promises.setInterval & events.on
const ticks: string[] = []
for await (const v of setIntervalAsync(1, 't')) {
  ticks.push(v)
  if (ticks.length === 2) break
}
const ee = new EventEmitter()
setTimeout(() => {
  ee.emit('msg', 'hi', 1)
  ee.emit('msg', 'bye', 2)
}, 1)
const msgs: string[] = []
for await (const [word, n] of on(ee, 'msg')) {
  msgs.push(`${word}:${n}`)
  if (msgs.length === 2) break
}

console.log('lbl:', log.join(','))
console.log('cls:', te.tag, te.message, Error.isError(te), types.isAsyncFunction(async () => {}))
console.log('use:', order.join(','))
console.log('buf:', sum, ab.detached, ab2.byteLength, [...new Uint8Array(ab2)].join(','))
console.log('async:', ticks.join(','), msgs.join(','), ee.listenerCount('msg'))
