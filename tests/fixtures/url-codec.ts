// Comprehensive URL, URLSearchParams, TextEncoder/TextDecoder and stateless node:crypto test (ARC & --no-arc).
import crypto, {
  getHashes,
  hash,
  pbkdf2Sync,
  randomBytes,
  randomInt,
  randomUUID,
  timingSafeEqual,
} from 'node:crypto'
import path from 'node:path'
import urlMod, {
  URL as ImportedURL,
  URLSearchParams as ImportedParams,
  fileURLToPath,
  pathToFileURL,
} from 'node:url'

const mode = process.argv[2]

function catchInfo(fn: () => any): string {
  try {
    fn()
    return 'ok'
  } catch (e: any) {
    return `${e.name}:${e.code ?? ''}`
  }
}

// 1. URL parsing, relative resolution, properties, JSON/String integration, static parse/canParse.
const u1 = new URL('https://user:p%40ss@Example.COM:443/a/b/../c/./d?x=1&y=two+words#sec')
const u2 = new ImportedURL('../next?k=v', u1)
const u3 = new urlMod.URL('http://127.0.0.1:8080/path with space/世界?q=你好#frag')
const u4 = new URL('custom:opaque/path?a=1#b')
const u5 = URL.parse('/rel', 'https://api.example.com/v1/')
const u6 = URL.parse('not a valid url')
const { protocol, hostname, port, pathname } = u3

console.log(
  'url',
  u1 instanceof URL,
  u1 instanceof ImportedURL,
  u2 instanceof urlMod.URL,
  typeof URL,
  typeof ImportedURL,
  typeof urlMod.URL,
  u1.href,
  u1.origin,
  u1.protocol,
  u1.username,
  u1.password,
  u1.host,
  u1.hostname,
  u1.port,
  u1.pathname,
  u1.search,
  u1.hash,
  u1.toString() === u1.href,
  u1.toJSON() === u1.href,
  String(u1) === u1.href,
  JSON.stringify({ u: u1 }),
  u2.href,
  u3.href,
  protocol,
  hostname,
  port,
  pathname,
  u4.origin,
  u4.protocol,
  u4.pathname,
  u4.search,
  u4.hash,
  URL.canParse('https://a.com'),
  URL.canParse('/rel', 'https://a.com'),
  URL.canParse('://bad'),
  u5?.href,
  u6,
  catchInfo(() => new URL('not-a-url')),
  catchInfo(() => new URL('https://example.com:99999/')),
)

// 2. node:url fileURLToPath / pathToFileURL round-trip.
const abs = path.resolve('tests', 'fixtures', 'url-codec.ts')
const furl = pathToFileURL(abs)
const back = fileURLToPath(furl)
const backStr = fileURLToPath(furl.href)
console.log(
  'fileurl',
  furl instanceof URL,
  furl.protocol,
  furl.origin,
  back === abs,
  backStr === abs,
  catchInfo(() => fileURLToPath('https://example.com/a')),
)

// 3. URLSearchParams construction (string, pairs, object, clone), read APIs, iteration.
const sp1 = new URLSearchParams('?a=1&b=hello+world&a=2&empty=&flag')
const sp2 = new ImportedParams([
  ['k', '1'],
  ['k', '2'],
  ['m', 'a b&c=d'],
])
const sp3 = new URLSearchParams({ z: 'last', a: 'first' })
const sp4 = new URLSearchParams(sp2)
const spFromUrl = u1.searchParams
let pairs = ''
for (const [k, v] of sp1) pairs = pairs ? `${pairs}|${k}=${v}` : `${k}=${v}`
sp2.forEach((v, k) => {
  console.log('sp-cb', k, v)
})

console.log(
  'sp',
  sp1 instanceof URLSearchParams,
  sp2 instanceof ImportedParams,
  sp1.size,
  sp1.get('a'),
  sp1.get('missing'),
  sp1.getAll('a').join(','),
  sp1.has('a'),
  sp1.has('a', '2'),
  sp1.has('a', '9'),
  sp1.has('missing'),
  sp1.toString(),
  String(sp1) === sp1.toString(),
  sp2.toString(),
  sp3.toString(),
  sp4.toString(),
  spFromUrl.get('y'),
  pairs,
  [...sp2.keys()].join(','),
  [...sp2.values()].join(','),
  Array.from(sp3.entries())
    .map(([k, v]) => `${k}=${v}`)
    .join(','),
  JSON.stringify(Object.fromEntries(sp3)),
  catchInfo(() => new URLSearchParams([['only-one']] as any)),
)

