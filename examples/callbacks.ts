function multiplier(factor: number) {
  return (value: number) => value * factor
}

function add(sum: number, value: number) {
  return sum + value
}

const double = multiplier(2)
const scores = [1, 2, 3, 4].map(double).filter(value => value >= 4)
console.log(scores.join(', '), scores.reduce(add, 0))
