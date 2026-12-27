const raw = process.argv[2] ?? '  ada:92.5, lin:88.0, kai:92.5, bad:NaN  '
const rows = raw
  .trimStart()
  .trimEnd()
  .split(',')
  .flatMap((part) => {
    const [name, scoreText] = part.trim().split(':')
    const score = parseFloat(scoreText)
    return Number.isFinite(score) ? [{ name: name.padStart(4, ' '), score }] : []
  })
  .toSorted((a, b) => b.score - a.score)

const lines = rows.map((row, idx) => `${String(idx + 1)}. ${row.name} => ${row.score.toFixed(1)}`)
console.log(lines.join(' | ').replaceAll('=>', ':'))
console.log(Math.hypot(3, 4), parseInt('0xff'), (255).toString(16))
