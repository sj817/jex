import http from 'node:http'
import path from 'node:path'

const isLong = process.argv[2] === 'long'

// 1. Shape transitions, PropIC (monomorphic + polymorphic), lit_shapes & invalidation
function readAB(o: any) {
  return `${o.a}:${o.b}:${o.c ?? 'none'}`
}
function writeA(o: any, v: any) {
  o.a = v
}
function testShapesAndPropIC() {
  const s1: any = { a: 1, b: 2 }
  const s2: any = { a: 10, b: 20 }
  const s3: any = { b: 200, a: 100 } // reversed key order -> different shape
  const out1 = [readAB(s1), readAB(s2), readAB(s3)]
  writeA(s1, 7)
  writeA(s2, 17)
  writeA(s3, 107)
  // Shape transition via property addition
  s1.c = 99
  // Shape invalidation via delete, freeze, getter/setter, __proto__, Symbol, duplicate literal key
  const delObj: any = { a: 1, b: 2, c: 3 }
  delete delObj.b
  const frz: any = Object.freeze({ a: 5, b: 6 })
  let frzErr = 'ok'
  try {
    writeA(frz, 9)
  } catch (e: any) {
    frzErr = e.name
  }
  let accBacking = 11
  const accObj: any = {
    get a() {
      return accBacking
    },
    set a(v: number) {
      accBacking = v * 2
    },
    b: 22,
  }
  writeA(accObj, 15)
  const protoBase = { b: 88 }
  const protoChild: any = { a: 44 }
  Object.setPrototypeOf(protoChild, protoBase)
  const sym = Symbol('k56')
  const symObj: any = { a: 3, b: 4 }
  symObj[sym] = 'sym-val'
  const dupObj: any = { ...{ a: 1, b: 2 }, a: 9 }
  // Cached object literals in a loop (independent instances & mutations)
  let litSum = 0
  for (let i = 0; i < 6; i++) {
    const item = { x: i, y: i * 2, tag: 'lit' }
    item.x = item.x + 1
    litSum += item.x + item.y
  }
  // constructor property write must not corrupt weak ctor handling
  const ctorObj: any = { a: 1 }
  function DummyCtor() {}
  ctorObj.constructor = DummyCtor
  console.log(
    'SHAPE-IC:',
    out1.join('|'),
    `${s1.a},${s2.a},${s3.a},${s1.c}`,
    `${readAB(delObj)}|${frzErr}:${frz.a}|${accObj.a}:${accBacking}|${readAB(protoChild)}|${symObj.a}:${symObj[sym]}|${dupObj.a}:${dupObj.b}|${litSum}|${ctorObj.constructor === DummyCtor}`,
  )
}

// 2. Class instances, #private fields keeping shapes, MethodIC, overrides & fallbacks
class BaseBox {
  #secret: number
  label: string
  constructor(label: string, secret: number) {
    this.#secret = secret
    this.label = label
  }
  bump(n: number) {
    this.#secret += n
    return `${this.label}:${this.#secret}`
  }
  static tag() {
    return 'BaseBox'
  }
}
class SubBox extends BaseBox {
  extra: number
  constructor(label: string, secret: number, extra: number) {
    super(label, secret)
    this.extra = extra
  }
  override bump(n: number) {
    return `${super.bump(n)}+${this.extra}`
  }
}
class AccBox {
  _v = 1
  get v() {
    return this._v * 10
  }
  set v(x: number) {
    this._v = x + 1
  }
}
const dynName = 'dynMethod56'
class DynBox {
  base = 5;
  [dynName](x: number) {
    return this.base + x
  }
}
function invokeBump(x: any, n: number) {
  return x.bump(n)
}
function testClassAndMethodIC() {
  const b1 = new BaseBox('b1', 10)
  const b2 = new BaseBox('b2', 20)
  const s1 = new SubBox('s1', 30, 5)
  const r1 = [invokeBump(b1, 1), invokeBump(b2, 2), invokeBump(s1, 3), invokeBump(b1, 4)]
  // Own property shadowing a class method
  const shadowed: any = new BaseBox('sh', 1)
  shadowed.bump = (n: number) => `own:${n}`
  // Plain object with user-only method name & builtin-name own method + Object.prototype fallback
  const custom: any = {
    val: 7,
    myCustomMethod_56(k: number) {
      return this.val * k
    },
    slice(n: number) {
      return this.val + n
    },
  }
  const ab = new AccBox()
  ab.v = 4
  const db = new DynBox()
  console.log(
    'METHOD-IC:',
    r1.join('|'),
    invokeBump(shadowed, 9),
    BaseBox.tag(),
    custom.myCustomMethod_56(6),
    custom.slice(3),
    custom.hasOwnProperty('val'),
    custom.hasOwnProperty('missing'),
    custom.toString(),
    `${ab.v}:${ab._v}`,
    (db as any)[dynName](8),
  )
}

