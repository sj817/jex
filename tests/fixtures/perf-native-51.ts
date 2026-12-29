// Stage 23 soundness & edge-case fixture for numeric specialization & ARC elision (ARC & --no-arc).

// 1. Pure recursive fib + mutually recursive numeric helpers.
function fib(n: number): number {
  if (n < 2) return n
  return fib(n - 1) + fib(n - 2)
}

function evenCount(n: number): number {
  if (n <= 0) return 1
  return oddCount(n - 1) + 2
}

function oddCount(n: number): number {
  if (n <= 0) return 0
  return evenCount(n - 1) + 3
}

function negZeroEcho(x: number): number {
  return x * 1
}

function addNums(a: number, b: number): number {
  return a + b
}

function mulNums(a: number, b: number): number {
  return a * b
}

function mathKernel(x: number, y: number): number {
  const a = Math.abs(x) + Math.floor(y) + Math.ceil(y) + Math.trunc(y)
  const b = Math.round(x) + Math.imul(0xffffffff, 5) + Math.clz32(1)
  return a + b + Math.sqrt(9) + Math.pow(2, 10)
}

function bitwiseKernel(seed: number, hi: number): number {
  let v = (seed & 0xff) | (hi ^ 0x5a)
  v = ~v
  v <<= 3
  v >>= 2
  v >>>= 1
  v ^= hi >>> 0
  v &= 0x7fffffff
  v |= 0x10
  return v
}

function loopControlKernel(limit: number): number {
  let sum = 0
  for (let i = 0; i < limit; i++) {
    if (i % 2 === 0) continue
    if (i > 15) break
    sum += i > 7 ? i * 2 : i
  }

  let p = 1
  let w = 4
  let stepAcc = 0
  while (w > 0) {
    const preInc = ++p
    const postInc = p++
    const preDec = --w
    const postDec = w--
    stepAcc += preInc * 10 + postInc + preDec + postDec
  }

  let d = 0
  let doAcc = 0
  do {
    d++
    if (d === 2) continue
    doAcc += d * 3
    if (d === 5) break
  } while (d < 10)

  const scA = (0 && 99) || 17
  const scB = (4 && 23) || 88
  return sum + stepAcc + doAcc + scA + scB
}

let sideHits = 0
function bump(v: number): number {
  sideHits++
  return v
}

function tryNumericBox(n: number, shouldThrow: boolean) {
  let stage = 'init'
  let computed = 0
  try {
    computed = addNums(fib(n), evenCount(5))
    if (shouldThrow) throw new Error(`boom-${computed}`)
    stage = 'ok'
  } catch (err: any) {
    stage = err.message
    computed = addNums(computed, oddCount(4))
  } finally {
    computed = addNums(computed, 1)
  }
  return { stage, computed, pair: [fib(6), mulNums(3, 7)] }
}

// 1. Recursion & mutual recursion
console.log('rec', fib(0), fib(1), fib(10), fib(20), evenCount(10), oddCount(10))

// 2. Negative zero preservation
const nzRound = Math.round(-0.5)
const nzMul = -0 * 5
const nzEcho = negZeroEcho(-0)
console.log(
  'neg0',
  Object.is(-0, nzRound),
  Object.is(-0, nzMul),
  Object.is(-0, nzEcho),
  1 / -0 === -Infinity,
  1 / 0 === Infinity,
  1 / nzEcho === -Infinity,
  Object.is(-0 + 0, 0),
  Object.is(-0 + -0, -0),
)

// 3. NaN & Infinity propagation
console.log(
  'nan-inf',
  Number.isNaN(NaN + 1),
  Number.isNaN(addNums(NaN, 1)),
  Number.isNaN(Math.min(1, NaN)),
  Number.isNaN(Math.max(1, NaN)),
  NaN < 5,
  NaN <= 5,
  NaN > 5,
  NaN >= 5,
  NaN === NaN,
  NaN !== NaN,
  Number.isNaN(0 / 0),
  addNums(Infinity, 1) === Infinity,
  Number.isNaN(Infinity - Infinity),
  -Infinity < 0,
)

// 4. Math.* edge cases
console.log(
  'math',
  Object.is(0, Math.abs(-0)),
  Math.floor(-1.2),
  Math.ceil(-1.2),
  Math.trunc(-1.9),
  Math.round(0.5),
  Object.is(-0, Math.round(-0.5)),
  Math.round(-1.5),
  Math.imul(0xffffffff, 5),
  Math.clz32(1),
  Math.clz32(0),
  Math.sqrt(9),
  Number.isNaN(Math.sqrt(-1)),
  Math.pow(2, 10),
  mathKernel(-1.5, -1.2),
)

// 5. Bitwise operations on negative & >32-bit numbers
console.log(
  'bit',
  -5 & 3,
  -5 | 2,
  -5 ^ 7,
  ~-1,
  ~0,
  ~5,
  1 << 31,
  -1 >> 1,
  -1 >>> 1,
  -1 >>> 0,
  -8 >> 2,
  -8 >>> 2,
  1 << 33,
  (4294967296 + 5) | 0,
  (4294967296 + 5) & 0xff,
  (4294967296 * 3 + 7) ^ 1,
  (1e12 | 0),
  1e12 >>> 0,
  bitwiseKernel(-17, 4294967296 + 9),
)

// 6. Dynamic non-numeric fallback on specialized numeric functions
const dynAdd: any = addNums
const dynMul: any = mulNums
const dynUnit: any = 'em'
console.log(
  'dyn',
  addNums(3, 4),
  dynAdd('a', 'b'),
  dynAdd(10, 'px'),
  dynAdd('v=', 42),
  addNums(2, dynUnit),
  dynAdd(true, 2),
  dynAdd(null, 5),
  Number.isNaN(dynAdd(undefined, 1)),
  Number.isNaN(dynAdd(7)),
  dynMul('6', '7'),
  Number.isNaN(dynMul('x', 2)),
)

// 7. Loop control, prefix/postfix ops, ternary, and short-circuit evaluation
const shortAnd = 0 && bump(10)
const shortOr = 1 || bump(20)
const evalAnd = 1 && bump(30)
const evalOr = 0 || bump(40)
console.log('ctrl', loopControlKernel(30), shortAnd, shortOr, evalAnd, evalOr, sideHits)

// 8. Specialized numeric functions inside try/catch + packaging into objects/arrays
const boxOk = tryNumericBox(10, false)
const boxErr = tryNumericBox(8, true)
console.log(
  'try',
  boxOk.stage,
  boxOk.computed,
  boxOk.pair.join(':'),
  boxErr.stage,
  boxErr.computed,
  boxErr.pair.join(':'),
)

// 9. Primitive ARC elision + bounded ephemeral collections across short/long stress loop
const rounds = process.argv[2] === 'long' ? 10000 : 20
let flag = false
let x: number | null = null
let sum = 0
let colSum = 0
for (let i = 0; i < rounds; i++) {
  flag = !flag
  x = flag ? addNums(i, 3) : null
  sum += x === null ? 1 : x
  const pair = [i & 7, bitwiseKernel(i, i + 1) & 15]
  const entry = { k: pair[0], v: pair[1] }
  colSum += entry.k + entry.v
}
console.log('stress', rounds, flag, x, sum, colSum)
