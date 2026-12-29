// Stage 23 native compute showcase: unboxed f64 recursion, loops, bitwise math & dynamic interop.

function fib(n: number): number {
  if (n < 2) return n
  return fib(n - 1) + fib(n - 2)
}

function leibnizPi(terms: number): number {
  let sum = 0
  let sign = 1
  for (let i = 0; i < terms; i++) {
    sum += sign / (2 * i + 1)
    sign = -sign
  }
  return sum * 4
}

function mandelbrotCount(size: number, maxIter: number): number {
  let inside = 0
  for (let py = 0; py < size; py++) {
    const ci = (py / size) * 2.5 - 1.25
    for (let px = 0; px < size; px++) {
      const cr = (px / size) * 3.0 - 2.0
      let zr = 0
      let zi = 0
      let iter = 0
      while (iter < maxIter) {
        const zr2 = zr * zr
        const zi2 = zi * zi
        if (zr2 + zi2 > 4.0) break
        zi = 2.0 * zr * zi + ci
        zr = zr2 - zi2 + cr
        iter++
      }
      if (iter === maxIter) inside++
    }
  }
  return inside
}

function xorshiftHash(rounds: number): number {
  let x = 2463534242
  let acc = 0
  for (let i = 0; i < rounds; i++) {
    x ^= x << 13
    x ^= x >>> 17
    x ^= x << 5
    acc = (acc + Math.imul(x, 0x9e3779b1)) >>> 0
  }
  return acc >>> 0
}

function dynamicInterop(n: number, label: string): string {
  const fn: any = fib
  const value = fn(n)
  const record = { label, input: n, value, scaled: value * 3 + 1 }
  return `${record.label}(${record.input})=${record.value} scaled=${record.scaled}`
}

console.log('fib(30) =', fib(30))
console.log('leibnizPi(200000) =', leibnizPi(200_000).toFixed(6))
console.log('mandelbrot(64,64) =', mandelbrotCount(64, 64))
console.log('xorshiftHash(100000) =', xorshiftHash(100_000))
console.log('dynamicInterop =', dynamicInterop(12, 'fib'))
