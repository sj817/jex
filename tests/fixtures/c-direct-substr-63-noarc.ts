function d0(): number {
  return 2
}
function d1(a: number): number {
  return a + 3
}
function d2(a: number, b: string): string {
  return `${a}/${b}`
}
function d3(a: string, b: number, c: string): string {
  return `${a}-${b}-${c}`
}
function d4(a: number, b: number, c: number, d: number): number {
  return a + b * 2 + c * 3 + d * 4
}
function d5(a: number, b: number, c: number, d: number, e: string): string {
  return `${a + b + c + d}:${e}`
}
function d6(a: number, b: number, c: number, d: number, e: number, f: string): string {
  return `${a + b + c + d + e}:${f}`
}

function makePair(tag: string): { tag: string } {
  return { tag }
}

function bomb(): { tag: string } {
  throw new Error('noarcBoom63')
}

function combinePairs(a: { tag: string }, b: { tag: string }): string {
  return `${a.tag}:${b.tag}`
}

function sliceCat(i: number): string {
  const s = `head-${i}-body-${'q'.repeat(20)}-tail`
  return s.slice(5, 13)
}

function sliceHuge(): string {
  const big = `${'m'.repeat(8500)}TINY63${'n'.repeat(200)}`
  return big.slice(8500, 8506)
}

const rounds = process.argv[2] === 'long' ? 400 : 4
let last = ''

for (let i = 0; i < rounds; i++) {
  const omit = d3 as unknown as (a: string) => string
  const extra = d2 as unknown as (a: number, b: string, c: number) => string
  const ref: (a: number, b: number, c: number, d: number) => number = d4

  let msg = ''
  try {
    combinePairs(makePair('X'), bomb())
  } catch (e: unknown) {
    msg = (e as Error).message
  }

  const utf = ' \t你好,World,世界\n '.trim()
  const utfChars = 'a中b'.split('')
  const emojiSplit = 'a😀b'.split('😀')

  last = [
    d0(),
    d1(i),
    d2(i, 'v'),
    omit('o'),
    extra(2, 'w', 7),
    ref(1, 2, 3, 4),
    d5(1, 2, 3, 4, 'e'),
    d6(1, 2, 3, 4, 5, 'f'),
    msg,
    'lit-slice-63'.slice(4, 9),
    sliceCat(i),
    sliceHuge(),
    utf.startsWith('你好'),
    utf.endsWith('世界'),
    utf.includes('World'),
    utf.split(',').join(';'),
    utfChars.length,
    emojiSplit.join(':'),
  ].join('|')
}

if (process.argv[2] === 'surrogate') console.log('a😀b'.split('').length)
console.log(last)
