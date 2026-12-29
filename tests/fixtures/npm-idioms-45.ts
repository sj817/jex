const longRun = process.argv[2] === 'long'
const rounds = longRun ? 200 : 12

async function runRound(n: number): Promise<number> {
  let acc = 0
  const box: { v: number; tag?: string } = { v: n }
  for (let i = 0; i < 4; i++) {
    acc += (box.v += i)
    const msg = ((box.tag ??= `r${n}`), box.tag)
    if (msg.length < 2) throw new Error('unexpected')
  }
  const fact = function f(k: number): number {
    return k <= 1 ? 1 : [k].map((x) => x * f(x - 1))[0]
  }
  const makeLabel = () => `${prefix}:${fact(4)}`
  const prefix = `k${n}`
  const res = helper(n)
  function helper(x: number): number {
    return leaf(x) + acc
  }
  function leaf(x: number): number {
    return x * 2
  }
  const arr = new Array(3)
  arr[0] = makeLabel()
  const ok =
    [0, 1, '', 'x'].filter(Boolean).length === 2 &&
    Array.isArray(arr) &&
    box.hasOwnProperty('v') &&
    Object.prototype === Object.prototype &&
    /\p{ID_Continue}\.\.\.[>\]]$/u.test('<items...>')
  let asyncAcc = res
  const fin = ((asyncAcc += await Promise.resolve(1)), asyncAcc)
  return ok ? fin : -1
}

let total = 0
for (let i = 0; i < rounds; i++) {
  total += await runRound(i)
}
const proc: any = process || {}
console.log(rounds, total, typeof proc.platform === 'string')
