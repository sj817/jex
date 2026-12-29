// Perf Phase-2 (v0.1.0-alpha.55) ARC regression & correctness fixture.
// Exercises PropIndex, Array cap doubling & ArrayExtras, ASCII/Unicode strings,
// unboxed i32/u32/bit32 math, borrowed-read mutation hazards, JSON fast path, and HTTP keep-alive.
import http from 'node:http'

function catchErrName(fn: () => void): string {
  try {
    fn()
    return 'none'
  } catch (e: any) {
    return e.name
  }
}

// 1a. Large object PropIndex (>20 keys): dynamic insert, lookup, mutate, delete, re-insert.
function testPropIndexMutation(): string {
  const big: Record<string, any> = {}
  for (let i = 0; i < 24; i++) big[`k${i}`] = i * 10

  const initLookups = `${big.k0},${big.k12},${big.k23},${big.missing === undefined}`
  big.k0 = 999
  big.k12 = 1234
  big.k23 = 2345

  const delHead = delete big.k0
  const delNearHead = delete big.k5
  const delMid = delete big.k12
  const delNearTail = delete big.k19
  const delTail = delete big.k23
  const delMiss = delete big.noSuchKey

  const afterDelIn = [
    'k0' in big,
    'k1' in big,
    'k5' in big,
    'k12' in big,
    'k19' in big,
    'k22' in big,
    'k23' in big,
  ].join(',')
  const keysAfterDel = Object.keys(big)
  const delKeysSig = `${keysAfterDel.length}:${keysAfterDel.join(',')}`

  // Re-insert deleted keys + add k24..k30 (re-triggers PropIndex build & growth)
  big.k0 = 1000
  big.k12 = 1012
  big.k23 = 1023
  big.k5 = 1005
  big.k19 = 1019
  for (let i = 24; i <= 30; i++) big[`k${i}`] = i * 100

  const keysFinal = Object.keys(big)
  const reLookups = [
    big.k0,
    big.k1,
    big.k5,
    big.k11,
    big.k12,
    big.k19,
    big.k22,
    big.k23,
    big.k24,
    big.k30,
    big.k99 === undefined,
  ].join(',')
  return [
    initLookups,
    `${delHead},${delNearHead},${delMid},${delNearTail},${delTail},${delMiss}`,
    afterDelIn,
    delKeysSig,
    reLookups,
    `${keysFinal.length}:${keysFinal.slice(-12).join(',')}`,
  ].join('|')
}

// 1b. Large object (>15 keys) with Symbol keys, literal + defineProperty accessors, and prototypes.
function testPropIndexMetaAndProto(): string {
  const symA = Symbol('symA')
  const symB = Symbol('symB')
  const proto1: Record<string, any> = { inherited1: 'fromP1', shared: 'p1' }
  const proto2: Record<string, any> = { inherited2: 'fromP2', shared: 'p2' }

  const obj: Record<PropertyKey, any> = {
    __proto__: proto1,
    p0: 0,
    p1: 1,
    p2: 2,
    p3: 3,
    p4: 4,
    p5: 5,
    p6: 6,
    p7: 7,
    p8: 8,
    p9: 9,
    p10: 10,
    p11: 11,
    p12: 12,
    p13: 13,
    p14: 14,
    p15: 15,
    _acc: 5,
    get litAcc() {
      return this._acc * 2
    },
    set litAcc(v: number) {
      this._acc = v
    },
  }
  obj[symA] = 'alpha'
  obj[symB] = 'beta'

  Object.defineProperty(obj, 'dynAcc', {
    get(this: any) {
      return this.p10 + this._acc
    },
    set(this: any, v: number) {
      this._acc = v - this.p10
    },
    enumerable: true,
    configurable: true,
  })

  const beforeLit = obj.litAcc
  obj.litAcc = 12
  const afterLit = obj.litAcc
  const beforeDyn = obj.dynAcc
  obj.dynAcc = 35
  const afterDyn = `${obj._acc}:${obj.dynAcc}`
  const p1Read = `${obj.inherited1}:${obj.shared}:${'inherited1' in obj}`

  Object.setPrototypeOf(obj, proto2)
  const p2Read = `${obj.inherited1 === undefined}:${obj.inherited2}:${obj.shared}:${'inherited2' in obj}`
  const symRead = `${obj[symA]}:${obj[symB]}:${symA in obj}:${Object.getOwnPropertySymbols(obj).length}`
  const keyChecks = `${obj.p0}:${obj.p15}:${Object.keys(obj).length}:${'litAcc' in obj}:${'dynAcc' in obj}`

  return [beforeLit, afterLit, beforeDyn, afterDyn, p1Read, p2Read, symRead, keyChecks].join('|')
}

