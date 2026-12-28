// Native Promise, microtask queue, and async/await pipeline example.
async function fetchScore(name: string, bonus: number): Promise<number> {
  const base = await Promise.resolve(name.length * 10)
  if (bonus < 0) throw new Error('negative bonus for ' + name)
  return base + bonus
}

class Grader {
  offset: number
  constructor(offset: number) {
    this.offset = offset
  }
  async evaluate(name: string, bonus: number): Promise<string> {
    try {
      const score = (await fetchScore(name, bonus)) + this.offset
      return `${name}:${score}`
    } catch (e: any) {
      return `${name}:ERR(${e.message})`
    }
  }
}

async function main() {
  const target = process.argv[2] ?? 'Ada'
  const grader = new Grader(5)
  const items = [
    [target, 7],
    ['Lin', -1],
    ['Kai', 12],
  ] as const
  const results = await Promise.all(items.map(([n, b]) => grader.evaluate(n, b)))
  for (const row of results) {
    const tag = await Promise.resolve(row.toUpperCase())
    console.log(tag)
  }
  const settled = await Promise.allSettled([fetchScore(target, 1), fetchScore('bad', -2)])
  console.log(
    'settled',
    settled.map((s) => s.status).join(','),
  )
}

main()
