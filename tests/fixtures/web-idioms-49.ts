// Stage 21 ARC fixture: owner-bound closures, mutual recursion, __proto__, Symbol class members, Response stream, cycles.
const SYM = Symbol('s')

class Service {
  #tag: string
  run = (x: number) => this.#compute(x)

  constructor(tag: string) {
    this.#tag = tag
    this.bound = this.bound.bind(this)
  }

  get [SYM]() {
    return this.#tag
  }

  #compute(x: number) {
    return `${this.#tag}:${x}`
  }

  bound(x: number) {
    return this.run(x + 1)
  }
}

class BadCycle {
  self: unknown
  constructor() {
    this.self = this
  }
}

function mutualRun(n: number): number {
  let acc = 0
  let i = 0
  const next = () => {
    if (i < n) loop()
  }
  const loop = () => {
    acc += ++i
    next()
  }
  loop()
  return acc
}

const mode = process.argv[2] ?? ''
if (mode === 'class-self') {
  new BadCycle()
} else if (mode === 'self-fn-cycle') {
  const f = (() => 1) as (() => number) & { back?: unknown }
  f.back = f
} else {
  const count = mode === 'long' ? 1000 : 2
  let last = ''
  let sum = 0
  for (let i = 0; i < count; i++) {
    const svc = new Service(`s${i}`)
    const fn = svc.run
    const b = svc.bound
    last = `${fn(i)}|${b(i)}|${svc[SYM]}`
    sum += mutualRun(4)
  }
  const proto = { tag: 'p' }
  const child = { __proto__: proto, n: 7 } as unknown as { tag: string; n: number }
  const arr: number[] = []
  arr[3] = 5
  arr[3]++
  const r1 = new Response('hello', { status: 202, headers: { 'x-a': '1' } })
  const r2 = new Response(r1.body, r1)
  console.log(last, sum, child.tag, arr.length, arr[3], r2.status, await r2.text())
}
