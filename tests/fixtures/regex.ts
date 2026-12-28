// Comprehensive RegExp and String regex differential test (ARC and --no-arc).
const mode = process.argv[2]
if (mode === 'unbound') {
  const r: any = /a/
  console.log(r.test)
}
if (mode === 'stateful') {
  console.log(/a/g.test('a'))
}
if (mode === 'flag-d') {
  console.log(new RegExp('a', 'd').flags)
}
if (mode === 'lookbehind') {
  console.log(new RegExp('(?<=a)b').test('ab'))
}
if (mode === 'uncaught') {
  console.log(new RegExp('[').source)
}

function catchName(fn: () => any): string {
  try {
    fn()
    return 'ok'
  } catch (e: any) {
    return e.name
  }
}

// Identity, constructors, metadata, JSON and Object.* integration.
const base = /foo\/bar/ig
const sameRef = RegExp(base)
const cloned = new RegExp(base)
const reflagged = new RegExp(base, 'ms')
const emptyRe = new RegExp()
const { source, flags, global: isG, ignoreCase: isI } = base
console.log(
  typeof RegExp,
  typeof base,
  base instanceof RegExp,
  sameRef === base,
  cloned === base,
  cloned.toString(),
  String(base),
  reflagged.toString(),
  emptyRe.source,
  emptyRe.toString(),
  source,
  flags,
  isG,
  isI,
  base.multiline,
  base.dotAll,
  base.unicode,
  base.sticky,
  base.lastIndex,
)
console.log(
  JSON.stringify(Object.keys(base)),
  Object.hasOwn(base, 'lastIndex'),
  Object.hasOwn(base, 'source'),
  JSON.stringify({ r: base }),
)

// Core pattern syntax: anchors, boundaries, classes, escapes, dotAll, ignoreCase, multiline.
console.log(
  /a.b/.test('a\nb'),
  /a.b/s.test('a\nb'),
  /^bar$/m.test('foo\nbar\nbaz'),
  /^bar$/.test('foo\nbar\nbaz'),
  /\bcat\b/i.test('my CAT!'),
  /\Bcat\B/.test('scatter'),
  /\Bcat\B/.test('cat'),
  /^[a-z0-9_]+$/.test('Abc_123'),
  /^[a-z0-9_]+$/i.test('Abc_123'),
  /^[^0-9]+$/.test('abc!'),
  /^[\d-]+$/.test('12-34'),
  /[]/.test('a'),
  /[^]/.test('\n'),
  /\x41\u0042/.test('AB'),
  /\u{1F60A}+/u.test('😊😊'),
  JSON.stringify('a😊b'.match(/./gu)),
  JSON.stringify('a😊b'.match(/[^a]/gu)),
  /{x}/.test('{x}'),
)

// Alternation, captures, capture reset on repeat, backreferences, lookaheads, greedy/lazy & zero-width.
const m1 = /(foo|foobar)/.exec('foobar')!
const { index: m1Idx, input: m1In } = m1
console.log(
  m1[0],
  m1[1],
  m1Idx,
  m1In,
  m1.groups,
  JSON.stringify(Object.keys(m1)),
  Object.hasOwn(m1, 'index'),
  Object.hasOwn(m1, 'input'),
  Object.hasOwn(m1, 'groups'),
  JSON.stringify(m1),
)
const mReset = /(?:(a)|b)+/.exec('ab')!
console.log(mReset[0], mReset[1])
const mBack = /(\w+)\s+\1/i.exec('Hello hello world')!
console.log(mBack[0], mBack[1], mBack.index)
const mLook = /(?=(a+))a*b/.exec('aaab')!
const mNegLook = /(?!(a))b/.exec('b')!
console.log(mLook[0], mLook[1], mNegLook[0], mNegLook[1])
console.log(
  /<.+>/.exec('<a><b>')![0],
  /<.+?>/.exec('<a><b>')![0],
  /a{2,4}/.exec('aaaaa')![0],
  /a{2,4}?/.exec('aaaaa')![0],
  /(a*)*/.exec('aaa')![0],
  /(a?)+/.exec('aa')![0],
)

