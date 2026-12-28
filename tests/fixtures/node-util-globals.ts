// Read-only node:assert, node:util, node:querystring, Event, AbortSignal.abort and Web globals (ARC & --no-arc).
import assert, { strict as strictAssert } from 'node:assert'
import assertStrict from 'node:assert/strict'
import qs, { escape as qsEscape, parse as qsParse, stringify as qsStringify } from 'node:querystring'
import util, {
  TextDecoder as UtilDecoder,
  TextEncoder as UtilEncoder,
  format,
  inspect,
  isDeepStrictEqual,
  stripVTControlCharacters,
  types,
} from 'node:util'

const mode = process.argv[2]

function catchMeta(fn: () => any): string {
  try {
    fn()
    return 'ok'
  } catch (e: any) {
    return `${e.name}:${e.code ?? ''}:${e.operator ?? ''}`
  }
}

// 1. node:assert & node:assert/strict.
assert(true)
assert.ok(1)
assert.equal(1, '1' as any)
assert.notEqual(1, 2)
assert.strictEqual(42, 42)
assert.notStrictEqual(1, '1' as any)
assert.deepEqual({ a: 1, b: [2, 3] }, { a: '1', b: ['2', 3] } as any)
assert.deepStrictEqual({ a: [1, NaN], d: new Date(0), r: /ab/gi }, { a: [1, NaN], d: new Date(0), r: /ab/gi })
assert.notDeepStrictEqual(new Uint8Array([1, 2]), Buffer.from([1, 2]))
assert.throws(() => {
  throw new Error('boom 42')
}, /boom \d+/)
assert.doesNotThrow(() => 123)
assert.match('hello jex', /jex$/)
assert.doesNotMatch('hello jex', /^zig/)
assert.ifError(null)
assert.ifError(undefined)
assertStrict.strictEqual(1, 1)
strictAssert(true)

console.log(
  'assert',
  catchMeta(() => assert(false, 'nope')),
  catchMeta(() => assert.strictEqual(1, 2)),
  catchMeta(() => assertStrict.equal(1, '1' as any)),
  catchMeta(() => assert.deepStrictEqual({ a: 1 }, { a: 2 })),
  catchMeta(() => assert.deepStrictEqual(0, -0)),
  catchMeta(() => assert.throws(() => 1)),
  catchMeta(() => assert.doesNotThrow(() => { throw new Error('x') })),
  catchMeta(() => assert.match('abc', /xyz/)),
  catchMeta(() => assert.fail('forced')),
  catchMeta(() => assert.ifError(new Error('bad'))),
)

// 2. node:util (format, inspect, isDeepStrictEqual, stripVT, types, TextEncoder/TextDecoder).
const m1 = new Map([['a', { x: 1 }]])
const m2 = new Map([['a', { x: 1 }]])
const s1 = new Set([1, 2])
const s2 = new Set([2, 1])
const uEnc = new UtilEncoder()
const uDec = new UtilDecoder()

console.log(
  'util',
  format('hi %s %d %i %f %j %%', 'jex', 3.5, '42px', 1.25, { ok: true }, 'tail'),
  util.format(1, 2, 3),
  inspect('abc'),
  inspect(123),
  isDeepStrictEqual(m1, m2),
  isDeepStrictEqual(s1, s2),
  isDeepStrictEqual([1, 2], [1, 3]),
  stripVTControlCharacters('\x1b[1;31merr\x1b[0m \x1b[34mok\x1b[0m'),
  types.isDate(new Date(0)),
  types.isRegExp(/a/),
  types.isMap(m1),
  types.isSet(s1),
  types.isUint8Array(new Uint8Array(2)),
  types.isUint8Array(Buffer.from('a')),
  types.isNativeError(new Error('e')),
  types.isDate('no'),
  uDec.decode(uEnc.encode('util-ok')),
)

// 3. node:querystring.
const parsed = qsParse('a=1&b=hello+world&a=2&c=%E4%B8%96%E7%95%8C')
const parsedCustom = qs.parse('x:10;y:20', ';', ':')
console.log(
  'qs',
  JSON.stringify(parsed),
  JSON.stringify(parsedCustom),
  qsStringify({ a: ['1', '2'], b: 'hi world' }),
  qs.stringify({ x: 1, y: 2 }, ';', ':'),
  qsEscape('a b&c=世界'),
  qs.unescape('a+b%26c%3D%E4%B8%96%E7%95%8C'),
)

// 4. Global URI, Base64, structuredClone, Event, AbortSignal.abort, global crypto.randomUUID.
const uriFull = 'https://example.com/a b?q=世界&x=1#top'
const encFull = encodeURI(uriFull)
const encComp = encodeURIComponent('a/b?c=1&d=世界')
const origObj = { n: 1, s: 'hi', d: new Date(1000), r: /xy/i, b: Buffer.from([1, 2, 3]), arr: [1, 2] }
const cloned = structuredClone(origObj)
const sharedLeaf = { id: 9 }
const dag = structuredClone({ a: sharedLeaf, b: sharedLeaf })
const ev = new Event('click', { bubbles: true, cancelable: true })
const cev = new CustomEvent('data', { detail: { v: 7 }, cancelable: true })
const preAborted = AbortSignal.abort('stopped')
const gUuid = crypto.randomUUID()

console.log(
  'globals',
  encFull,
  decodeURI(encFull) === uriFull,
  encComp,
  decodeURIComponent(encComp),
  decodeURI('a%2Fb'),
  catchMeta(() => decodeURIComponent('%E0%A4%A')),
  catchMeta(() => decodeURI('%ZZ')),
  btoa('Hello, Jex!'),
  atob('  SGVsbG8sIEpleCE=\n'),
  atob(btoa('\x00\x7f\xff')).charCodeAt(2),
  catchMeta(() => btoa('世界')),
  catchMeta(() => atob('!invalid!')),
  isDeepStrictEqual(origObj, cloned),
  origObj !== cloned,
  origObj.arr !== cloned.arr,
  dag.a === dag.b,
  dag.a !== sharedLeaf,
  catchMeta(() => structuredClone(() => 1)),
  ev instanceof Event,
  ev instanceof CustomEvent,
  cev instanceof Event,
  cev instanceof CustomEvent,
  ev.type,
  ev.bubbles,
  ev.cancelable,
  ev.defaultPrevented,
  cev.detail.v,
  preAborted instanceof AbortSignal,
  preAborted.aborted,
  preAborted.reason,
  catchMeta(() => preAborted.throwIfAborted()),
  /^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/.test(gUuid),
)

console.info('info-line', 123)

// Memory stress loop for both ARC and --no-arc.
const rounds = mode === 'long' ? 2000 : 25
let acc = 0
for (let i = 0; i < rounds; i++) {
  const s = encodeURIComponent(`item-${i}-世界`)
  const c = structuredClone({ i, s, b: new Uint8Array([i & 255]) })
  const f = format('%s:%d', decodeURIComponent(c.s), c.i)
  acc += f.length + atob(btoa(`k${i}`)).length
}
console.log('stress', acc)
