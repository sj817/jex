// 1. Sparse array literals
const sp1 = [1, , 3]
const sp2 = [, 0]
const sp3 = [1, 2,]

// 2. Native class extends Array (including sequence-expression super(n), this.fill(0))
class ZeroArray extends Array<number> {
  constructor(n: number) {
    super(n), this.fill(0)
  }
}
class Stack<T> extends Array<T> {
  tag = 'stk'
  #pushes = 0
  override push(...items: T[]): number {
    this.#pushes += items.length
    return super.push(...items)
  }
  get totalPushes(): number {
    return this.#pushes
  }
  peek(): T | undefined {
    return this[this.length - 1]
  }
}
const z = new ZeroArray(4)
const st = new Stack<string>()
st.push('a', 'b')

// 3. Track B Phase 5: unboxed str.charCodeAt, String.fromCharCode & arr[i] fast paths
const SAMPLE = 'Jex59-中😀'
function hashAscii(s: string): number {
  let h = 2166136261 >>> 0
  for (let i = 0; i < s.length; i++) {
    h = Math.imul(h ^ s.charCodeAt(i), 16777619) >>> 0
  }
  return h
}
const buf = [10, 20, 30]
buf.push(40)
const popped = buf.pop()
buf[1] = 25
let sum = 0
for (let i = 0; i < buf.length; i++) sum += buf[i]

console.log(sp1.length, sp1[1], sp2.length, sp2[0], sp2[1], sp3.length)
console.log(
  Array.isArray(z),
  z instanceof ZeroArray,
  z instanceof Array,
  z.join(','),
  st.tag,
  st.peek(),
  st.totalPushes,
  st.constructor === Stack,
)
console.log(
  hashAscii('hello-jex'),
  SAMPLE.charCodeAt(6),
  SAMPLE.charCodeAt(7),
  SAMPLE.charCodeAt(8),
  Number.isNaN(SAMPLE.charCodeAt(99)),
  String.fromCharCode(74, 101, 120),
  popped,
  sum,
)
