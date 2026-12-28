import dgram from 'node:dgram'
import dns from 'node:dns/promises'
import util from 'node:util'

function encodeDnsName(name: string): Buffer {
  const parts: Buffer[] = []
  for (const label of name.split('.')) {
    const b = Buffer.from(label, 'utf8')
    parts.push(Buffer.from([b.length]), b)
  }
  parts.push(Buffer.from([0]))
  return Buffer.concat(parts)
}

function buildDnsReply(req: Buffer): Buffer {
  let pos = 12
  while (pos < req.length && req[pos] !== 0) pos += req[pos] + 1
  const qEnd = pos + 5
  const qtype = req.readUInt16BE(pos + 1)
  const question = req.subarray(12, qEnd)
  let rdata: Buffer
  let ansType = qtype
  if (qtype === 16) {
    const s = Buffer.from('v=spf1 ok', 'utf8')
    rdata = Buffer.concat([Buffer.from([s.length]), s])
  } else if (qtype === 15) {
    const p = Buffer.alloc(2)
    p.writeUInt16BE(10, 0)
    rdata = Buffer.concat([p, encodeDnsName('mail.jex.test')])
  } else if (qtype === 33) {
    const h = Buffer.alloc(6)
    h.writeUInt16BE(5, 0)
    h.writeUInt16BE(20, 2)
    h.writeUInt16BE(443, 4)
    rdata = Buffer.concat([h, encodeDnsName('srv.jex.test')])
  } else if (qtype === 5 || qtype === 2 || qtype === 12) {
    rdata = encodeDnsName(
      qtype === 5 ? 'alias.jex.test' : qtype === 2 ? 'ns1.jex.test' : 'host.jex.test',
    )
  } else if (qtype === 6) {
    const nums = Buffer.alloc(20)
    nums.writeUInt32BE(20250101, 0)
    nums.writeUInt32BE(3600, 4)
    nums.writeUInt32BE(600, 8)
    nums.writeUInt32BE(86400, 12)
    nums.writeUInt32BE(300, 16)
    rdata = Buffer.concat([encodeDnsName('ns1.jex.test'), encodeDnsName('admin.jex.test'), nums])
  } else if (qtype === 257) {
    const tag = Buffer.from('issue', 'utf8')
    const val = Buffer.from('ca.jex.test', 'utf8')
    rdata = Buffer.concat([Buffer.from([0, tag.length]), tag, val])
  } else {
    ansType = 1
    rdata = Buffer.from([127, 0, 0, 9])
  }
  const hdr = Buffer.alloc(12)
  req.copy(hdr, 0, 0, 2)
  hdr.writeUInt16BE(0x8180, 2)
  hdr.writeUInt16BE(1, 4)
  hdr.writeUInt16BE(1, 6)
  const rr = Buffer.alloc(12)
  rr.writeUInt16BE(0xc00c, 0)
  rr.writeUInt16BE(ansType, 2)
  rr.writeUInt16BE(1, 4)
  rr.writeUInt32BE(60, 6)
  rr.writeUInt16BE(rdata.length, 10)
  return Buffer.concat([hdr, question, rr, rdata])
}

function innerBoom() {
  return new Error('trace-me')
}

function outerBoom() {
  return innerBoom()
}

async function main() {
  // 1. Error.prototype.stack, Error.captureStackTrace, Error.stackTraceLimit, util.getCallSites
  const err = outerBoom()
  const stackStr = err.stack ?? ''
  const custom: any = { name: 'CustomErr', message: 'cap' }
  Error.captureStackTrace(custom)
  const prevLim = Error.stackTraceLimit
  Error.stackTraceLimit = 2
  const limErr = outerBoom()
  Error.stackTraceLimit = prevLim
  const sites = util.getCallSites()
  console.log(
    'stack:',
    Object.keys(err).length,
    stackStr.startsWith('Error: trace-me\n'),
    stackStr.includes('innerBoom'),
    stackStr.includes('outerBoom'),
    custom.stack.startsWith('CustomErr: cap\n'),
    prevLim,
    (limErr.stack ?? '').split('\n').length,
    Array.isArray(sites) && sites.length > 0,
  )

  // 2. String.normalize, localeCompare & Intl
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
  const segs = [...seg.segment('Hi, JS!')]
  console.log(
    'intl:',
    'e\u0301'.normalize('NFC').length,
    '\u00e9'.normalize('NFD').length,
    '\uFB01'.normalize('NFKC'),
    'a2'.localeCompare('a10', 'en', { numeric: true }),
    JSON.stringify(Intl.getCanonicalLocales(['en-us', 'ZH-hans-cn', 'en-US'])),
    Intl.supportedValuesOf('currency').includes('USD'),
    nf instanceof Intl.NumberFormat,
    nf.format(1234.5),
    dtf.format(new Date(Date.UTC(2025, 0, 15))),
    col.compare('e', 'É'),
    col.compare('file2', 'file10'),
    pr.select(2),
    pr.select(3),
    segs.filter((s: any) => s.isWordLike).map((s: any) => s.segment).join(','),
  )

  // 3. Full node:dns record resolution against local mock UDP DNS server
  const sock = dgram.createSocket('udp4')
  sock.on('message', (msg: Buffer, rinfo: any) => {
    sock.send(buildDnsReply(msg), rinfo.port, rinfo.address)
  })
  await new Promise<void>((res) => sock.bind(0, '127.0.0.1', res))
  try {
    const port = sock.address().port
    const resolver = new dns.Resolver()
    resolver.setServers([`127.0.0.1:${port}`])
    const txt = await resolver.resolveTxt('demo.jex.test')
    const mx = await resolver.resolveMx('demo.jex.test')
    const srv = await resolver.resolveSrv('demo.jex.test')
    const cname = await resolver.resolveCname('demo.jex.test')
    const ns = await resolver.resolveNs('demo.jex.test')
    const ptr = await resolver.resolvePtr('demo.jex.test')
    const soa = await resolver.resolveSoa('demo.jex.test')
    const caa = await resolver.resolveCaa('demo.jex.test')
    const anyRec = await resolver.resolveAny('demo.jex.test')
    const rev = await resolver.reverse('127.0.0.9')
    console.log(
      'dns:',
      txt[0][0],
      mx[0].exchange,
      mx[0].priority,
      srv[0].name,
      srv[0].port,
      cname[0],
      ns[0],
      ptr[0],
      soa.nsname,
      soa.serial,
      (caa[0] as any).issue,
      (anyRec[0] as any).type,
      rev[0],
    )
  } finally {
    sock.close()
  }
}

await main()
