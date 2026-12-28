let keyCalls = 0
function idx() {
  keyCalls++
  return 1
}
let rhsCalls = 0
function rhs(v: any) {
  rhsCalls++
  return v
}

const box: any = { bits: 3, n: 2, a: null, b: 0, c: 7, d: 0 }
box.bits |= 8
box.bits &= ~1
box.bits ^= 4
box.n **= 4
box.n <<= 1
box.n >>= 1
box.n >>>= 1
box.a ??= rhs(11)
box.a ??= rhs(99)
box.b ||= rhs(22)
box.b ||= rhs(88)
box.c &&= rhs(33)
box.d &&= rhs(77)

const arr: any[] = [10, null, 30]
arr[idx()] ??= rhs(5)
arr[idx()] += 7
arr[idx()] |= 16
console.log(
  box.bits,
  box.n,
  box.a,
  box.b,
  box.c,
  box.d,
  arr.join(','),
  keyCalls,
  rhsCalls,
)

const dt = new Date(Date.UTC(2025, 0, 1, 0, 0, 0, 0))
const alias = dt
dt.setUTCFullYear(2026, 2, 10)
dt.setUTCHours(14, 25, 36, 789)
console.log(alias.toISOString())
dt.setUTCMonth(11, 31)
dt.setUTCDate(30)
dt.setUTCMinutes(59, 58, 500)
dt.setUTCSeconds(12, 345)
dt.setUTCMilliseconds(999)
console.log(alias.toISOString())

const localDt = new Date(2025, 0, 1, 10, 0, 0, 0)
localDt.setFullYear(2026, 5, 20)
localDt.setHours(8, 15, 30, 250)
localDt.setMinutes(45, 10, 100)
localDt.setSeconds(5, 50)
localDt.setMilliseconds(123)
localDt.setMonth(6, 4)
localDt.setDate(5)
console.log(
  localDt.getFullYear(),
  localDt.getMonth(),
  localDt.getDate(),
  localDt.getHours(),
  localDt.getMinutes(),
  localDt.getSeconds(),
  localDt.getMilliseconds(),
)

const nanDt = new Date(NaN)
nanDt.setUTCFullYear(2025, 0, 2)
console.log(nanDt.toISOString())
const stillNan = new Date(NaN)
stillNan.setUTCHours(5)
console.log(Number.isNaN(stillNan.getTime()))
alias.setTime(0)
console.log(dt.toISOString())

const count = process.argv[2] === 'long' ? 10000 : 10
const holder: any = { t: new Date(0), mask: 1 }
for (let i = 0; i < count; i++) {
  holder.t.setTime(i * 1000)
  holder.mask ^= i
}
console.log(holder.t.toISOString(), holder.mask)

const node: any = { self: null }
if (process.argv[2] === 'assign-cycle') node.self ??= node
