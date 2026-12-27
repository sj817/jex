function shadow(Map: any, Set: any, Object: any, JSON: any) {
  console.log(Map.v, Set.v, Object.v, JSON.v)
}
shadow({ v: 1 }, { v: 2 }, { v: 3 }, { v: 4 })

console.log(typeof Map, typeof Set, typeof Object, typeof JSON)

const k1 = { id: 1 }
const k2 = { id: 1 }
const fnKey = () => 99
const m = new Map<any, any>([
  [k1, 'first'],
  [k2, 'second'],
  [NaN, 'nan1'],
  [0 / 0, 'nan2'],
  [-0, 'zero'],
  ['a', 10],
  [fnKey, 'fn'],
  ['a', 20],
])
console.log(
  m instanceof Map,
  m instanceof Set,
  m instanceof Object,
  typeof m,
  Array.isArray(m),
  m.size,
)
console.log(
  m.get(k1),
  m.get(k2),
  m.has({ id: 1 }),
  m.get(NaN),
  m.has(0),
  m.has(-0),
  m.get(0),
  m.get(-0),
  m.get('a'),
  m.get(fnKey),
  m.get('missing'),
)
const mapKeys = Array.from(m.keys())
console.log(Object.is(mapKeys[3], 0), Object.is(mapKeys[3], -0), mapKeys.length)

const emptyMap = new Map()
const nullMap = new Map(null)
const undefMap = new Map(undefined)
const partialMap = new Map<any, any>([['only'], [], { 0: 'objKey', 1: 'objVal' }])
console.log(
  emptyMap.size,
  nullMap.size,
  undefMap.size,
  partialMap.size,
  partialMap.has('only'),
  partialMap.get('only'),
  partialMap.has(undefined),
  partialMap.get('objKey'),
)

const cloneMap = new Map(m)
const fromEntriesIter = new Map(m.entries())
console.log(cloneMap.size, cloneMap.get(k1), fromEntriesIter.size, fromEntriesIter.get('a'))

const s = new Set<any>([1, NaN, 0 / 0, -0, 0, k1, k2, k1, 'hi'])
console.log(
  s instanceof Set,
  s instanceof Map,
  s instanceof Object,
  typeof s,
  s.size,
  s.has(1),
  s.has(NaN),
  s.has(-0),
  s.has(0),
  s.has(k1),
  s.has(k2),
  s.has({ id: 1 }),
  s.has('missing'),
)
const setArr = Array.from(s)
console.log(Object.is(setArr[2], 0), Object.is(setArr[2], -0), setArr.length)
console.log(
  new Set().size,
  new Set(null).size,
  new Set(undefined).size,
  Array.from(new Set('a😊a中')).join('|'),
)

let seenMap = ''
for (const [k, v] of new Map([
  ['x', 1],
  ['y', 2],
  ['z', 3],
])) {
  if (k === 'y') continue
  seenMap += `${k}=${v},`
}
console.log(seenMap)

let mapSum = 0
for (const v of new Map([
  ['a', 4],
  ['b', 5],
  ['c', 6],
]).values()) {
  if (v === 5) break
  mapSum += v
}
console.log(mapSum)

let mapForEachOut = ''
const fm = new Map([
  ['p', 7],
  ['q', 8],
])
fm.forEach((v, k, self) => {
  mapForEachOut += `${k}:${v}:${self === fm}|`
})
console.log(mapForEachOut)

let setForEachOut = ''
const fs = new Set(['u', 'v'])
fs.forEach((v1, v2, self) => {
  setForEachOut += `${v1}:${v2}:${self === fs}|`
})
console.log(setForEachOut)

let setEntriesPairs = ''
for (const [a, b] of fs.entries()) setEntriesPairs += `${a}=${b},`
console.log(setEntriesPairs, Array.from(fs.keys()).join(','), Array.from(fs.values()).join(','))

const [d1, d2, ...dRest] = new Set([10, 20, 30, 40])
const [[mk1, mv1], [mk2, mv2]] = fm
const { size: fmSize } = fm
const { size: fsSize } = fs
console.log(d1, d2, dRest.join('-'), mk1, mv1, mk2, mv2, fmSize, fsSize)
console.log([...new Set(['a', 'b'])].join('/'), [...fm.keys()].join('/'), [...fm.values()].join('/'))

let arrIter = ''
for (const [i, v] of ['x', 'y'].entries()) arrIter += `${i}:${v},`
console.log(
  arrIter,
  Array.from(['x', 'y'].keys()).join(','),
  Array.from(['x', 'y'].values()).join(','),
  [] instanceof Array,
  {} instanceof Array,
  [] instanceof Object,
  null instanceof Object,
  1 instanceof Object,
)