// 1c. Object.assign, Object.preventExtensions, and Object.freeze on large (>15-key) objects.
function testPropIndexIntegrity(): string {
  const src: Record<string, number> = {}
  const dst: Record<string, number> = {}
  for (let i = 0; i < 18; i++) {
    src[`s${i}`] = i + 100
    dst[`d${i}`] = i
  }
  dst.s0 = -1
  dst.s17 = -2
  Object.assign(dst, src)
  const assignSig = `${Object.keys(dst).length}:${dst.d0}:${dst.d17}:${dst.s0}:${dst.s9}:${dst.s17}`

  const extObj: Record<string, number> = {}
  for (let i = 0; i < 18; i++) extObj[`e${i}`] = i
  Object.preventExtensions(extObj)
  extObj.e0 = 500
  extObj.e17 = 517
  const extAddErr = catchErrName(() => {
    extObj.e18 = 18
  })
  const extDelOk = delete extObj.e9
  const extSig = `${Object.isExtensible(extObj)}:${Object.isFrozen(extObj)}:${extObj.e0}:${extObj.e17}:${extAddErr}:${extDelOk}:${'e9' in extObj}:${Object.keys(extObj).length}`

  const frzObj: Record<string, number> = {}
  for (let i = 0; i < 18; i++) frzObj[`f${i}`] = i * 3
  Object.freeze(frzObj)
  const frzMutErr = catchErrName(() => {
    frzObj.f0 = 999
  })
  const frzAddErr = catchErrName(() => {
    frzObj.f99 = 1
  })
  const frzDelErr = catchErrName(() => {
    delete frzObj.f10
  })
  const frzSig = `${Object.isFrozen(frzObj)}:${Object.isSealed(frzObj)}:${Object.isExtensible(frzObj)}:${frzMutErr}:${frzAddErr}:${frzDelErr}:${frzObj.f0}:${frzObj.f10}:${frzObj.f17}`

  return [assignSig, extSig, frzSig].join('|')
}

// 2a. Array cap doubling (push 60 -> pop -> shift -> unshift -> splice -> length shrink/grow -> slice -> sort).
function testArrayDoubling(): string {
  const arr: any[] = []
  for (let i = 0; i < 60; i++) arr.push((i * 7 + 3) % 53)
  const lenAfterPush = arr.length

  let popSum = 0
  for (let i = 0; i < 10; i++) popSum += arr.pop()
  let shiftSum = 0
  for (let i = 0; i < 5; i++) shiftSum += arr.shift()
  const lenAfterUnshift = arr.unshift(101, 102, 103)

  const spliced = arr.splice(10, 4, 201, 202)
  const midLen = arr.length

  // Shrink via .length = 10, then grow via .length = 15 (fills with undefined)
  arr.length = 10
  const shrinkSnap = `${arr.length}:${arr[0]}:${arr[9]}`
  arr.length = 15
  const growSnap = `${arr.length}:${arr[9]}:${arr[10] === undefined}:${arr[14] === undefined}`

  const sliced = arr.slice(0, 12)
  const nums = arr.slice(0, 10)
  nums.sort((a: number, b: number) => a - b)

  let checksum = 0
  for (let i = 0; i < nums.length; i++) checksum = (checksum * 31 + nums[i]) % 1000000007

  return [
    lenAfterPush,
    popSum,
    shiftSum,
    lenAfterUnshift,
    `${spliced.join(',')}/${midLen}`,
    shrinkSnap,
    growSnap,
    `${sliced.length}:${sliced[10] === undefined}`,
    `${nums.join(',')}`,
    checksum,
  ].join('|')
}

