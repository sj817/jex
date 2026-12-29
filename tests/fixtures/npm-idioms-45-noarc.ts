const longRun = process.argv[2] === 'long'
const rounds = longRun ? 100 : 10

function runNoArc(n: number): number {
  let x = n + 0.7
  const m = (x |= 0)
  let a = 0
  let b = 0
  const pair = ([a, b] = [m, m + 1])
  const seq = ((a += 2), (b += 3), a + b + pair.length)
  const fact = function f(k: number): number {
    return k <= 1 ? 1 : k * f(k - 1)
  }
  const hoisted = outerFn(3)
  function outerFn(v: number): number {
    return innerFn(v) + m
  }
  function innerFn(v: number): number {
    return v <= 1 ? 1 : v + innerFn(v - 1)
  }
  const truthy = [0, 1, '', 'ok'].filter(Boolean)
  const isArr = Array.isArray
  const empty = new Array(2)
  const rec = { k: 1 }
  const protoOk = Object.prototype === Object.prototype && Object.prototype !== Array.prototype
  const reOk = /\p{ID_Continue}\.\.\.[>\]]$/u.test('<a...>') && /^\p{L}+$/u.test('Jex')
  return seq + fact(4) + hoisted + truthy.length + empty.length + (isArr(empty) && rec.hasOwnProperty('k') && protoOk && reOk ? 1 : 0)
}

let total = 0
for (let i = 0; i < rounds; i++) {
  total += runNoArc(i)
}
const proc: any = process || {}
console.log(rounds, total, typeof proc.platform === 'string', (globalThis as any).Deno === undefined)
