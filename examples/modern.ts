function total(base = 0, ...scores: number[]) {
  return scores.reduce((sum, score) => sum + score, base)
}

const users = [
  { name: 'Ada', scores: [7, 8], profile: { city: '上海' } },
  { name: 'Lin', scores: [9] },
]

for (const { name, scores, profile } of users) {
  const city = profile?.city ?? '未知'
  console.log(`${name} · ${city} · ${total(undefined, ...scores)}`)
}