// 2b. ArrayExtras: regex match (index/input/groups/keys) + tagged template .raw.
function tagRaw(strings: TemplateStringsArray, ...vals: unknown[]): string {
  return [
    strings.length,
    strings[0] === 'a\nb',
    strings.raw[0] === 'a\\nb',
    strings[1] === '\tc',
    strings.raw[1] === '\\tc',
    vals.join(','),
    Array.isArray(strings),
    Array.isArray(strings.raw),
    Object.isFrozen(strings),
    Object.isFrozen(strings.raw),
  ].join(':')
}

function testArrayExtras(): string {
  const m = /(?<w>\w+)-(\d+)/.exec('pre foo-42 post')!
  const matchInfo = [
    m[0],
    m[1],
    m[2],
    m.index,
    m.input,
    m.groups?.w,
    Object.keys(m).join(','),
  ].join('/')
  const tmpl = tagRaw`a\nb${42}\tc`
  const rawBuilt = String.raw`a\nb${7}\t!`
  return `${matchInfo}|${tmpl}|${rawBuilt}`
}

// 3a. ASCII string fast paths.
function testAsciiStrings(): string {
  const s = '  Hello-JEX-55-World  '
  const core = s.trim()
  const lowerAlready = 'already-lower-123'
  const upperAlready = 'ALREADY-UPPER-123'
  return [
    core.length,
    core[0],
    core[100] === undefined,
    core.charAt(6),
    core.at(-1),
    core.charCodeAt(0),
    core.slice(2, -1),
    core.substring(5, 1),
    core.indexOf('JEX'),
    core.indexOf('ZZZ'),
    'ababa'.lastIndexOf('ba'),
    core.includes('55'),
    core.startsWith('Hello'),
    core.endsWith('World'),
    core.split('-').join('/'),
    'a,b,c,d'.split(',', 2).join('/'),
    `'${s.trimStart()}'`,
    `'${s.trimEnd()}'`,
    'foo-bar-foo'.replace('foo', 'baz'),
    'foo-bar-foo'.replaceAll('foo', 'baz'),
    lowerAlready.toLowerCase(),
    core.toLowerCase(),
    upperAlready.toUpperCase(),
    core.toUpperCase(),
    'ab'.repeat(3),
    'hi'.concat('-', 'jex', '-', '55'),
    String.fromCharCode(65),
    String.fromCharCode(65, 66, 67),
    core.toString() === core,
    core.valueOf() === core,
  ].join('|')
}

// 3b. Non-ASCII (UTF-16 surrogate pairs / Chinese / Unicode whitespace) + single-alloc ARC sharing.
function testUnicodeAndSharingStrings(): string {
  const u = '你好😀世界'
  const ws = '\uFEFF\u00A0你好😀世界\u3000\u00A0'
  const uniInfo = [
    u.length,
    u[0],
    u[4],
    u[100] === undefined,
    u.charAt(1),
    u.at(-1),
    u.charCodeAt(2),
    u.charCodeAt(3),
    u.codePointAt(2),
    u.slice(2, 4),
    u.substring(4, 6),
    u.indexOf('世'),
    u.lastIndexOf('好'),
    u.includes('世界'),
    u.startsWith('你好'),
    u.endsWith('世界'),
    u.split('😀').join('/'),
    ws.trim(),
    ws.trimStart().length,
    ws.trimEnd().length,
    u.replace('😀', '[$&-$$]'),
    'a😀b😀c'.replaceAll('😀', '★'),
  ].join('|')

  // Single-alloc String.copy / concat ARC sharing
  const dynPrefix = 'dyn-' + String(55)
  const s1 = dynPrefix.concat('-tail')
  const s2 = s1
  const s3 = s1.toString()
  const s4 = s1.valueOf()
  const s5 = `${dynPrefix}-tail`
  const held = [s1, s2, s3, s4]
  const shareInfo = [
    s1 === s2,
    s1 === s3,
    s1 === s4,
    s1 === s5,
    held[0] === held[3],
    s1.slice(0, 3),
  ].join(',')

  return `${uniInfo}|SHARE:${shareInfo}`
}

