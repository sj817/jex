function counter() {
  let n = 0
  return [
    () => {
      n++
      return n
    },
    () => n,
  ]
}
function ticker() {
  let n = 1
  return [() => n++, () => ++n]
}
const ticks = ticker()
console.log(ticks[0](), ticks[1]())
const c = counter()
console.log(c[0](), c[1](), c[0]())
const getters: any[] = []
for (let i = 0; i < 3; i++) {
  getters.push(() => i)
}
console.log(getters.map((fn) => fn()).join(','))
const items = [1, 2, 3]
console.log(
  items
    .map((x, i, a) => {
      if (i === 0) {
        a[1] = 7
        a.push(4)
      }
      return x
    })
    .join(','),
)
function cycle() {
  const arr: any[] = []
  arr.push(() => arr)
}
function self() {
  let fn: any = null
  fn = () => fn
}
if (process.argv[2] === 'cycle') cycle()
if (process.argv[2] === 'self') self()
