// Native RegExp & String regex workflow example.
const sample =
  process.argv[2] ??
  '[2026-04-01] INFO user=alice ms=12; [2026-04-01] WARN user=bob ms=85; [2026-04-02] ERROR user=carol ms=340'

const linePattern = /\[(\d{4}-\d{2}-\d{2})\]\s+(INFO|WARN|ERROR)\s+user=(\w+)\s+ms=(\d+)/g
const counts = new Map<string, number>()
let totalMs = 0

for (const m of sample.matchAll(linePattern)) {
  const level = m[2]
  const ms = Number(m[4])
  counts.set(level, (counts.get(level) ?? 0) + 1)
  totalMs += ms
  console.log(`${m[1]} ${level} ${m[3]} ${ms}ms @${m.index}`)
}

const redacted = sample.replace(/user=(\w+)/g, (_m, name) => `user=${name[0]}***`)
const parts = redacted.split(/\s*;\s*/)
console.log('entries', parts.length, 'totalMs', totalMs, 'errors', counts.get('ERROR') ?? 0)
console.log('hasWarn', /\bWARN\b/.test(sample), 'first', parts[0])
