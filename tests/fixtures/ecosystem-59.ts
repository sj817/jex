const mode = process.argv[2] ?? ''
const iters = mode === 'long' ? 400 : 2

class ZeroArr extends Array<number> {
  constructor(n: number) {
    super(n), this.fill(0)
  }
}
class Ring extends Array<number> {
  label = 'ring'
  #writes = 0
  override push(...xs: number[]): number {
    this.#writes += xs.length
    return super.push(...xs)
  }
  get writes(): number {
    return this.#writes
  }
}
class SubRing extends Ring {
  top(): number {
    return this[this.length - 1] ?? -1
  }
}

const TEXT = 'abcDEF012-中😀'
function scanText(s: string): number {
  let acc = 0
  for (let i = 0; i < s.length; i++) acc += s.charCodeAt(i)
  return acc
}

let lastSum = 0
let lastTop = 0
let lastWrites = 0
for (let k = 0; k < iters; k++) {
  const sp = [k, , k + 2]
  const za = new ZeroArr(3)
  za[1] = sp[2] ?? 0
  const sr = new SubRing()
  sr.push(1, 2)
  sr.push(za[1])
  lastTop = sr.top()
  lastWrites = sr.writes
  const nums = [1, 2, 3]
  nums.push(k)
  const p = nums.pop() ?? 0
  nums[0] = p + 1
  lastSum = nums[0] + nums[1] + nums[2] + scanText(TEXT)
}

const frozen = Object.freeze([5, 6])
let frozeErr = false
try {
  ;(frozen as number[])[0] = 9
} catch {
  frozeErr = true
}
const emptySparse = [,,]
console.log(
  emptySparse.length,
  emptySparse[0],
  lastTop,
  lastWrites,
  lastSum,
  frozeErr,
  TEXT.charCodeAt(Number.NaN),
  Number.isNaN(TEXT.charCodeAt(-1)),
  String.fromCharCode(65),
  String.fromCharCode(),
)
