import path from 'node:path'

const isLong = process.argv[2] === 'long'

// 1. Shape & PropIC reads + lit_shapes + duplicate keys in --no-arc
function readPair(o: any) {
  return `${o.a}:${o.b}:${o.missing ?? 'x'}`
}
function testShapesNoArc() {
  const o1 = { a: 1, b: 2 }
  const o2 = { a: 10, b: 20 }
  const o3 = { b: 200, a: 100 }
  const dup: any = { ...{ a: 1, b: 2 }, a: 9 }
  let litSum = 0
  for (let i = 0; i < 6; i++) {
    const item = { x: i, y: i * 3 }
    litSum += item.x + item.y
  }
  console.log('SHAPE-NA:', `${readPair(o1)}|${readPair(o2)}|${readPair(o3)}|${dup.a}:${dup.b}|${litSum}`)
}

// 2. Class instances with #private fields, inheritance & MethodIC in --no-arc
class BaseItem {
  #secret: number
  name: string
  constructor(name: string, secret: number) {
    this.#secret = secret
    this.name = name
  }
  describe(mul: number) {
    return `${this.name}:${this.#secret * mul}`
  }
  static kind() {
    return 'BaseItem'
  }
}
class SubItem extends BaseItem {
  tag: string
  constructor(name: string, secret: number, tag: string) {
    super(name, secret)
    this.tag = tag
  }
  override describe(mul: number) {
    return `${super.describe(mul)}#${this.tag}`
  }
}
function callDescribe(x: any, m: number) {
  return x.describe(m)
}
function testClassNoArc() {
  const a = new BaseItem('a', 3)
  const b = new BaseItem('b', 4)
  const c = new SubItem('c', 5, 'sub')
  const plain = {
    v: 9,
    customNoArc_56(k: number) {
      return this.v + k
    },
  }
  console.log(
    'METHOD-NA:',
    `${callDescribe(a, 2)}|${callDescribe(b, 3)}|${callDescribe(c, 4)}|${BaseItem.kind()}|${plain.customNoArc_56(5)}|${plain.hasOwnProperty('v')}`,
  )
}

// 3. Direct numeric index getNum across Array, ASCII/Unicode String, Buffer, TypedArray, Object
function testNumIndexNoArc() {
  const arr = [5, 10, 15, 20]
  let total = 0
  for (let i = 0; i < arr.length; i++) total += arr[i]
  const ascii = 'Jex56'
  const uni = '你😀好'
  const buf = Buffer.from([11, 22, 33])
  const u16 = new Uint16Array([400, 500])
  const obj: any = { 0: 'zero', 1: 'one' }
  console.log(
    'NUM-NA:',
    `${total}:${arr[99]}:${arr[-1]}|${ascii[0]}${ascii[4]}:${ascii[9]}|${uni[0]}:${uni.codePointAt(1)}:${uni[3]}|${buf[1]}:${u16[1]}|${obj[0]}:${obj[1]}`,
  )
}

// 4. RegExp stack-buffer fast paths in --no-arc (stateless regexes)
function testRegexNoArc() {
  const r1 = /^\/users\/(\d+)$/
  const r2 = /^alpha|beta/
  const r3 = /needle-(\d+)/
  const longStr = `${'x'.repeat(270)}needle-77`
  const rUni = /😀(\p{L}+)/u
  const rep = 'a1-b2'.replace(/\d/g, (d) => `[${d}]`)
  const sp = 'x:y;z'.split(/[:;]/).join('|')
  console.log(
    'REGEX-NA:',
    `${r1.test('/users/42')}:${r1.test('/other')}:${r1.exec('/users/99')?.[1]}`,
    `${r2.test('zzbeta')}:${r3.exec(longStr)?.[1]}:${rUni.exec('k😀界')?.[1]}`,
    `${rep}|${sp}`,
  )
}

// 5. Expanded type-infer in --no-arc
function zeroArgCalc() {
  let s = 0
  for (let i = 1; i <= 10; i++) s += i
  return s + Math.cbrt(8) + Math.log2(8) + Math.log10(1000)
}
function testInferNoArc() {
  const n = Number.parseInt('64', 10)
  const bl = Buffer.byteLength('abc', 'utf8')
  const ok1 = Number.isSafeInteger(n)
  const ok2 = Object.hasOwn({ k: 1 }, 'k')
  const ok3 = path.posix.isAbsolute('/a')
  console.log('INFER-NA:', `${zeroArgCalc()}|${n.toFixed(1)}|${bl}|${ok1}:${ok2}:${ok3}`)
}

testShapesNoArc()
testClassNoArc()
testNumIndexNoArc()
testRegexNoArc()
testInferNoArc()

const rounds = isLong ? 400 : 10
let acc = 0
const re = /^\/v(\d+)\/ok$/
for (let i = 0; i < rounds; i++) {
  const o = { a: i, b: i + 1 }
  const a = [o.a, o.b]
  acc = (acc + a[0] + a[1] + (re.test(`/v${i}/ok`) ? 1 : 0)) % 1000003
}
console.log('STRESS-NA56:', acc)
