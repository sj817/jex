class Counter {
  static created = 0
  value: number

  constructor(start = 0) {
    this.value = start
    Counter.created++
  }

  add(amount: number) {
    this.value += amount
    return this.value
  }
}

class DoubleCounter extends Counter {
  add(amount: number) {
    return super.add(amount * 2)
  }
}

const count = new DoubleCounter(10)
console.log(count.add(3), count instanceof Counter, Counter.created)