// 3. Direct numeric index getNum/setNum across Array, String, Buffer, TypedArray, plain Object
function testNumericIndex() {
  const arr: any[] = [10, 20, 30, 40]
  let sum = 0
  for (let i = 0; i < arr.length; i++) {
    arr[i] = arr[i] + i
    sum += arr[i]
  }
  const oob = arr[99]
  const neg = arr[-1]
  const flt = arr[1.5]
  arr[6] = 77
  const frzArr: any = Object.freeze([1, 2])
  let frzErr = 'ok'
  try {
    frzArr[0] = 9
  } catch (e: any) {
    frzErr = e.name
  }
  const ascii = 'Hello56'
  const uni = 'A😀B'
  const buf = Buffer.from([1, 2, 3, 4])
  buf[2] = 99
  const i32 = new Int32Array([100, -200, 300])
  i32[1] = -55
  const b64 = new BigInt64Array([10n, 20n])
  b64[0] = 42n
  const objNum: any = { 0: 'z', 1: 'o' }
  objNum[1] = 'one'
  console.log(
    'NUM-IDX:',
    `${sum}|${arr.length}:${arr[0]},${arr[3]},${arr[5]},${arr[6]}|${oob}:${neg}:${flt}|${frzErr}:${frzArr[0]}`,
    `${ascii[0]}${ascii[6]}:${ascii[9]}|${uni[0]}:${uni.codePointAt(1)}:${uni[3]}`,
    `${buf[0]},${buf[2]}|${i32[1]}|${b64[0]}|${objNum[0]}:${objNum[1]}`,
  )
}

// 4. RegExp stack-buffered ASCII/Unicode fast paths, ^ anchor, leading char, repeats, replace/split
function testRegexFastPaths() {
  const shortAscii = '/hello/bench?lang=zh&filter[role]=admin'
  const longAscii = `${'a'.repeat(280)}needle-56${'b'.repeat(40)}`
  const rRoute = /^\/hello\/([^/?]+)(?:\?.*)?$/
  const rAlt = /^foo|bar/
  const rMulti = /^line/m
  const rLead = /needle-(\d+)/
  const mRoute = rRoute.exec(shortAscii)
  const mLong = rLead.exec(longAscii)
  const rMany = /(a)(b)(c)(d)(e)(f)(g)(h)(i)(j)(k)(l)(m)(n)(o)(p)(q)(r)/
  const mMany = rMany.exec('abcdefghijklmnopqr')
  const rRep = /(?:(x)|(y))+/
  const mRep = rRep.exec('xyx')
  const rIndices = /(?<word>[a-z]+)-(\d+)/d
  const mIdx: any = rIndices.exec('pre foo-42 post')
  const rUni = /😀(\p{L}+)/u
  const mUni = rUni.exec('hi 😀世界!')
  const plainRep = 'foo-1 foo-2'.replace(/foo/g, 'bar')
  const dollarRep = 'foo-1 foo-2'.replace(/foo-(\d)/g, '[$1:$&]')
  const cbRep = 'a1b2'.replace(/\d/g, (d) => String(Number(d) * 10))
  const splitOut = 'a,b;c,d'.split(/[,;]/).join('/')
  console.log(
    'REGEX:',
    `${rRoute.test(shortAscii)}:${rRoute.test('/other')}:${mRoute?.[1]}`,
    `${rAlt.test('zzbar')}:${rAlt.test('zzz')}:${rMulti.test('x\nline')}`,
    `${mLong?.[1]}:${mMany?.[18]}:${mRep?.[1]}:${mRep?.[2]}`,
    `${mIdx?.groups?.word}:${mIdx?.indices?.[1]?.join('-')}:${mUni?.[1]}`,
    `${plainRep}|${dollarRep}|${cbRep}|${splitOut}|${rRoute.flags}`,
  )
}

