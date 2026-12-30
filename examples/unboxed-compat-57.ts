// Jex v0.1.0-alpha.57 example: static unboxed boolFns/numFns, boolSlots, remConst,
// Math.hypot, and zero-boxing .length loops.

function isPrime(n: number): boolean {
  if (!Number.isInteger(n) || n < 2) return false
  if (n === 2) return true
  if (n % 2 === 0) return false
  for (let d = 3; d * d <= n; d += 2) {
    if (n % d === 0) return false
  }
  return true
}

function vectorScore(dx: number, dy: number, weight: number): number {
  const valid = Number.isFinite(dx) && Number.isFinite(dy)
  if (!valid) return 0
  const dist = Math.hypot(dx, dy)
  const bucket = weight % 7
  return dist * (bucket + 1)
}

const samples = [3, 5, 8, 13, 21, 29, 34, 41]
let primeHits = 0
let totalScore = 0
let lastWasPrime = false

for (let i = 0; i < samples.length; i++) {
  const v = samples[i]
  const p = isPrime(v)
  if (p) primeHits++
  lastWasPrime = p
  totalScore += vectorScore(3, 4, v)
}

const tag = 'alpha.57'
console.log(`tag=${tag}(${tag.length}) primes=${primeHits} last=${lastWasPrime} score=${totalScore}`)
