const mode = process.argv[2] ?? ''
const iters = mode === 'long' ? 400 : 2

function readOnlyNumArr(k: number): number {
  const a = [k, k + 1, k + 2, -0]
  let sum = 0
  for (let i = 0; i < a.length; i++) sum += a[i]
  return sum + (Number.isNaN(a[99] + 1) ? 1 : 0)
}

const g = globalThis as Record<string, unknown>
let last = 0
for (let i = 0; i < iters; i++) {
  last = readOnlyNumArr(i)
}
const up = 'jex'.toUpperCase
const isArrFn = (g.Array as typeof Array).isArray
console.log(
  g.globalThis === globalThis,
  ({}).constructor === g.Object,
  isArrFn([1]),
  [].constructor === g.Array,
  typeof up,
  up.call('noarc'),
  last,
)
