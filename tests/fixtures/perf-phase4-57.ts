// Phase-4 (alpha.57) ARC regression & stress test:
// boolFns, boolSlots, numFns with bool/i32 locals, remConst (-0.0 & negatives),
// Math.hypot, unboxed Number/Boolean builtins, strSlots/arrSlots .length, and Cycle X-Ray paths.

import { SlowBuffer } from 'node:buffer'
import zlib from 'node:zlib'

function isPrime(n: number): boolean {
  if (!Number.isInteger(n) || n < 2) return false
  if (n === 2) return true
  const even = n % 2 === 0
  if (even) return false
  let d = 3
  while (d * d <= n) {
    if (n % d === 0) return false
    d += 2
  }
  return true
}

function isEven(n: number): boolean {
  return n === 0 ? true : isOdd(n - 1)
}

function isOdd(n: number): boolean {
  return n === 0 ? false : isEven(n - 1)
}

function scoreNumWithBoolAndInt(x: number, lo: number, hi: number): number {
  const valid = Number.isFinite(x) && Number.isSafeInteger(lo)
  if (!valid) return -1
  const clamped = x < lo ? lo : x > hi ? hi : x
  const primeBonus = isPrime(clamped)
  let h = clamped | 0
  h = (h ^ (h >>> 3)) | 0
  const mod7 = clamped % 7
  return (primeBonus ? mod7 + 100 : mod7) + (h & 15) + Math.hypot(3, 4)
}

const mode = process.argv[2] ?? ''
if (mode === 'xray-obj') {
  const req: Record<string, unknown> = {}
  const res: Record<string, unknown> = { req }
  req.res = res
} else if (mode === 'xray-self') {
  const selfObj: Record<string, unknown> = {}
  selfObj.self = selfObj
} else if (mode === 'xray-fn') {
  const fn = (() => 1) as (() => number) & { back?: unknown }
  fn.back = fn
} else if (mode === 'xray-arr') {
  const arr: unknown[] = [1]
  arr[0] = arr
} else {
  const rounds = mode === 'long' ? 2000 : 10
  let primeCount = 0
  let scoreAcc = 0
  for (let r = 0; r < rounds; r++) {
    let localFlag = false
    for (let k = 1; k <= 30; k++) {
      if (isPrime(k)) {
        primeCount++
        localFlag = !localFlag
      }
      scoreAcc += scoreNumWithBoolAndInt(k, 3, 25)
    }
    const heapStr = 'a😀b' + String(r % 10)
    const litStr = 'hello'
    const nums = [10, 20, 30, 40]
    nums[1] = 25 + (localFlag ? 1 : 0)
    let arrSum = 0
    for (let i = 0; i < nums.length; i++) {
      arrSum += nums[i]
    }
    if (heapStr.length !== 5 || litStr.length !== 5 || arrSum < 100) {
      throw new Error('length or sum mismatch')
    }
  }

  // Dynamic fallback on boolFn when non-number is passed
  const dynPrimeStr = (isPrime as (v: unknown) => boolean)('not-int')
  const dynEven10 = isEven(10)
  const dynOdd9 = isOdd(9)

  // remConst edge cases (-0.0, negative dividend, fractional)
  const negZeroRem = Object.is(-0 % 7, -0)
  const negDivRem = -15 % 7
  const fracRem = 7.5 % 2

  // Math.hypot edge cases
  const h0 = Math.hypot()
  const h1 = Math.hypot(-6)
  const h2 = Math.hypot(3, 4)
  const h3 = Math.hypot(2, 3, 6)
  const hBig = Math.round(Math.hypot(3e300, 4e300) / 1e300)
  const hInfNan = Math.hypot(Number.POSITIVE_INFINITY, Number.NaN)

  // Pure builtin semantic distinctions (Number.isFinite(true) === false vs isFinite(true) === true)
  const b1 = Number.isFinite(true as unknown as number)
  const b2 = isFinite(true as unknown as number)
  const b3 = Number.isInteger(true as unknown as number)
  const b4 = Number.isSafeInteger(9007199254740991)
  const b5 = Number.isSafeInteger(9007199254740992)
  const b6 = Number(true) + Number(false)
  const b7 = [Boolean(0), Boolean(-0), Boolean(Number.NaN), Boolean(2.5)].join(',')

  // Boxed uses of boolSlots
  let boxedFlag = true
  boxedFlag = boxedFlag && dynEven10
  const flagInfo = `${typeof boxedFlag}:${String([boxedFlag][0])}`

  // RegExp expando + node:buffer SlowBuffer + node:zlib stream classes
  const rx = /abc/gi as RegExp & { fast_star?: boolean; fast_slash?: boolean }
  rx.fast_star = true
  rx.fast_slash = false
  const rxBefore = `${String(rx.fast_star)},${'fast_star' in rx},${'fast_slash' in rx}`
  delete rx.fast_slash
  const rxAfter = `${'fast_slash' in rx}`
  const sb = new (SlowBuffer as unknown as new (n: number) => Buffer)(4)
  sb[0] = 65
  const gz = zlib.createGzip()
  const nativeCompatInfo = `${rxBefore},${rxAfter},${Buffer.isBuffer(sb)},${sb instanceof (SlowBuffer as unknown as Function)},${gz instanceof zlib.Gzip},${gz instanceof zlib.Gunzip}`
  gz.destroy()

  console.log(
    primeCount / rounds,
    scoreAcc / rounds,
    dynPrimeStr,
    dynEven10,
    dynOdd9,
    negZeroRem,
    negDivRem,
    fracRem,
    `${h0},${h1},${h2},${h3},${hBig},${hInfNan}`,
    `${b1},${b2},${b3},${b4},${b5},${b6}`,
    b7,
    flagInfo,
    nativeCompatInfo,
  )
}