// 5. Expanded type-infer: 0-arg pure numeric fn, extended Math, num/bool builtins + .toFixed()
function zeroArgSum() {
  let acc = 0
  for (let i = 1; i <= 20; i++) acc += i
  return acc + Math.cbrt(27) + Math.log2(16) + Math.log10(100) + Math.round(Math.atan2(1, 1) * 100)
}
function testTypeInferExpansion() {
  const n = Number.parseInt('42', 10)
  const bl = Buffer.byteLength('hello-56', 'utf8')
  const okSafe = Number.isSafeInteger(n)
  const okOwn = Object.hasOwn({ a: 1 }, 'a')
  const okAbs = path.posix.isAbsolute('/usr/bin')
  const okBuf = Buffer.isBuffer(Buffer.from('x'))
  console.log(
    'INFER:',
    `${zeroArgSum()}|${n.toFixed(1)}|${bl}|${okSafe}:${okOwn}:${okAbs}:${okBuf}`,
  )
}

// 6. HTTP Server zero-copy headers (post-end getHeader), url_v cache & invalidation, seq + conc
async function testHttpServerPhase3() {
  const finishLog: string[] = []
  let afterLog = ''
  let seq = 0
  const server = http.createServer((req, res) => {
    const id = ++seq
    const u1 = req.url ?? ''
    const u2 = req.url ?? ''
    const sameUrl = u1 === u2
    if (u1.startsWith('/rw')) req.url = '/rewritten-56'
    const uAfter = req.url ?? ''
    res.statusCode = 200
    res.statusMessage = 'OK56'
    res.setHeader('x-req-id', `id-${id}`)
    res.setHeader('content-type', 'application/json')
    res.on('finish', () => {
      if (id <= 2) {
        finishLog.push(
          `${res.getHeader('x-req-id')}:${res.hasHeader('content-type')}:${res.getHeaderNames().sort().join(',')}:${res.statusMessage}`,
        )
      }
    })
    res.end(JSON.stringify({ sameUrl, uAfter, hdr: req.headers['x-test'] ?? 'none' }))
    if (id === 2) {
      afterLog = `after:${res.getHeader('x-req-id')}:${Object.keys(res.getHeaders()).length}`
    }
  })
  await new Promise<void>((r) => server.listen(0, '127.0.0.1', () => r()))
  const { port } = server.address() as { port: number }
  const base = `http://127.0.0.1:${port}`
  try {
    const r1 = await fetch(`${base}/ping`, { headers: { 'x-test': 'v1' } })
    const b1 = await r1.text()
    const r2 = await fetch(`${base}/rw/1`, { headers: { 'x-test': 'v2' } })
    const b2 = await r2.text()
    const conc = await Promise.all(
      [1, 2, 3, 4].map(async (k) => {
        const r = await fetch(`${base}/c/${k}`, { headers: { 'x-test': `c${k}` } })
        return `${r.status}:${(await r.json()).uAfter}`
      }),
    )
    console.log(
      'HTTP56:',
      `${r1.status}:${r1.headers.get('x-req-id')}:${b1}`,
      `${r2.status}:${b2}`,
      conc.join('|'),
      `${finishLog.join('|')}|${afterLog}`,
    )
  } finally {
    await new Promise<void>((r) => server.close(() => r()))
  }
}

testShapesAndPropIC()
testClassAndMethodIC()
testNumericIndex()
testRegexFastPaths()
testTypeInferExpansion()
await testHttpServerPhase3()

// Stress loop for ARC zero-leak + bounded peak_live
const rounds = isLong ? 400 : 10
let stressAcc = 0
const sRe = /^\/api\/([a-z]+)\/(\d+)$/
for (let i = 0; i < rounds; i++) {
  const o: any = { a: i, b: i + 1 }
  o.c = i + 2
  const a = [o.a, o.b, o.c]
  stressAcc = (stressAcc + a[0] + a[2] + (sRe.test(`/api/item/${i}`) ? 1 : 0)) % 1000003
}
console.log('STRESS56:', stressAcc)
