let trace = ''
function mark(n: number) {
  trace += n
  return n
}
for (let i = 0; i < 6; i++) {
  try {
    switch (i) {
      case mark(0):
        continue
      case mark(1):
        trace += 'a'
      case mark(2):
        trace += 'b'
        break
      default:
        trace += 'c'
        break
      case mark(4):
        trace += 'd'
    }
    if (i === 4) break
  } finally {
    trace += '!'
  }
}
let i = 0
do {
  i++
  if (i < 3) continue
  trace += i
} while (i < 4)
while (true) {
  break
}
for (const v of [7, 8, 9]) {
  if (v === 8) continue
  trace += v
}
console.log(
  trace,
  typeof undefined,
  typeof null,
  typeof false,
  typeof 0,
  typeof 'a',
  typeof [],
  typeof mark,
  typeof neverDeclared,
)
console.log(void mark(8), trace)
class A {}
console.log(typeof A, typeof new A())
function go() {
  try {
    return 'first'
  } finally {
    return 'second'
  }
}
console.log(go())
switch (5) {
  case 0:
    console.log('miss')
    break
  default: {
    const v = 'default'
    console.log(v)
  }
  case 8:
    console.log('fallthrough')
}
let loops = 0
do {
  loops++
  if (loops === 2) break
} while (true)
console.log(loops)
