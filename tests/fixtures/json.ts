// No explicit `throw` statements in this file: verifies built-in throws enable exception handling.
const parsed = JSON.parse(
  '{"name":"Jex","cn":"中文","emoji":"\\uD83D\\uDE0A","esc":"a\\"b\\\\c\\/d\\be\\ff\\ng\\rh\\ti\\u0000\\u001f","nums":[0,-0,42,-3.5,1e-7,1e22,1e309,-1e309],"flags":[true,false,null],"nested":{"x":[1,{"y":2}]}}',
)
console.log(
  parsed.name,
  parsed.cn,
  parsed.emoji,
  parsed.esc.length,
  Object.is(parsed.nums[1], -0),
  parsed.nums[2],
  parsed.nums[3],
  parsed.nums[4],
  parsed.nums[5],
  parsed.nums[6],
  parsed.nums[7],
  parsed.flags[0],
  parsed.flags[1],
  parsed.flags[2],
  parsed.nested.x[1].y,
)

const dup = JSON.parse('{"a":1,"b":2,"a":3}')
const numKeys = JSON.parse('{"b":1,"10":2,"2":3,"0":4}')
const protoObj = JSON.parse('{"__proto__":7,"ok":true}')
console.log(
  Object.keys(dup).join(','),
  dup.a,
  Object.keys(numKeys).join(','),
  Object.hasOwn(protoObj, '__proto__'),
  protoObj['__proto__'],
  JSON.parse(123 as any),
  JSON.parse(true as any),
  JSON.parse(null as any),
  Object.is(JSON.parse(-0 as any), 0),
)

const badInputs: any[] = [
  '',
  '   ',
  '{bad}',
  '[1,]',
  "{'a':1}",
  'undefined',
  'NaN',
  '+1',
  '01',
  '1 2',
  '"a\nb"',
  undefined,
]
const badResults = badInputs.map((text) => {
  try {
    JSON.parse(text)
    return 'ok'
  } catch (e: any) {
    return `${e instanceof Error}:${e.name}:${e.message.length > 0}`
  }
})
console.log(badResults.join('|'))
try {
  // @ts-expect-error testing missing argument
  JSON.parse()
  console.log('missing-arg-ok')
} catch (e: any) {
  console.log(e instanceof Error, e.name)
}

class Point {
  x: number
  y: number
  constructor(x: number, y: number) {
    this.x = x
    this.y = y
  }
}
class Wrapped {
  val: number
  constructor(val: number) {
    this.val = val
  }
  toJSON(key: string) {
    return { key, doubled: this.val * 2 }
  }
}
const leaf = { id: 1 }
console.log(
  JSON.stringify(undefined),
  JSON.stringify(() => 1),
  JSON.stringify(Point),
  JSON.stringify(null),
  JSON.stringify(true),
  JSON.stringify(false),
  JSON.stringify(0),
  JSON.stringify(-0),
  JSON.stringify(NaN),
  JSON.stringify(Infinity),
  JSON.stringify(-Infinity),
)
console.log(JSON.stringify([1, undefined, () => 2, Point, NaN, Infinity, -0, null]))
console.log(
  JSON.stringify({
    a: 1,
    b: undefined,
    c: () => 2,
    d: Point,
    e: NaN,
    f: -0,
    g: null,
    '0': 'first',
  }),
)
console.log(JSON.stringify('a"b\\c\n\r\t\b\f\u0000\u001f中😊'))
console.log(
  JSON.stringify(new Map([['a', 1]])),
  JSON.stringify(new Set([1, 2])),
  JSON.stringify(new Error('msg')),
  JSON.stringify(new Point(3, 4)),
  JSON.stringify({ w: new Wrapped(5) }),
  JSON.stringify({ custom: { toJSON: (k: string) => `json:${k}` } }),
  JSON.stringify([leaf, leaf]),
)

console.log(JSON.stringify({ a: 1, b: [2, 3], c: [], d: {} }, null, 2))
console.log(JSON.stringify({ a: 1, b: [2] }, null, '->'))
console.log(JSON.stringify({ a: 1, b: 2, c: 3 }, ['c', 'a', 'c']))
console.log(
  JSON.stringify(
    { a: 1, b: 2, c: 3 },
    (k, v) => (k === 'b' ? undefined : typeof v === 'number' ? v * 10 : v),
  ),
)
console.log(JSON.stringify(undefined, (_k, v) => (v === undefined ? 'root' : v)))

// Dynamic circular reference via replacer (exercises ancestor stack in both ARC and no-ARC)
const cyclic = { a: 1 }
try {
  JSON.stringify(cyclic, (k, v) => (k === 'a' ? cyclic : v))
  console.log('missed-cycle')
} catch (e: any) {
  console.log(e instanceof Error, e.name)
}

// Replacer throwing mid-serialization must release buffers and temps cleanly
try {
  JSON.stringify({ a: [1, 2], b: 'stop' }, (k, v) => {
    if (k === 'b') return JSON.parse('{')
    return v
  })
} catch (e: any) {
  console.log(e instanceof Error, e.name)
}

const count = process.argv[2] === 'long' ? 10000 : 2
let last = ''
for (let i = 0; i < count; i++) {
  const s = JSON.stringify({ i, tags: ['a', 'b'], ok: true })
  const back = JSON.parse(s)
  last = `${back.i}:${back.tags[1]}`
  try {
    JSON.parse('{')
  } catch (e: any) {
    if (e.name !== 'SyntaxError') last = 'wrong'
  }
}
console.log(last)

if (process.argv[2] === 'reviver') JSON.parse('1', () => 1)
if (process.argv[2] === 'badinput') JSON.parse({} as any)
if (process.argv[2] === 'uncaught') JSON.parse('{bad}')