class Widget {
  static kind = 'ui'
  label: string
  constructor(label: string) {
    this.label = label
  }
  show() {
    return this.label
  }
}
const w = new Widget('btn')
const ordered = { b: 1, '10': 'ten', '2': 'two', a: 2, '0': 'zero', '-1': 'neg', '01': 'pad' }
console.log(Object.keys(ordered).join(','))
console.log(Object.values(ordered).join(','))
console.log(
  Object.entries(ordered)
    .map(([k, v]) => `${k}=${v}`)
    .join('|'),
)
console.log(
  Object.keys(['a', 'b']).join(','),
  Object.values(['a', 'b']).join(','),
  Object.keys('a中').join(','),
  Object.values('a中').join(','),
  Object.keys('a😊').join(','),
  Object.keys(w).join(','),
  Object.values(w).join(','),
  Object.keys(Widget).join(','),
  Object.keys(m).length,
  Object.keys(s).length,
  Object.keys(new Error('e')).length,
  Object.keys(42).length,
)

const built = Object.fromEntries([
  ['x', 1],
  [2, 'two'],
  [-0, 'z'],
  ['x', 9],
  [true, 'yes'],
])
const fromMapObj = Object.fromEntries(fm)
const fromSetEntries = Object.fromEntries(fs.entries())
console.log(
  Object.keys(built).join(','),
  built.x,
  built['2'],
  built['0'],
  built.true,
  fromMapObj.p,
  fromMapObj.q,
  fromSetEntries.u,
  fromSetEntries.v,
)

const merged = Object.assign(
  { a: 1, b: 2 },
  null,
  undefined,
  { b: 20, c: 30 },
  42,
  new Map([['z', 9]]),
  ['x'],
)
console.log(Object.keys(merged).join(','), merged.a, merged.b, merged.c, merged['0'])

const withUndef = { a: undefined }
console.log(
  Object.hasOwn(withUndef, 'a'),
  Object.hasOwn(withUndef, 'b'),
  Object.hasOwn(withUndef, 'toString'),
  Object.hasOwn(withUndef, '__proto__'),
  Object.hasOwn([10, 20], 0),
  Object.hasOwn([10, 20], '1'),
  Object.hasOwn([10, 20], 'length'),
  Object.hasOwn([10, 20], 2),
  Object.hasOwn([10, 20], '01'),
  Object.hasOwn('a😊', 0),
  Object.hasOwn('a😊', 2),
  Object.hasOwn('a😊', 3),
  Object.hasOwn('a😊', 'length'),
  Object.hasOwn(m, 'size'),
  Object.hasOwn(s, 'size'),
  Object.hasOwn(w, 'label'),
  Object.hasOwn(w, 'show'),
  Object.hasOwn(42, 'x'),
)

console.log(
  Object.is(NaN, NaN),
  Object.is(0, -0),
  Object.is(-0, -0),
  Object.is(0, 0),
  Object.is(null, undefined),
  Object.is(k1, k1),
  Object.is(k1, k2),
  Object.is(),
)

console.log(
  Array.of().length,
  Array.of(3).join(','),
  Array.of(1, 'a', null, undefined).join('|'),
  Array.of(...fs).join(','),
)
console.log(
  Array.from('a😊').join('|'),
  Array.from(fs, (x, i) => `${i}:${x}`).join(','),
  Array.from({ length: 3 }, (_, i) => i * 2).join(','),
  Array.from({ 0: 'k', 1: 'v', length: 2 }).join(':'),
  Array.from({}).length,
  Array.from(42 as any).length,
)

function checkTypeError(fn: () => any) {
  try {
    fn()
    return 'none'
  } catch (e: any) {
    return `${e instanceof Error}:${e.name}`
  }
}
console.log(
  checkTypeError(() => new Map(123 as any)),
  checkTypeError(() => new Map([1 as any])),
  checkTypeError(() => new Set(123 as any)),
  checkTypeError(() => Object.keys(null as any)),
  checkTypeError(() => Object.values(undefined as any)),
  checkTypeError(() => Object.entries(null as any)),
  checkTypeError(() => Object.hasOwn(null as any, 'a')),
  checkTypeError(() => Object.fromEntries(123 as any)),
  checkTypeError(() => Object.fromEntries([1 as any])),
  checkTypeError(() => Array.from(null as any)),
  checkTypeError(() => Array.from([1], 42 as any)),
)

try {
  Array.from([1, 2, 3], (x) => {
    if (x === 2) throw new Error('stop-from')
    return { x }
  })
} catch (e: any) {
  console.log(e.message)
}

try {
  fm.forEach((v, k) => {
    if (k === 'q') throw new Error('stop-map-' + v)
  })
} catch (e: any) {
  console.log(e.message)
}

const count = process.argv[2] === 'long' ? 10000 : 2
let last = ''
for (let i = 0; i < count; i++) {
  const mp = new Map([
    ['k', i],
    ['n', i + 1],
  ])
  const st = new Set([i, i + 1, i])
  const ob = Object.fromEntries(mp)
  last = `${ob.k}:${st.size}:${Array.from(mp.values()).join('-')}`
}
console.log(last)

if (process.argv[2] === 'badcb') fm.forEach(123 as any)
if (process.argv[2] === 'thisarg') Array.from([1], (x) => x, {})
if (process.argv[2] === 'unbound') console.log((fm as any).get)
if (process.argv[2] === 'surrogate') console.log(Object.values('a😊').length)
