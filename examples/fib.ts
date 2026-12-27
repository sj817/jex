function fib(n: number): number {
  if (n < 2) return n
  return fib(n - 1) + fib(n - 2)
}

let total = 0
for (let i = 0; i <= 10; i++) {
  total += fib(i)
}
console.log("fib(10) =", fib(10))
console.log("sum =", total)
