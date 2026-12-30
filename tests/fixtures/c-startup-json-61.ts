import pkg from '../../package.json' with { type: 'json' }
import fixture from './c-startup-json-61.json' with { type: 'json' }

const rounds = process.argv[2] === 'long' ? 2000 : 4
let last = ''
for (let i = 0; i < rounds; i++) {
  const parsed = JSON.parse(
    `{"k":${i},"k":${i + 1},"neg":-0,"s":"\\uD83D\\uDE00","__proto__":${i}}`,
  ) as Record<string, unknown>
  parsed.extra = i
  const rev = JSON.parse('{"a":1,"drop":2}', (k, v) =>
    k === 'drop' ? undefined : typeof v === 'number' ? v + i : v,
  ) as { a: number; drop?: number }
  last = `${Object.keys(parsed).join(',')}:${parsed.k}:${Object.is(parsed.neg, -0)}:${parsed['__proto__']}:${rev.a}:${'drop' in rev}`
}

process.env.JEX_ALPHA61_TMP = 'ok'
const envRead = process.env.JEX_ALPHA61_TMP
delete process.env.JEX_ALPHA61_TMP
const envDeleted = 'JEX_ALPHA61_TMP' in process.env

console.log(
  pkg.name,
  pkg.version,
  fixture.title,
  fixture.emoji,
  fixture.nested.tag,
  envRead,
  envDeleted,
  last,
)
