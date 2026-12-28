function shadow(Date: any) {
  console.log(Date.label)
}
shadow({ label: 'local-date' })

console.log(typeof Date)
console.log(
  ~0,
  ~5,
  ~-1,
  ~NaN,
  ~Infinity,
  0xff & 0x0f,
  0x10 | 0x05,
  0b1010 ^ 0b1100,
  1 << 31,
  -1 >> 1,
  -1 >>> 1,
  -1 >>> 0,
  1 << 33,
  -8 >> 2,
  -8 >>> 2,
  (4294967296 + 5) | 0,
)
console.log(
  2 ** 10,
  2 ** (3 ** 2),
  2 ** 3 ** 2,
  (-2) ** 3,
  (-2) ** 2,
  2 ** -1,
  1 ** Infinity,
  (-1) ** Infinity,
  NaN ** 0,
  2 ** NaN,
)

let ticks = 0
function tick(v: any) {
  ticks++
  return v
}
let n = 3
n **= 3
n |= 4
n &= 0x1f
n ^= 2
n <<= 2
n >>= 1
n >>>= 1
console.log(n)

let a: any = 0
let b: any = 5
let c: any = null
let d: any = undefined
let e: any = ''
a &&= tick(1)
b &&= tick(2)
b ||= tick(3)
a ||= tick(4)
a ??= tick(5)
c ??= tick(6)
d ??= tick(7)
e ??= tick(8)
console.log(a, b, c, d, e === '', ticks)

const epoch = new Date(0)
const clone = new Date(epoch)
const iso = new Date('2025-07-04T12:34:56.789Z')
const tzPlus = new Date('2025-07-04T20:34:56.789+08:00')
const tzMinus = new Date('2025-07-04T07:04:56.789-0530')
const dateOnly = new Date('2024-02-29')
const yearMonth = new Date('2025-03')
const yearOnly = new Date('2025')
const rfc = new Date('Thu, 01 Jan 1970 00:00:00 GMT')
const rfcOff = new Date('05 Jan 2025 11:04:05 +0800')
const invalid = new Date('not-a-date')
const negYear = new Date('-000001-01-01T00:00:00.000Z')
const bigYear = new Date('+010000-01-01T00:00:00.000Z')

console.log(
  epoch instanceof Date,
  epoch instanceof Object,
  null instanceof Date,
  {} instanceof Date,
  typeof epoch,
  epoch === clone,
  epoch.getTime(),
  clone.valueOf(),
  Object.is(new Date(-0).getTime(), 0),
  Object.keys(epoch).length,
  Object.hasOwn(epoch, 'getTime'),
)
console.log(
  iso.getTime() === tzPlus.getTime(),
  iso.getTime() === tzMinus.getTime(),
  dateOnly.toISOString(),
  yearMonth.toISOString(),
  yearOnly.toISOString(),
  rfc.getTime(),
  rfcOff.toISOString(),
  Number.isNaN(invalid.getTime()),
  negYear.toISOString(),
  bigYear.toISOString(),
)
console.log(
  iso.getUTCFullYear(),
  iso.getUTCMonth(),
  iso.getUTCDate(),
  iso.getUTCDay(),
  iso.getUTCHours(),
  iso.getUTCMinutes(),
  iso.getUTCSeconds(),
  iso.getUTCMilliseconds(),
  iso.toUTCString(),
  invalid.toUTCString(),
  negYear.toUTCString(),
)
console.log(
  Date.UTC(2025),
  Date.UTC(99, 0, 1),
  Date.UTC(100, 0, 1),
  Date.UTC(2024, 1, 29),
  Date.UTC(2025, 1, 29),
  Date.UTC(2025, 0, 0),
  Number.isNaN(Date.UTC()),
  Date.parse('2025-07-04T12:34:56.789Z') === iso.getTime(),
  Number.isNaN(Date.parse('')),
  Number.isNaN(new Date(8.64e15 + 1).getTime()),
  new Date(8.64e15).toISOString(),
  new Date(-8.64e15).toISOString(),
)
console.log(
  +iso === iso.getTime(),
  Number(iso) === iso.getTime(),
  iso - epoch === iso.getTime(),
  epoch < iso,
  iso < epoch,
  JSON.stringify({ iso, invalid, z: epoch }),
  iso.toJSON(),
  invalid.toJSON(),
)

// Local timezone + DST consistency with Node on the same host
const winter = new Date(Date.UTC(2025, 0, 15, 12, 0, 0))
const summer = new Date(Date.UTC(2025, 6, 15, 12, 0, 0))
const localCtor = new Date(2025, 5, 15, 10, 20, 30, 40)
const localIso = new Date('2025-06-15T10:20:30.040')
console.log(
  winter.getTimezoneOffset(),
  summer.getTimezoneOffset(),
  winter.getFullYear(),
  winter.getMonth(),
  winter.getDate(),
  winter.getDay(),
  winter.getHours(),
  winter.getMinutes(),
  winter.getSeconds(),
  winter.getMilliseconds(),
  localCtor.getTime() === localIso.getTime(),
  localCtor.getFullYear(),
  localCtor.getMonth(),
  localCtor.getDate(),
  localCtor.getHours(),
  localCtor.getMinutes(),
  localCtor.getSeconds(),
  localCtor.getMilliseconds(),
)

const nowVal = Date.now()
const nowDate = new Date()
console.log(
  Number.isInteger(nowVal),
  nowVal > 1_700_000_000_000,
  Math.abs(nowDate.getTime() - nowVal) < 5000,
)

try {
  invalid.toISOString()
  console.log('missed-range')
} catch (err: any) {
  console.log(err instanceof Error, err.name)
}

const count = process.argv[2] === 'long' ? 10000 : 2
let last = ''
for (let i = 0; i < count; i++) {
  const dt = new Date(Date.UTC(2025, 0, 1) + i * 1000)
  last = dt.toISOString()
}
console.log(last)

if (process.argv[2] === 'unbound') console.log((epoch as any).getTime)
