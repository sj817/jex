// Mutable URL, URLSearchParams, TextEncoder.encodeInto and stateful node:crypto Hash/Hmac (ARC only).
import { createHash, createHmac } from 'node:crypto'

const mode = process.argv[2]

function catchInfo(fn: () => any): string {
  try {
    fn()
    return 'ok'
  } catch (e: any) {
    return `${e.name}:${e.code ?? ''}`
  }
}

// 1. Live URL property setters & two-way URL <-> URLSearchParams synchronization.
const u = new URL('https://example.com:8080/old?b=2&a=1#h1')
const sp = u.searchParams
console.log('same-sp', u.searchParams === sp)
sp.append('c', '3')
sp.set('a', '10')
sp.delete('b', '999')
const afterKeep = u.search
sp.delete('b', '2')
sp.sort()
const afterSync = u.href

u.protocol = 'http:'
u.username = 'alice'
u.password = 's3cr3t'
u.hostname = 'sub.example.org'
u.port = '9090'
u.pathname = '/v2/users'
u.search = '?z=1&m=2'
u.hash = '#done'
const spSizeAfterSearch = sp.size
const spGetAfterSearch = sp.get('m')

const badHrefErr = catchInfo(() => {
  u.href = 'not-a-valid-url'
})

// URLSearchParams outliving its parent URL (no dangling pointer / no cycle).
function orphanParams() {
  const temp = new URL('https://temp.example/p?x=1&y=2')
  return temp.searchParams
}
const orphan = orphanParams()
orphan.append('z', '3')

// UTF-16 code unit sort order on URLSearchParams (supplementary vs BMP > 0xDFFF).
const spSort = new URLSearchParams([
  ['\uFF01', 'fullwidth'],
  ['🚀', 'rocket'],
  ['a', 'ascii'],
])
spSort.sort()

console.log(
  'url-mut',
  afterKeep,
  afterSync,
  u.href,
  spSizeAfterSearch,
  spGetAfterSearch,
  badHrefErr,
  orphan.toString(),
  [...spSort.keys()].join(','),
)

// 2. TextEncoder.encodeInto (partial multi-byte truncation + exact read/written counts).
const te = new TextEncoder()
const dstSmall = new Uint8Array(7)
const r1 = te.encodeInto('hi 世界!', dstSmall)
const dstEmoji = new Uint8Array(6)
const r2 = te.encodeInto('A🚀B', dstEmoji)
const td = new TextDecoder()
console.log(
  'encodeInto',
  r1.read,
  r1.written,
  td.decode(dstSmall.subarray(0, r1.written)),
  r2.read,
  r2.written,
  td.decode(dstEmoji.subarray(0, r2.written)),
  catchInfo(() => te.encodeInto('abc', 'not-bytes' as any)),
)

// 3. Stateful node:crypto createHash / createHmac (chaining, copy, encodings, finalized error).
const h1 = createHash('sha256')
h1.update('hello ')
const h1Copy = h1.copy()
const d1 = h1.update('world').digest('hex')
const d2 = h1Copy.update('jex').digest('base64url')
const finErr = catchInfo(() => h1.update('more'))
const finDigErr = catchInfo(() => h1.digest('hex'))

const hmac1 = createHmac('sha256', 'key')
  .update('The quick brown fox ')
  .update('jumps over the lazy dog')
  .digest('hex')
const hmac2 = createHmac('sha512', Buffer.from('secret'))
  .update(Buffer.from('payload'))
  .digest('base64')
const hmac3 = createHmac('sha1', 'key').update('data').digest()

console.log(
  'crypto-state',
  d1,
  d2,
  finErr,
  finDigErr,
  hmac1,
  hmac2.slice(0, 24),
  Buffer.isBuffer(hmac3),
  hmac3.length,
  catchInfo(() => createHash('unknown-algo')),
  catchInfo(() => createHmac('unknown-algo', 'k')),
)

if (mode === 'unbound-crypto') console.log((createHash('sha256') as any).update)

// Stress loop (ARC zero-leak verification).
const rounds = mode === 'long' ? 5000 : 25
let total = 0
for (let i = 0; i < rounds; i++) {
  const url = new URL('https://example.com/?a=1')
  url.searchParams.set('i', String(i))
  url.pathname = `/p/${i}`
  const dig = createHash('sha256').update(url.href).digest('hex')
  total += dig.length + url.searchParams.size
}
console.log('stress', total)
