// Read-only Headers, Request, Response and node:http constants test (ARC & --no-arc).
import http, { METHODS, STATUS_CODES } from 'node:http'

const mode = process.argv[2]

function catchName(fn: () => any): string {
  try {
    fn()
    return 'ok'
  } catch (e: any) {
    return e.name
  }
}

// 1. Headers construction, normalization, sorting, combining and Set-Cookie preservation.
const h1 = new Headers([
  ['X-B', ' 2 '],
  ['x-a', 'first'],
  ['X-A', 'second'],
  ['Set-Cookie', 'a=1'],
  ['set-cookie', 'b=2'],
])
const h2 = new Headers({ 'Content-Type': 'application/json', Accept: 'text/plain' })
const h3 = new Headers(h1)

let iterPairs = ''
for (const [k, v] of h1) iterPairs = iterPairs ? `${iterPairs}|${k}=${v}` : `${k}=${v}`
h2.forEach((v, k) => {
  console.log('hdr-cb', k, v)
})

console.log(
  'headers',
  h1 instanceof Headers,
  typeof Headers,
  h1.get('x-a'),
  h1.get('X-B'),
  h1.get('missing'),
  h1.has('x-a'),
  h1.has('missing'),
  h1.getSetCookie().join(';'),
  iterPairs,
  [...h2.keys()].join(','),
  [...h2.values()].join(','),
  Array.from(h3.entries())
    .map(([k, v]) => `${k}:${v}`)
    .join('|'),
  catchName(() => new Headers([['bad header', '1']])),
)

// 2. Request & Response construction, static helpers, cloning and validation.
const req1 = new Request('https://example.com/items?a=1', {
  method: 'post',
  headers: { 'X-Token': 'abc' },
  body: 'payload',
  redirect: 'manual',
})
const req2 = req1.clone()
const req3 = new Request(new URL('https://example.com/get'))

const res1 = new Response('hello world', {
  status: 201,
  statusText: 'Created',
  headers: { 'X-Custom': 'yes' },
})
const res2 = Response.json({ ok: true, n: 7 }, { status: 202 })
const res3 = Response.redirect('https://example.com/new', 301)
const res4 = Response.error()
const res5 = res1.clone()
const { status, ok } = res1

console.log(
  'req-res',
  req1 instanceof Request,
  res1 instanceof Response,
  typeof Request,
  typeof Response,
  typeof fetch,
  req1.url,
  req1.method,
  req1.headers.get('x-token'),
  req1.bodyUsed,
  req1.redirect,
  req2.url === req1.url,
  req3.method,
  res1.status,
  res1.statusText,
  res1.ok,
  res1.type,
  res1.headers.get('content-type'),
  res1.headers.get('x-custom'),
  res1.bodyUsed,
  status,
  ok,
  res2.status,
  res2.headers.get('content-type'),
  res3.status,
  res3.headers.get('location'),
  res4.status,
  res4.ok,
  res4.type,
  res5.status,
  catchName(() => new Request('https://example.com/', { method: 'GET', body: 'x' })),
  catchName(() => new Response('x', { status: 99 })),
  catchName(() => Response.redirect('https://example.com/', 200)),
)

// 3. node:http constants (available in both ARC and --no-arc).
console.log(
  'http-const',
  STATUS_CODES[200],
  http.STATUS_CODES[404],
  STATUS_CODES[500],
  METHODS.includes('GET') && METHODS.includes('POST') && METHODS.includes('DELETE'),
)

if (mode === 'unbound-headers') console.log((h1 as any).get)
if (mode === 'unbound-req') console.log((req1 as any).clone)
if (mode === 'unbound-res') console.log((res1 as any).clone)

// Memory stress loop for both ARC and --no-arc.
const rounds = mode === 'long' ? 5000 : 25
let acc = 0
for (let i = 0; i < rounds; i++) {
  const h = new Headers({ 'x-id': String(i), accept: '*/*' })
  const r = new Response(`body-${i}`, { status: 200, headers: h })
  acc += r.status + (r.headers.get('x-id')?.length ?? 0)
}
console.log('stress', acc)
