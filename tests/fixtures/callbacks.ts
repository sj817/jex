import { triple, offset } from './functions.ts'
function make(x: number) {
  return (y: number) => (z: number) => x + y + z
}
function apply(fn: any, x: number) {
  return fn(x)
}
const a = [1, 2, 3, 4]
const alias = triple
const f = make(1)(2)
console.log(alias === triple, f === f, f === make(1)(2), apply(f, 3))
console.log(
  a
    .map(triple)
    .map(offset)
    .filter((x, i, arr) => x + i > arr.length)
    .join(','),
)
console.log(
  a.reduce((acc, x) => acc + x),
  a.reduce((acc, x, i, arr) => acc + x + i + arr.length, 1),
)
let called = 0
a.forEach(function (x) {
  called += x
})
console.log(
  called,
  a.some((x) => x > 2),
  a.every((x) => x < 5),
  a.find((x) => x > 1),
  a.findIndex((x) => x > 9),
)
console.log(
  [].every((x) => x),
  [].some((x) => x),
  [].find((x) => x),
  [].reduce((a, b) => a + b, 42),
)
const list = [4, 7].map((x) => () => x)
console.log(list[0](), list[1]())
const count = process.argv[2] === 'long' ? 10000 : 2
let last = make(0)(0)
for (let i = 0; i < count; i++) {
  last = make(i)(1)
}
console.log(last(7))
if (process.argv[2] === 'empty') console.log([].reduce((a, b) => a + b))
if (process.argv[2] === 'bad') console.log(a.map(1 as any))