// 4. Unboxed i32 / u32 / bit32 bitwise math edge cases.
function xorshiftImul(rounds: number): number {
  let x = 2463534242
  let acc = 0
  for (let i = 0; i < rounds; i++) {
    x ^= x << 13
    x ^= x >>> 17
    x ^= x << 5
    acc = (acc + Math.imul(x, 0x9e3779b1)) >>> 0
  }
  return acc >>> 0
}

function addWrapU32(a: number, b: number): number {
  return (a + b) >>> 0
}

function bit32EscapeSigned(seed: number, rounds: number): number {
  let x = seed | 0
  for (let i = 0; i < rounds; i++) {
    x ^= x << 13
    x ^= x >>> 17
    x ^= x << 5
  }
  x |= 0x80000000
  return x
}

function bit32EscapeBranch(seed: number, unsignedOut: boolean): number {
  let x = seed | 0
  x ^= x << 13
  x ^= x >>> 17
  x |= 0x80000000
  if (unsignedOut) {
    x = x >>> 0
  } else {
    x = x | 0
  }
  return x
}

function negZeroIdentity(v: number): number {
  return v * 1
}

function testBitwiseEdgeCases(): string {
  const nz = negZeroIdentity(-0)
  const negOne = -1
  const negFive = -5
  const fltPos = 1.9
  const fltNeg = -1.9
  const big4g = 4294967296
  const big4g1 = 4294967297
  return [
    xorshiftImul(1000),
    negOne >>> 0,
    negOne >> 1,
    negFive | 0,
    Object.is(nz, -0),
    1 / nz === -Infinity,
    Object.is(nz | 0, 0),
    Object.is(nz >>> 0, 0),
    fltPos | 0,
    fltNeg | 0,
    fltNeg >>> 0,
    Math.imul(0x7fffffff, 2),
    Math.imul(-3, 7),
    big4g | 0,
    big4g1 >>> 0,
    addWrapU32(0xffffffff, 2),
    addWrapU32(0x80000000, 0x80000005),
    Math.clz32(0),
    Math.clz32(16),
    Math.clz32(-1),
    bit32EscapeSigned(2463534242, 7),
    bit32EscapeBranch(2463534242, false),
    bit32EscapeBranch(2463534242, true),
  ].join('|')
}

// 5a. Borrowed-read mutation hazards (aliasing, refcount-1 setter, computed read, getter mutating holder).
let mutHolder: any = null