// String.prototype.search / match / matchAll / replace / replaceAll / split.
console.log(
  'hello 42 world'.search(/\d+/),
  'hello'.search(/\d+/),
  'hello 42'.search('\\d+'),
  JSON.stringify('a1b22c333'.match(/\d+/g)),
  JSON.stringify('ab'.match(/a*/g)),
  'xyz'.match(/\d+/g),
  JSON.stringify('aaba'.match(/a/gy)),
)
let allMatches = ''
for (const m of 'k1=10,k2=20'.matchAll(/(\w+)=(\d+)/g)) {
  allMatches += (allMatches ? '|' : '') + `${m[1]}:${m[2]}@${m.index}`
}
const zeroAll = Array.from('ab'.matchAll(/a*/g), (m) => `${m[0]}@${m.index}`)
console.log(allMatches, zeroAll.join('|'), [...'a1b2'.matchAll('\\d')].length)

// Replace & replaceAll with substitution codes and multi-arg / rest callbacks.
console.log(
  '2026-04-01'.replace(/(\d{4})-(\d{2})-(\d{2})/, '$3/$2/$1 ($&) $$'),
  'a1b2c3'.replaceAll(/([a-z])(\d)/g, '$2$1'),
  'abc'.replace(/(b)/, "[$`|$'|$1]"),
  'ab'.replace(/(?:)/g, '-'),
  'ab'.replace(/a*/g, 'X'),
  'abcdefghij'.replace(/(a)(b)(c)(d)(e)(f)(g)(h)(i)(j)/, '$10-$01-$9'),
  'a1b2'.replace(/([a-z])(\d)/g, (full, ch, num, off, src) => `${ch}${Number(num) * 2}@${off}/${src.length}`),
  'x1y2'.replace(/([a-z])(\d)/g, (...args) => `${args.length}:${args[1]}_${args[2]}_${args[3]}`),
  catchName(() =>
    'a1b2'.replace(/\d/g, () => {
      throw new Error('boom')
    }),
  ),
)

// String.prototype.split with RegExp (captures, limits, zero-width, anchors).
console.log(
  JSON.stringify('a, b ,c'.split(/\s*,\s*/)),
  JSON.stringify('a1b2c'.split(/(\d)/)),
  JSON.stringify('a1b2c'.split(/(\d)/, 3)),
  JSON.stringify('ab'.split(/(x)?/)),
  JSON.stringify('abc'.split(/(?:)/)),
  JSON.stringify('abc'.split(/(?=b)/)),
  JSON.stringify('ab'.split(/$/)),
  JSON.stringify('a\nb'.split(/^/m)),
  JSON.stringify('ab'.split(/a*/)),
  JSON.stringify(''.split(/a/)),
  JSON.stringify(''.split(/a?/)),
)

// Catchable SyntaxError / TypeError diagnostics.
console.log(
  catchName(() => new RegExp('[')),
  catchName(() => new RegExp('(')),
  catchName(() => new RegExp('*a')),
  catchName(() => new RegExp('{2}')),
  catchName(() => new RegExp('a{5,2}')),
  catchName(() => new RegExp('[z-a]')),
  catchName(() => new RegExp('(?x)')),
  catchName(() => new RegExp('a', 'x')),
  catchName(() => new RegExp('a', 'gg')),
  catchName(() => 'abc'.matchAll(/a/)),
  catchName(() => 'abc'.replaceAll(/a/, 'x')),
  catchName(() => 'abc'.startsWith(/a/ as any)),
  catchName(() => 'abc'.endsWith(/a/ as any)),
  catchName(() => 'abc'.includes(/a/ as any)),
)

{
  const RegExp = (x: string) => 'shadow:' + x
  console.log(RegExp('ok'))
}

// Memory stress loop for both ARC and --no-arc.
const rounds = mode === 'long' ? 10000 : 20
let acc = 0
for (let i = 0; i < rounds; i++) {
  const s = 'id=' + i + ',v=' + (i % 7)
  const m = /(\w+)=(\d+)/.exec(s)
  if (m) acc += m[2].length
  const r = s.replace(/(\d+)/g, (_all, d) => d)
  acc += r.split(/[,=]/).length
  for (const hit of s.matchAll(/\d+/g)) {
    acc += hit[0].length
    break
  }
}
console.log('stress', acc)
