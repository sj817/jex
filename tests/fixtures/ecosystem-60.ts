const mode = process.argv[2] ?? ''
const iters = mode === 'long' ? 400 : 2

function numArrKernel(k: number): number {
  const a = [0, -0, 1.5]
  a.push(k, k + 1)
  const p = a.pop() ?? 0
  a[1] = p + 2
  let sum = 0
  for (let i = 0; i < a.length; i++) sum += a[i]
  return sum
}

function sparseNumArr(): string {
  const s = [10, 20]
  s[6] = 99
  const hole = s[4]
  s[4] = 5
  const popped = s.pop()
  return `${s.length}:${hole}:${s[4]}:${popped}:${s[100]}`
}

const g = globalThis as Record<string, unknown>
let last = 0
let lastUpper = ''
for (let i = 0; i < iters; i++) {
  last = numArrKernel(i)
  const up = 'abc'.toUpperCase
  lastUpper = up.call(`v${i}`)
  const cloned = new ([1, 2].constructor as typeof Array)(2)
  if (!Array.isArray(cloned) || cloned.length !== 2) throw new Error('ctor')
}

const isArrFn = (g.Array as typeof Array).isArray
console.log(
  g.globalThis === globalThis,
  ({}).constructor === g.Object,
  isArrFn([]),
  [].constructor === g.Array,
  new Map().constructor === g.Map,
  new Set().constructor === g.Set,
  new Date().constructor === g.Date,
  last,
  lastUpper,
  sparseNumArr(),
)