function testBorrowedMutationHazards(): string {
  // Aliased computed write: o[(o = { a: 2 }, 'a')] = 99
  let o: any = { a: 1 }
  const oldO = o
  o[((o = { a: 2 }), 'a')] = 99
  const aliasRes = `${oldO.a}:${o.a}`

  // Refcount-1 computed write with setter (UAF test if base was borrowed instead of retained!)
  let setterLog = ''
  let t: any = {
    tag: 'oldT',
    set a(v: number) {
      setterLog = `${this.tag}->${v}`
    },
  }
  t[((t = { tag: 'newT', a: 2 }), 'a')] = 99
  const ref1CompRes = `${setterLog}:${t.tag}:${t.a}`

  // Refcount-1 dot write where RHS mutates base local
  let rhsLog = ''
  let u: any = {
    tag: 'oldU',
    set a(v: number) {
      rhsLog = `${this.tag}->${v}`
    },
  }
  u.a = ((u = { tag: 'newU', a: 5 }), 77)
  const ref1DotRes = `${rhsLog}:${u.tag}:${u.a}`

  // Computed read where key expression mutates base local
  let r: any = { x: 10 }
  const rRead = r[((r = { x: 20 }), 'x')]
  const compReadRes = `${rRead}:${r.x}`

  // Getter that mutates the variable holding the object itself (refcount-1 holder, cycle-free)
  mutHolder = {
    v: 15,
    get selfMut() {
      const before = this.v
      mutHolder = { v: 999 }
      return before + this.v
    },
  }
  const getterVal = mutHolder.selfMut
  const getterNext = mutHolder.v
  mutHolder = null
  const getterRes = `${getterVal}:${getterNext}`

  return [aliasRes, ref1CompRes, ref1DotRes, compReadRes, getterRes].join('|')
}

// 5b. Borrowed typeof, if/!, ===/!==/==/!=, and switch (literal & computed cases).
function dynTypeof(v: unknown): string {
  return typeof v
}

function dynTruthy(v: unknown): string {
  const ifBranch = v ? 1 : 0
  const bang = !v ? 0 : 1
  return `${ifBranch}${bang}`
}

function switchDispatch(val: unknown, dynKey: string): string {
  switch (val) {
    case 0:
      return 'zero'
    case 1:
    case 2:
      return 'one-or-two'
    case 'alpha':
      return 'lit-alpha'
    case `${dynKey}-hit`:
      return 'comp-hit'
    case null:
      return 'nil'
    default:
      return 'other'
  }
}

function testBorrowedChecksAndSwitch(): string {
  const sym = Symbol('t')
  const fn = () => 1
  const objA = { k: 1 }
  const objB = { k: 1 }

  const types = [
    dynTypeof(undefined),
    dynTypeof(null),
    dynTypeof(true),
    dynTypeof(42),
    dynTypeof('hi'),
    dynTypeof(10n),
    dynTypeof(sym),
    dynTypeof(fn),
    dynTypeof(objA),
    dynTypeof([1]),
  ].join(',')

  const truth = [
    dynTruthy(0),
    dynTruthy(-0),
    dynTruthy(NaN),
    dynTruthy(1),
    dynTruthy(''),
    dynTruthy('x'),
    dynTruthy(null),
    dynTruthy(undefined),
    dynTruthy(false),
    dynTruthy(true),
    dynTruthy(objA),
    dynTruthy(0n),
    dynTruthy(1n),
  ].join(',')

  const u: any = undefined
  const nl: any = null
  const z: any = 0
  const f: any = false
  const e: any = ''
  const nan: any = NaN
  const eqs = [
    nl === u,
    nl !== u,
    nl == u,
    nl != u,
    z === f,
    z == f,
    e == f,
    e == z,
    nl == z,
    u == f,
    nan === nan,
    nan !== nan,
    nan == nan,
    objA === objA,
    objA === objB,
    objA == objB,
    ('he' + 'llo') === 'hello',
    '42' == (42 as any),
  ]
    .map((b) => (b ? '1' : '0'))
    .join('')

  const sw = [
    switchDispatch(0, 'k'),
    switchDispatch(1, 'k'),
    switchDispatch(2, 'k'),
    switchDispatch('alpha', 'k'),
    switchDispatch('k-hit', 'k'),
    switchDispatch(null, 'k'),
    switchDispatch(undefined, 'k'),
  ].join(',')

  return [types, truth, eqs, sw].join('|')
}

