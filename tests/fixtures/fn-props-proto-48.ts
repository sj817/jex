// Stage 20 ARC fixture: function props, ES5 constructors, prototype getters/setters, cycles, long loop.
function Counter(this: any, start: number) {
  this.val = start
}
;(Counter as any).prototype.inc = function (this: any, by: number) {
  this.val += by
  return this.val
}
Object.defineProperty((Counter as any).prototype, 'doubled', {
  get(this: any) {
    return this.val * 2
  },
  set(this: any, v: number) {
    this.val = v / 2
  },
})

const mode = process.argv[2] ?? ''
if (mode === 'fn-cycle') {
  const f: any = () => 1
  f.self = f
} else if (mode === 'proto-cycle') {
  const a: any = {}
  const b: any = Object.create(a)
  Object.setPrototypeOf(a, b)
} else if (mode === 'assign-cycle') {
  const f: any = () => 1
  Object.assign(f, { back: f })
} else {
  const c = new (Counter as any)(10)
  const r1 = c.inc(5)
  const r2 = c.doubled
  c.doubled = 40
  const r3 = c.val
  const fn: any = (x: number) => x + 1
  fn.meta = 'ok'
  fn.add = function (this: any, k: number) {
    return this.meta + ':' + k
  }
  console.log(r1, r2, r3, c instanceof (Counter as any), fn.add(7))

  const count = mode === 'long' ? 2000 : 2
  let last = 0
  for (let i = 0; i < count; i++) {
    const tmp: any = () => i
    tmp.n = i
    const inst = new (Counter as any)(tmp.n)
    last = inst.inc(1)
  }
  console.log(last)
}
