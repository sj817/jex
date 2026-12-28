// Stateful RegExp lastIndex mutation and aliasing tests (ARC only).
const mode = process.argv[2]

// Global exec loop and reset on miss.
const g = /\d+/g
const alias = g
const hits: string[] = []
while (true) {
  const m = g.exec('a10b200c3')
  if (!m) break
  hits.push(`${m[0]}@${m.index}->${alias.lastIndex}`)
}
console.log('g', hits.join('|'), g.lastIndex)

// Sticky exec, test, match, replace, manual lastIndex and step operators.
const y = /[a-z]+/y
y.lastIndex = 3
console.log('y1', y.exec('123abc456')?.[0], y.lastIndex)
console.log('y2', y.test('123abc456'), y.lastIndex)
y.lastIndex = 2
y.lastIndex++
console.log('y3', '123abc'.match(y)?.[0], y.lastIndex)
y.lastIndex = 3
console.log('y4', '123abc456'.replace(y, 'XYZ'), y.lastIndex)
y.lastIndex = -5
console.log('yNeg', y.test('abc'), y.lastIndex)
y.lastIndex = 99
console.log('yOob', y.test('abc'), y.lastIndex)

// matchAll respects initial lastIndex without mutating the original RegExp.
const ma = /\d+/g
ma.lastIndex = 3
const maOut = Array.from('11 22 33'.matchAll(ma), (m) => `${m[0]}@${m.index}`)
console.log('ma', maOut.join('|'), ma.lastIndex)

// Fresh RegExp literal per loop iteration.
const fresh: number[] = []
for (let i = 0; i < 3; i++) {
  const lit = /a/g
  lit.test('aa')
  fresh.push(lit.lastIndex)
}
console.log('fresh', fresh.join(','))

// Memory stress loop for stateful RegExp execution.
const rounds = mode === 'long' ? 10000 : 20
let total = 0
const re = /\d+/g
for (let i = 0; i < rounds; i++) {
  re.lastIndex = 0
  const text = 'x' + i + 'y' + (i + 1)
  while (true) {
    const m = re.exec(text)
    if (!m) break
    total += m[0].length
  }
}
console.log('stress', total, re.lastIndex)
