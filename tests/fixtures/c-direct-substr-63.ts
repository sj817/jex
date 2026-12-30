function d0(): number {
  return 1
}
function d1(a: number): number {
  return a + 2
}
function d2(a: number, b: string): string {
  return `${a}:${b}`
}
function d3(a: string, b: number, c: string): string {
  return `${a}-${b}-${c}`
}
function d4(a: number, b: number, c: number, d: number): number {
  return a + b + c + d
}
function d5(a: number, b: number, c: number, d: number, e: string): string {
  return `${a + b + c + d}:${e}`
}
function d6(a: number, b: number, c: number, d: number, e: number, f: string): string {
  return `${a + b + c + d + e}:${f}`
}

function box(t: string): { t: string } {
  return { t }
}

function failArg(): { t: string } {
  throw new Error('argErr63')
}

function joinBox(a: { t: string }, b: { t: string }, c: { t: string }): string {
  return `${a.t}${b.t}${c.t}`
}

function makeConcat(i: number): string {
  const s = `pre-${i}-mid-${'z'.repeat(24)}-post`
  return s.slice(4, 14)
}

function makeBigTiny(): string {
  const huge = `${'a'.repeat(8500)}HIT63${'b'.repeat(200)}`
  return huge.slice(8500, 8505)
}

const rounds = process.argv[2] === 'long' ? 400 : 4
let last = ''

for (let i = 0; i < rounds; i++) {
  const omit = d3 as unknown as (a: string) => string
  const extra = d2 as unknown as (a: number, b: string, c: number) => string
  const ref: (a: number, b: number, c: number, d: number) => number = d4

  let errMsg = ''
  try {
    joinBox(box('A'), failArg(), box('B'))
  } catch (e: unknown) {
    errMsg = (e as Error).message
  }

  const litSub = 'hello-world-63'.slice(6, 11)
  const catSub = makeConcat(i)
  const bufSub = Buffer.from(`k:${i}:payload`, 'utf8').toString('utf8').slice(2)
  const bigSub = makeBigTiny()
  const utf = '  你好,Jex  '.trim()
  const utfChars = 'x中y'.split('')
  const emojiSplit = 'x😀y'.split('😀')

  last = [
    d0(),
    d1(i),
    d2(i, 's'),
    omit('p'),
    extra(1, 'q', 99),
    ref(1, 2, 3, 4),
    d5(1, 2, 3, 4, 'k'),
    d6(1, 2, 3, 4, 5, 'm'),
    errMsg,
    litSub,
    catSub,
    bufSub,
    bigSub,
    utf.startsWith('你好'),
    utf.endsWith('Jex'),
    utf.includes(','),
    utf.split(',').join('/'),
    utfChars.length,
    emojiSplit.join(':'),
  ].join('|')
}

if (process.argv[2] === 'surrogate') console.log('x😀y'.split('').length)
await Promise.resolve()
console.log(last)
