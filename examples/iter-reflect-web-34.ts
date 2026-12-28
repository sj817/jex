import { format } from 'node:sys'

function* nums() {
  yield 1
  yield 2
  yield 3
  yield 4
  yield 5
  yield 6
}

// 1. ES2025 Iterator helpers
const picked = nums()
  .filter((x: number) => x % 2 === 0)
  .map((x: number) => x * 10)
  .drop(1)
  .take(2)
  .toArray()

// 2. DisposableStack & AsyncDisposableStack
const order: string[] = []
{
  using s = new DisposableStack()
  s.defer(() => order.push('d1'))
  s.adopt('db', (v: string) => order.push(`close:${v}`))
  order.push('body')
}
{
  await using as = new AsyncDisposableStack()
  as.defer(async () => {
    order.push('async-d1')
  })
}

// 3. Reflect, Function call/apply/bind, Object.prototype.toString.call & globalThis
const ctx: any = { base: 100, [Symbol.toStringTag]: 'DemoCtx' }
function add(this: any, a: number, b: number) {
  return this.base + a + b
}
const bound = add.bind(ctx, 5)
Reflect.set(ctx, 'extra', 7)

// 4. TextEncoderStream / TextDecoderStream, QueuingStrategy, MessageEvent & navigator
const enc = new TextEncoderStream()
const dec = new TextDecoderStream()
const writer = enc.writable.getWriter()
const reader = enc.readable.pipeThrough(dec).getReader()
writer.write('hello ')
writer.write('Jex!')
writer.close()
let streamed = ''
while (true) {
  const { value, done } = await reader.read()
  if (done) break
  streamed += value
}
const qs = new ByteLengthQueuingStrategy({ highWaterMark: 16 })
const me = new MessageEvent('message', { data: 'ok', origin: 'https://jex.local' })

console.log('iter:', picked.join(','))
console.log('stack:', order.join(','))
console.log(
  'refl:',
  add.call(ctx, 1, 2),
  add.apply(ctx, [3, 4]),
  bound(6),
  Reflect.get(ctx, 'extra'),
  Object.prototype.toString.call(ctx),
  globalThis.Math.max(3, 9),
)
console.log(
  'web:',
  streamed,
  qs.size(new Uint8Array(4)),
  me.data,
  navigator.hardwareConcurrency > 0,
  format('%s:%d', 'sys', 34),
)
