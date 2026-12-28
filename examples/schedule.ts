const READ = 1 << 0
const WRITE = 1 << 1
const EXEC = 1 << 2

const input = process.argv[2] ?? '2026-03-15T08:30:00.000Z'
const start = new Date(input)
const end = new Date(start.getTime() + 2 ** 3 * 3600_000)

let flags = READ | WRITE
flags ^= WRITE
flags |= EXEC

const record: { label: string | null; mask: number; start: Date; end: Date } = {
  label: null,
  mask: flags,
  start,
  end,
}
record.label ??= 'deploy'
console.log(JSON.stringify(record))
console.log((flags & READ) !== 0, (flags & WRITE) !== 0, (flags & EXEC) !== 0, end.toUTCString())
