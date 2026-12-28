// Native URL, URLSearchParams, TextEncoder/TextDecoder and node:crypto example.
import crypto, { createHmac, hash, randomBytes, randomUUID, timingSafeEqual } from 'node:crypto'
import { URL as NodeURL, pathToFileURL, fileURLToPath } from 'node:url'
import path from 'node:path'

const tag = process.argv[2] ?? 'jex'
const endpoint = new NodeURL('/api/v1/items?page=1&sort=desc#top', 'https://example.com:8443')
endpoint.searchParams.append('tag', tag)
endpoint.searchParams.set('page', '2')
endpoint.searchParams.sort()

const enc = new TextEncoder()
const dec = new TextDecoder('utf-8', { fatal: true })
const payload = enc.encode(`${endpoint.pathname}${endpoint.search}`)
const digest = hash('sha256', payload, 'hex')
const mac = createHmac('sha256', 'secret-key').update(payload).digest('hex')
const mac2 = crypto.createHmac('sha256', 'secret-key').update(dec.decode(payload)).digest()
const verified = timingSafeEqual(Buffer.from(mac, 'hex'), mac2)
const uuidOk = /^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/.test(
  randomUUID(),
)
const randLen = randomBytes(16).length
const localPath = path.resolve('examples', 'url-crypto.ts')
const roundtrip = fileURLToPath(pathToFileURL(localPath)) === localPath

console.log(
  'url',
  endpoint.origin,
  endpoint.href,
  digest.slice(0, 16),
  mac.slice(0, 16),
  verified,
  uuidOk,
  randLen,
  roundtrip,
)
