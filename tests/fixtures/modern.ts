let calls = 0
function tick() {
  return ++calls
}
function pack({ name: label = 'guest', ...other }: any = {}, base = label, ...rest: any[]) {
  return `${base}:${other.x ?? 0}:${rest.join('-')}`
}
const root = { name: 'Jex', x: 1 }
const obj = { x: 0, ...root, y: 3 }
const { name, ...tail } = obj
const [first, , third = 42, ...more] = [1, 2, undefined, 4, 5]
console.log(name, tail.x, tail.y, tail.name, first, third, more.join())
console.log(pack(), pack(...([obj, undefined, 4, 5] as const)))
console.log([...[1, 2], 3, ...'a😊'].join('/'))
let a = 1,
  b = 2
;[a, b] = [b, a]
;({ x: b } = obj)
console.log(a, b)
const absent: any = null
console.log(absent?.[tick()].x, absent?.(tick()), obj?.name?.toUpperCase(), calls)
console.log(false && tick(), true || tick(), 0 ?? tick(), null ?? tick(), calls)
const fn = (x = tick()) => x
console.log(fn(0), fn(), fn?.(9), calls)
const tools = { run: fn }
console.log(tools?.run(7), tools.run?.(8), absent?.run(tick()), calls)
const inputs = ['keep']
console.log([0].map((_, i) => pack(...([root, i, ...inputs] as const))).join())
for (const value of [1, 2, 3]) {
  console.log((() => value)())
}
console.log([1, 2].map((...args) => args.length).join())
let text = ''
for (const c of '中😊') text += `[${c}]`
console.log(text)
for (const [x, y = 3] of [[1], [2, 4]]) console.log(x + y)
console.log(Math.max(...[3, 7]), ...[4, 5])
const count = process.argv[2] === 'long' ? 10000 : 2
let last = ''
for (let i = 0; i < count; i++) {
  const [x, ...xs] = [i, 1, 2]
  last = `${x}:${xs.join()}`
}
console.log(last)
if (process.argv[2] === 'bad') console.log([...(1 as any)])
if (process.argv[2] === 'null') {
  const { x } = absent
  console.log(x)
}
