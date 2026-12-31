declare const AMBIENT_VERSION: string

declare namespace AmbientMeta {
  const tag: string
}

function identity<T>(value: T): T {
  return value
}

function formatTag(value: string): string
function formatTag(value: number): string
function formatTag(value: string | number): string {
  return `tag:${String(value)}`
}

class Formatter {
  wrap(x: string): string
  wrap(x: number): string
  wrap(x: string | number): string {
    return `[${String(x)}]`
  }
}

function run(): string {
  const idNum = identity<number>
  const fmt = new Formatter()
  process.title = 'noarc-66'
  const titleVal = process.title
  const a = formatTag('ok')
  const b = formatTag(idNum(66))
  const c = fmt.wrap('x')
  const d = fmt.wrap(42)
  return `${a}|${b}|${c}|${d}|${titleVal}`
}

console.log(run())
