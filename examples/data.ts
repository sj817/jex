type Entry = { name: string; tag: string }

const raw =
  process.argv[2] ??
  '[{"name":"Ada","tag":"zig"},{"name":"Lin","tag":"ts"},{"name":"Ada","tag":"zig"}]'
const rows: Entry[] = JSON.parse(raw)
const counts = new Map<string, number>()
const tags = new Set<string>()

for (const row of rows) {
  counts.set(row.name, (counts.get(row.name) ?? 0) + 1)
  tags.add(row.tag)
}

const summary = Object.assign(
  { unique: tags.size, tags: Array.from(tags) },
  { counts: Object.fromEntries(counts) },
)
console.log(JSON.stringify(summary))
