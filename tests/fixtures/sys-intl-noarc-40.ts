import util from 'node:util'

function mkErr() {
  return new RangeError('noarc-range')
}

function runOnce() {
  const e = mkErr()
  const s = e.stack ?? ''
  const cs = util.getCallSites()
  const nf = new Intl.NumberFormat('en-US', { style: 'currency', currency: 'USD' })
  const dtf = new Intl.DateTimeFormat('en-US', {
    timeZone: 'UTC',
    year: 'numeric',
    month: '2-digit',
    day: '2-digit',
  })
  const col = new Intl.Collator('en', { sensitivity: 'base', numeric: true })
  const pr = new Intl.PluralRules('en', { type: 'ordinal' })
  const seg = new Intl.Segmenter('en', { granularity: 'word' })
  const words = [...seg.segment('Go, Jex!')].filter((x: any) => x.isWordLike).map((x: any) => x.segment)
  return [
    Object.keys(e).length,
    s.startsWith('RangeError: noarc-range\n'),
    s.includes('mkErr'),
    Error.stackTraceLimit,
    cs[0].functionName,
    'e\u0301'.normalize('NFC').length,
    '\u00e9'.normalize('NFD').length,
    '\uFB01'.normalize('NFKC'),
    'a2'.localeCompare('a10', 'en', { numeric: true }),
    JSON.stringify(Intl.getCanonicalLocales(['en-us', 'ZH-hans-cn'])),
    Intl.supportedValuesOf('currency').includes('USD'),
    nf.format(1234.5),
    (42000).toLocaleString('en-US'),
    dtf.format(new Date(Date.UTC(2025, 0, 15))),
    col.compare('e', 'É'),
    col.compare('item2', 'item10'),
    pr.select(1),
    pr.select(2),
    pr.select(3),
    words.join(','),
  ].join('|')
}

const rounds = process.argv[2] === 'long' ? 4 : 1
let out = ''
for (let i = 0; i < rounds; i++) out = runOnce()
console.log(out)
