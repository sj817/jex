// 1. globalThis dynamic builtins & self-reference
const g = globalThis as Record<string, unknown>
const ObjCtor = g.Object as typeof Object
const ArrCtor = g.Array as typeof Array
const isArrFn = ArrCtor.isArray
const arrViaCtor = new ([].constructor as typeof Array)(3)

// 2. String & Array prototype method property read (used by cors@2.8.6)
const upperFn = 'jex'.toUpperCase
const joinFn = ['GET', 'PUT'].join

// 3. Track B Phase 6A: unboxed dense f64[] local arrays (numArrSlots)
function runDenseNumeric(n: number): number {
  const buf = [1, 2, 3]
  for (let i = 0; i < n; i++) {
    buf.push(i * 1.5)
  }
  const popped = buf.pop() ?? 0
  let sum = popped
  for (let i = 0; i < buf.length; i++) {
    sum += buf[i]
  }
  return sum
}

// 4. Sparse hole & -0 preservation on numArrSlots
function checkEdgeNumArr() {
  const a = [1, -0]
  a[5] = 42
  return `${a.length}:${a[3]}:${a[5]}:${Object.is(a[1], -0)}`
}

console.log(
  g.globalThis === globalThis,
  ({}).constructor === ObjCtor,
  isArrFn([1]),
  Array.isArray(arrViaCtor),
  arrViaCtor.length,
  [].constructor === ArrCtor,
  new Map().constructor === g.Map,
  new Set().constructor === g.Set,
  new Date().constructor === g.Date,
)
console.log(typeof upperFn, upperFn.call('hello'), typeof joinFn, joinFn.call(['GET', 'PUT'], ','))
console.log(runDenseNumeric(10), checkEdgeNumArr())
