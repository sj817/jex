import { isAscii, isUtf8 } from 'node:buffer'
import util from 'node:util'
import v8 from 'node:v8'

function runBigInt() {
  const a = 100000000000000000000n
  const b = 23456789012345678901n
  console.log(
    a + b,
    a - b,
    b * 3n,
    a / 10n,
    a % 7n,
    2n ** 32n,
    BigInt.asIntN(8, 255n),
    BigInt.asUintN(8, -1n),
    1n < 1.5,
    2n > 1.5,
    typeof process.hrtime.bigint(),
  )
}

function runSymbol() {
  const s = Symbol('ro')
  const g = Symbol.for('k28')
  const o = { a: 1, [s]: 42 }
  console.log(
    typeof s,
    s.description,
    s.toString(),
    Symbol.keyFor(g),
    o[s],
    Object.keys(o).join(','),
    Object.getOwnPropertySymbols(o).length,
    JSON.stringify(o),
  )
}

function runBufferAndV8() {
  const u16 = Buffer.from('AB中', 'utf16le')
  const i64 = new BigInt64Array([-9n, 9n])
  const bytes = v8.serialize({ x: 77n, s: 'ok' })
  const back = v8.deserialize(bytes) as { x: bigint; s: string }
  console.log(
    u16.toString('utf16le'),
    u16.lastIndexOf(0x41),
    isAscii(Buffer.from('ok')),
    isUtf8(Buffer.from('中')),
    i64[0],
    i64.toSorted().join(','),
    util.types.isBigInt64Array(i64),
    back.x,
    back.s,
    Object.keys(v8.getHeapStatistics()).length,
  )
}

runBigInt()
runSymbol()
runBufferAndV8()