// 6. JSON.stringify / JSON.parse fast path.
function testJsonFastPath(): string {
  const bigPlain: Record<string, any> = {}
  for (let i = 0; i < 16; i++) bigPlain[`f${i}`] = i % 2 === 0 ? i : `v${i}`
  bigPlain.nested = { arr: [1, true, null, 'a"b\\c\n\t\r'], inner: { ok: true } }
  bigPlain.skipUndef = undefined
  bigPlain.skipFn = () => 1

  const s1 = JSON.stringify(bigPlain)
  const p1 = JSON.parse(s1)
  const rt1 = `${p1.f0}:${p1.f15}:${p1.nested.arr[3] === 'a"b\\c\n\t\r'}:${'skipUndef' in p1}:${'skipFn' in p1}`

  // ECMA-262 ascending numeric key order (small & large >15 keys)
  const numSmall = { b: 1, '2': 'two', '1': 'one', a: 0 }
  const sNumSmall = JSON.stringify(numSmall)
  const numBig: Record<string, any> = { z: 9, '10': 'ten', '2': 'two', '1': 'one', a: 0 }
  for (let i = 0; i < 14; i++) numBig[`k${i}`] = i
  const numBigKeys = Object.keys(JSON.parse(JSON.stringify(numBig))).slice(0, 6).join(',')

  // toJSON, replacer (fn & array), space indentation
  const withToJson = {
    label: 'wrap',
    item: {
      n: 7,
      toJSON(key: string) {
        return { key, v: this.n * 3 }
      },
    },
  }
  const sToJson = JSON.stringify(withToJson)
  const sRepFn = JSON.stringify({ a: 1, b: 2, c: 3 }, (k, v) =>
    k === 'b' ? undefined : typeof v === 'number' ? v + 10 : v,
  )
  const sRepArr = JSON.stringify({ a: 1, b: 2, c: 3 }, ['c', 'a'])
  const sSpace = JSON.stringify({ a: 1, b: [2] }, null, 2)

  return [rt1, sNumSmall, numBigKeys, sToJson, sRepFn, sRepArr, JSON.stringify(sSpace)].join('|')
}

// 7. HTTP Server Keep-Alive zero-copy, req.url & expando/prototype mutation, and post-end getHeader.
async function testHttpKeepAlive(cycles: number): Promise<string> {
  const postEndLog: string[] = []
  let reqCount = 0

  const server = http.createServer((req: any, res: any) => {
    reqCount++
    if (req.method === 'GET' && req.url === '/hello') {
      req.customTag = `mw-${reqCount}`
      res.locals = { seq: reqCount }
      const reqProto: any = Object.create(Object.getPrototypeOf(req))
      reqProto.describe = function (this: any) {
        return `${this.method}:${this.url}:${this.customTag}`
      }
      Object.setPrototypeOf(req, reqProto)
      req.url = '/rewritten-hello'
      res.setHeader('X-Test', `get-${reqCount}`)
      res.setHeader('Content-Type', 'text/plain')
      res.statusCode = 200
      res.end(`${req.describe()}|loc=${res.locals.seq}`)
      // Verify getHeader / hasHeader STILL work AFTER res.end()!
      postEndLog.push(
        `g:${res.getHeader('x-test')}:${res.hasHeader('x-test')}:${res.getHeader('content-type')}`,
      )
      return
    }
    if (req.method === 'POST' && req.url === '/json') {
      const chunks: Buffer[] = []
      req.on('data', (c: Buffer) => chunks.push(c))
      req.on('end', () => {
        const parsed = JSON.parse(Buffer.concat(chunks).toString('utf8'))
        res.setHeader('X-Test', `post-${req.headers['x-seq']}`)
        res.writeHead(201, { 'content-type': 'application/json' })
        res.end(
          JSON.stringify({
            msg: parsed.msg,
            doubled: parsed.n * 2,
            seq: req.headers['x-seq'],
          }),
        )
        postEndLog.push(`p:${res.getHeader('x-test')}`)
      })
      return
    }
    if (req.method === 'GET' && req.url.startsWith('/ping/')) {
      req.url = `/pong/${req.url.slice(6)}`
      res.setHeader('X-Test', `ping-${req.headers['x-seq']}`)
      res.statusCode = 200
      res.end(`${req.url}:${req.headers['x-seq']}`)
      postEndLog.push(`k:${res.getHeader('x-test')}`)
      return
    }
    res.writeHead(404)
    res.end('miss')
  })

  await new Promise<void>((resolve) => {
    server.listen(0, '127.0.0.1', () => resolve())
  })
  const addr: any = server.address()
  const base = `http://127.0.0.1:${addr.port}`

  let lastSummary = ''
  try {
    for (let c = 0; c < cycles; c++) {
      // 4 sequential Keep-Alive requests on the same host:port
      const r1 = await fetch(`${base}/hello`)
      const b1 = `${r1.status}/${r1.headers.get('x-test')}/${await r1.text()}`

      const r2 = await fetch(`${base}/json`, {
        method: 'POST',
        headers: { 'content-type': 'application/json', 'x-seq': '2' },
        body: JSON.stringify({ msg: 'keep-alive', n: 21 }),
      })
      const j2: any = await r2.json()
      const b2 = `${r2.status}/${r2.headers.get('x-test')}/${j2.msg}:${j2.doubled}:${j2.seq}`

      const r3 = await fetch(`${base}/ping/3`, { headers: { 'x-seq': '3' } })
      const b3 = `${r3.status}/${r3.headers.get('x-test')}/${await r3.text()}`

      const r4 = await fetch(`${base}/json`, {
        method: 'POST',
        headers: { 'content-type': 'application/json', 'x-seq': '4' },
        body: JSON.stringify({ msg: '你好😀', n: 7 }),
      })
      const j4: any = await r4.json()
      const b4 = `${r4.status}/${r4.headers.get('x-test')}/${j4.msg}:${j4.doubled}:${j4.seq}`

      lastSummary = [b1, b2, b3, b4].join(';')
    }
  } finally {
    await new Promise<void>((resolve) => {
      server.close(() => resolve())
    })
  }
  return `${lastSummary}|POSTEND(${postEndLog.length}):${postEndLog.slice(-4).join(',')}|closed=${!server.listening}`
}

