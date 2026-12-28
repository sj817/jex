import assert from 'node:assert/strict'
import dns from 'node:dns'
import { BlockList, SocketAddress } from 'node:net'

const u = new URL('https://mañana.example:443/p')
const nowStr = Date()
const d = new Date(Date.UTC(2024, 0, 15, 12, 30, 0))
assert.partialDeepStrictEqual({ a: 1, b: [10, 20, 30], extra: 9 }, { a: 1, b: [10, 30] })

const bl = new BlockList()
const sa = new SocketAddress({ address: '::1', family: 'ipv6', port: 443 })
const parsed = SocketAddress.parse('127.0.0.1:8080')

const initServersOk = Array.isArray(dns.getServers()) && dns.getServers().length > 0
dns.setServers(['1.1.1.1', '[::1]:5353'])
const customServers = dns.getServers().join(',')

console.log(
  'NOARC30:',
  u.hostname,
  u.href,
  typeof nowStr === 'string' && nowStr.includes('GMT'),
  d.toDateString(),
  d.toTimeString().slice(0, 17),
  BlockList.isBlockList(bl),
  bl.rules.length,
  bl.check('127.0.0.1'),
  sa.address,
  sa.family,
  sa.port,
  parsed?.address,
  parsed?.port,
  initServersOk,
  customServers,
)