// 4. TextEncoder & TextDecoder (UTF-8, BOM, fatal, replacement, windows-1252).
const te = new TextEncoder()
const td = new TextDecoder()
const tdKeepBom = new TextDecoder('utf-8', { ignoreBOM: true })
const tdFatal = new TextDecoder('utf-8', { fatal: true })
const tdLatin = new TextDecoder('windows-1252')
const encoded = te.encode('Hello 世界 🚀')
const bomBytes = new Uint8Array([0xef, 0xbb, 0xbf, 0x68, 0x69])
const badUtf8 = new Uint8Array([0x41, 0xff, 0xc3, 0x28, 0x42])
const winBytes = new Uint8Array([0x41, 0x80, 0x82, 0xe9, 0xff])

console.log(
  'codec',
  te instanceof TextEncoder,
  te instanceof TextDecoder,
  td instanceof TextDecoder,
  td instanceof TextEncoder,
  typeof TextEncoder,
  typeof TextDecoder,
  te.encoding,
  td.encoding,
  td.fatal,
  td.ignoreBOM,
  tdFatal.fatal,
  tdKeepBom.ignoreBOM,
  tdLatin.encoding,
  encoded instanceof Uint8Array,
  Buffer.isBuffer(encoded),
  encoded.length,
  td.decode(encoded),
  td.decode(bomBytes),
  tdKeepBom.decode(bomBytes).length,
  td.decode(badUtf8),
  tdLatin.decode(winBytes),
  td.decode(),
  te.encode().length,
  catchInfo(() => tdFatal.decode(badUtf8)),
  catchInfo(() => new TextDecoder('utf-999-invalid')),
)

// 5. Stateless node:crypto (works in both ARC and --no-arc).
const hSha256 = hash('sha256', 'hello world')
const hSha512 = crypto.hash('sha512', Buffer.from('hello world'), 'base64')
const hMd5 = hash('md5', 'The quick brown fox jumps over the lazy dog', 'hex')
const hSha1 = hash('sha1', 'abc', 'hex')
const hSha3 = hash('sha3-256', 'abc', 'hex')
const hBuf = hash('sha256', 'abc', 'buffer')
const dk = pbkdf2Sync('password', 'salt', 1000, 32, 'sha256')
const eq1 = timingSafeEqual(Buffer.from('abcd'), Buffer.from('abcd'))
const eq2 = timingSafeEqual(Buffer.from('abcd'), Buffer.from('abce'))
const rb = randomBytes(24)
const ri = randomInt(10, 20)
const ri0 = randomInt(5)
const uuid = randomUUID()
const hashes = getHashes()

console.log(
  'crypto',
  hSha256,
  hSha512.slice(0, 24),
  hMd5,
  hSha1,
  hSha3,
  Buffer.isBuffer(hBuf),
  hBuf.length,
  dk.toString('hex'),
  eq1,
  eq2,
  Buffer.isBuffer(rb),
  rb.length,
  ri >= 10 && ri < 20,
  ri0 >= 0 && ri0 < 5,
  /^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/.test(uuid),
  hashes.includes('sha256') && hashes.includes('sha512') && hashes.includes('md5'),
  catchInfo(() => hash('not-a-hash', 'abc')),
  catchInfo(() => timingSafeEqual(Buffer.from('ab'), Buffer.from('abc'))),
  catchInfo(() => randomBytes(-1)),
  catchInfo(() => randomInt(10, 10)),
)

// Unbound method guards.
if (mode === 'unbound-url') console.log((u1 as any).toString)
if (mode === 'unbound-sp') console.log((sp1 as any).get)
if (mode === 'unbound-codec') console.log((te as any).encode)

// Memory stress loop for both ARC and --no-arc.
const rounds = mode === 'long' ? 5000 : 25
let acc = 0
for (let i = 0; i < rounds; i++) {
  const u = new URL(`/item/${i}?k=${i}&v=ok`, 'https://example.com')
  const bytes = te.encode(u.pathname)
  const backText = td.decode(bytes)
  const d = hash('sha256', backText, 'hex')
  acc += u.searchParams.size + d.length + backText.length
}
console.log('stress', acc)