// 8. Bounded-memory stress loop exercising all Phase-2 paths cleanly.
function runStress(rounds: number): number {
  let acc = 0
  for (let i = 0; i < rounds; i++) {
    const o: Record<string, number> = {}
    for (let k = 0; k < 20; k++) o[`k${k}`] = i + k
    delete o.k0
    delete o.k10
    o.k0 = i * 2
    o.k20 = i + 20
    const arr: number[] = []
    for (let j = 0; j < 20; j++) arr.push((i + j) & 31)
    arr.pop()
    arr.shift()
    const m = /(?<w>\w+)-(\d+)/.exec(`item-${i}`)
    const s = JSON.stringify({ a: o.k0, b: o.k20, len: arr.length, w: m?.groups?.w })
    const p = JSON.parse(s)
    acc = (acc + p.a + p.len + xorshiftImul(10)) >>> 0
  }
  return acc >>> 0
}

async function main() {
  const isLong = process.argv[2] === 'long'
  console.log('PROP-MUT:', testPropIndexMutation())
  console.log('PROP-META:', testPropIndexMetaAndProto())
  console.log('PROP-INT:', testPropIndexIntegrity())
  console.log('ARR-CAP:', testArrayDoubling())
  console.log('ARR-EXT:', testArrayExtras())
  console.log('STR-ASCII:', testAsciiStrings())
  console.log('STR-UNI:', testUnicodeAndSharingStrings())
  console.log('BIT:', testBitwiseEdgeCases())
  console.log('BORROW-HAZ:', testBorrowedMutationHazards())
  console.log('BORROW-CHK:', testBorrowedChecksAndSwitch())
  console.log('JSON:', testJsonFastPath())
  console.log('HTTP:', await testHttpKeepAlive(isLong ? 2 : 1))
  console.log('STRESS:', runStress(isLong ? 150 : 5))
}

await main()
