import { Url } from 'node:url'

const longRun = process.argv[2] === 'long'
const rounds = longRun ? 150 : 12

function varAndArgs(a: number, b: number) {
  var acc = 0
  for (var i = 0; i < arguments.length; i++) {
    acc += arguments[i]
  }
  const copy = () => arguments.length
  return acc + i + copy() + a - a + b - b
}

class BaseItem {
  label: string
  constructor(label: string) {
    this.label = label
  }
}

class DerivedItem extends BaseItem {
  score: number
  constructor(raw: string, n: number) {
    const clean = raw.trim()
    const tag = `${clean}#${n}`
    super(tag)
    this.score = n * 2
  }
}

let total = 0
for (let r = 0; r < rounds; r++) {
  total += varAndArgs(r, 1, 2)
  const item = new DerivedItem(' jex ', r)
  const rec: Record<string, number> = { a: 1, b: 2 }
  let key = ''
  for (key in rec) total += rec[key]
  const u = new Url()
  if (item.label.length > 0 && u instanceof Url) total += Math.max(1, 2)
}
console.log(rounds, total, typeof Object(null), typeof TypeError('x').name)
