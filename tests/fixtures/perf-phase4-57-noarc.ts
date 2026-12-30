// Phase-4 (alpha.57) --no-arc compatible regression & stress test:
// pure unboxed boolFns, boolSlots, numFns, remConst, Math.hypot, builtins, and strSlots/arrSlots .length.

function isPrimeNoArc(n: number): boolean {
  if (!Number.isInteger(n) || n < 2) return false
  if (n === 2) return true
  const isMult2 = n % 2 === 0
  if (isMult2) return false
  let d = 3
  while (d * d <= n) {
    if (n % d === 0) return false
    d += 2
  }
  return true
}

function calcStep(x: number): number {
  const ok = Number.isFinite(x) && x > 0
  const base = ok ? x % 7 : 0
  const bits = (x | 0) ^ ((x >>> 2) | 0)
  return base + (bits & 7) + Math.hypot(3, 4)
}

const rounds = (process.argv[2] ?? '') === 'long' ? 2000 : 10
let primes = 0
let total = 0

for (let r = 0; r < rounds; r++) {
  let toggle = false
  for (let i = 1; i <= 25; i++) {
    if (isPrimeNoArc(i)) {
      primes++
      toggle = !toggle
    }
    total += calcStep(i)
  }
  const s = 'u😀' + String(r % 10)
  const lit = 'abcde'
  const arr = [2, 4, 6, 8]
  let acc = toggle ? 1 : 0
  for (let j = 0; j < arr.length; j++) {
    acc += arr[j]
  }
  if (s.length !== 4 || lit.length !== 5 || acc < 20) {
    console.log('BAD')
  }
}

console.log(
  primes / rounds,
  total / rounds,
  Object.is(-0 % 5, -0),
  -13 % 5,
  Math.hypot(2, 3, 6),
  Number.isFinite(true as unknown as number),
  isFinite(true as unknown as number),
  Number.isSafeInteger(9007199254740991),
  Number.isSafeInteger(9007199254740992),
)
