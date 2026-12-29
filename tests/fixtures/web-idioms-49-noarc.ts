// Stage 21 ARC & --no-arc fixture: __proto__, computed Symbol members, ctor override, mutual recursion, switch lex.
const K = Symbol('k')

class Box {
  v: number
  constructor(v: number) {
    this.v = v
  }
  get [K]() {
    return this.v * 10
  }
  ['double']() {
    return this.v * 2
  }
}

class CtorOverride {
  constructor(x: number) {
    // biome-ignore lint/correctness/noConstructorReturn: intentional ES constructor override test
    return { ok: x + 1 } as unknown as CtorOverride
  }
}

function parity(n: number): boolean {
  const isEven = (k: number): boolean => (k === 0 ? true : isOdd(k - 1))
  const isOdd = (k: number): boolean => (k === 0 ? false : isEven(k - 1))
  return isEven(n)
}

function selfCount(n: number): number {
  const step = (k: number): number => (k <= 0 ? 0 : k + step(k - 1))
  return step(n)
}

function pick(n: number): number {
  switch (n) {
    case 1:
      const a = 11
      return a
    case 2:
      const b = 22
      return b
    default:
      return 0
  }
}

const mode = process.argv[2] ?? ''
const iters = mode === 'long' ? 1000 : 2
let total = 0
for (let i = 0; i < iters; i++) {
  const proto = { bonus: 3 }
  const obj = { __proto__: proto, base: i } as unknown as { bonus: number; base: number }
  const b = new Box(4)
  const k = 'double'
  const ov = new CtorOverride(i) as unknown as { ok: number }
  total += obj.bonus + b[K] + b[k]() + ov.ok + (parity(6) ? 1 : 0) + selfCount(4) + pick(2)
}
console.log(total)
