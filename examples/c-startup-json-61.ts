import pkg from '../package.json' with { type: 'json' }
import pkgAgain from '../package.json' with { type: 'json' }

// 1. Single-pass std.json.Scanner JSON.parse edge cases
const dup = JSON.parse('{"x":1,"y":2,"x":3}') as { x: number; y: number }
const negZero = JSON.parse('{"z":-0,"arr":[0,-0]}') as { z: number; arr: number[] }
const emoji = JSON.parse('"\\uD83D\\uDE00"') as string
const protoObj = JSON.parse('{"__proto__":42,"ok":true}') as Record<string, unknown>

const revived = JSON.parse(
  '{"a":1,"b":2,"c":[3,4]}',
  (k: string, v: unknown) => (k === 'b' ? undefined : typeof v === 'number' ? v * 10 : v),
) as { a: number; b?: number; c: number[] }

let synErr = 'none'
try {
  JSON.parse('{"a":}')
} catch (e: unknown) {
  const err = e as Error
  synErr = `${err instanceof SyntaxError}:${err.name}`
}

const raw = JSON.rawJSON('900719925474099312345')
const rawOut = JSON.stringify({ big: raw, flag: JSON.rawJSON('true') })

// 2. Lazy .json module materialization identity & zero-copy string reads
const samePkg = pkg === pkgAgain
const pkgName = pkg.name
const pkgVer = pkg.version
const checkCmd = pkg.scripts.check

// 3. Lazy process.env & process.argv access
const argTag = process.argv[2] ?? 'default'
const hasArgv = Array.isArray(process.argv) && process.argv.length >= 2
const hasPath = typeof process.env.PATH === 'string' || typeof process.env.Path === 'string'

console.log(
  Object.keys(dup).join(','),
  dup.x,
  Object.is(negZero.z, -0),
  Object.is(negZero.arr[1], -0),
  emoji,
  emoji.length,
  Object.hasOwn(protoObj, '__proto__'),
  protoObj['__proto__'],
  JSON.stringify(revived),
  synErr,
  JSON.isRawJSON(raw),
  rawOut,
)
console.log(samePkg, pkgName, pkgVer, typeof checkCmd === 'string', hasArgv, argTag, hasPath)
