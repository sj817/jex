import pkg from '../../package.json' with { type: 'json' }
import pkgAgain from '../../package.json' with { type: 'json' }
import fixture from './c-startup-json-61.json' with { type: 'json' }

function runStep(step: number): string {
  const parsed = JSON.parse(
    `{"k":${step},"k":${step + 1},"neg":-0,"s":"\\uD83D\\uDE00","__proto__":${step}}`,
  ) as Record<string, unknown>
  const rev = JSON.parse('{"a":1,"drop":2}', (k, v) =>
    k === 'drop' ? undefined : typeof v === 'number' ? v + step : v,
  ) as { a: number; drop?: number }
  let bad = ''
  try {
    JSON.parse('{bad')
  } catch (e: unknown) {
    bad = (e as Error).name
  }
  const raw = JSON.rawJSON('900719925474099312345')
  return `${Object.keys(parsed).join(',')}:${parsed.k}:${Object.is(parsed.neg, -0)}:${parsed['__proto__']}:${rev.a}:${bad}:${JSON.isRawJSON(raw)}`
}

const rounds = process.argv[2] === 'long' ? 2000 : 4
let last = ''
for (let i = 0; i < rounds; i++) {
  last = runStep(i)
}

const hasPath = typeof process.env.PATH === 'string' || typeof process.env.Path === 'string'
const hasArgv = Array.isArray(process.argv) && process.argv.length >= 2

console.log(
  pkg === pkgAgain,
  pkg.name,
  pkg.version,
  fixture.title,
  fixture.emoji,
  fixture.items.length,
  hasPath,
  hasArgv,
  last,
)
