import dgram from 'node:dgram'
import dns from 'node:dns'
import dnsp from 'node:dns/promises'
import util from 'node:util'

function encName(name: string): Buffer {
  const parts: Buffer[] = []
  for (const label of name.split('.')) {
    const b = Buffer.from(label, 'utf8')
    parts.push(Buffer.from([b.length]), b)
  }
  parts.push(Buffer.from([0]))
  return Buffer.concat(parts)
}

function makeReply(req: Buffer): Buffer {
  let pos = 12
  while (pos < req.length && req[pos] !== 0) pos += req[pos] + 1
  const qEnd = pos + 5
  const qtype = req.readUInt16BE(pos + 1)
  const question = req.subarray(12, qEnd)
  let rdata: Buffer
  let ansType = qtype
  if (qtype === 16) {
    const a = Buffer.from('part1', 'utf8')
    const b = Buffer.from('part2', 'utf8')
    rdata = Buffer.concat([Buffer.from([a.length]), a, Buffer.from([b.length]), b])
  } else if (qtype === 15) {
    const p = Buffer.alloc(2)
    p.writeUInt16BE(20, 0)
    rdata = Buffer.concat([p, encName('mx.example.test')])
  } else if (qtype === 33) {
    const h = Buffer.alloc(6)
    h.writeUInt16BE(1, 0)
    h.writeUInt16BE(10, 2)
    h.writeUInt16BE(8443, 4)
    rdata = Buffer.concat([h, encName('api.example.test')])
  } else if (qtype === 5 || qtype === 2 || qtype === 12) {
    rdata = encName(qtype === 5 ? 'c.ex.test' : qtype === 2 ? 'ns.ex.test' : 'rev.ex.test')
  } else if (qtype === 6) {
    const nums = Buffer.alloc(20)
    nums.writeUInt32BE(42, 0)
    nums.writeUInt32BE(1200, 4)
    nums.writeUInt32BE(300, 8)
    nums.writeUInt32BE(36000, 12)
    nums.writeUInt32BE(60, 16)
    rdata = Buffer.concat([encName('mname.ex.test'), encName('rname.ex.test'), nums])
  } else if (qtype === 257) {
    const t = Buffer.from('issue', 'utf8')
    const v = Buffer.from('le.org', 'utf8')
    rdata = Buffer.concat([Buffer.from([128, t.length]), t, v])
  } else {
    ansType = 1
    rdata = Buffer.from([10, 0, 0, 5])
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
  rr.writeUInt32BE(90, 6)
  rr.writeUInt16BE(rdata.length, 10)
  return Buffer.concat([hdr, question, rr, rdata])
}

function levelB() {
  return new TypeError('deep-err')
}

function levelA() {
  return levelB()
}

function testErrorStack() {
  const e = levelA()
  const s = e.stack ?? ''
  const o: any = {}
  Error.captureStackTrace(o)
  const saved = Error.stackTraceLimit
  Error.stackTraceLimit = 1
  const shortE = levelA()
  Error.stackTraceLimit = saved
  const cs = util.getCallSites()
  return [
    Object.keys(e).length,
    s.startsWith('TypeError: deep-err\n'),
    s.includes('levelB'),
    s.includes('levelA'),
    o.stack.startsWith('Error\n'),
    (shortE.stack ?? '').split('\n').length,
    cs[0].functionName,
  ].join('|')
}

function testIntlBasic() {
  const nf = new Intl.NumberFormat('en-US', { style: 'percent', minimumFractionDigits: 1 })
  const dtf = new Intl.DateTimeFormat('en-US', {
    timeZone: 'UTC',
    year: 'numeric',
    month: '2-digit',
    day: '2-digit',
  })
  const col = new Intl.Collator('en', { sensitivity: 'base', numeric: true })
  const pr = new Intl.PluralRules('en')
  const pro = new Intl.PluralRules('en', { type: 'ordinal' })
  return [
    'e\u0301'.normalize('NFC').length,
    '\u00e9'.normalize('NFD').length,
    '\uFB01'.normalize('NFKC'),
    '\uFB01'.normalize('NFKD'),
    'a2'.localeCompare('a10', 'en', { numeric: true }),
    JSON.stringify(Intl.getCanonicalLocales(['en-us', 'ZH-hans-cn', 'en-US'])),
    Intl.supportedValuesOf('calendar').includes('gregory'),
    nf instanceof Intl.NumberFormat,
    nf.format(0.256),
    (1234.5).toLocaleString('en-US'),
    dtf instanceof Intl.DateTimeFormat,
    dtf.format(new Date(Date.UTC(2025, 0, 15))),
    col instanceof Intl.Collator,
    col.compare('e', 'É'),
    col.compare('a2', 'a10'),
    pr instanceof Intl.PluralRules,
    pr.select(1),
    pr.select(2),
    pro.select(2),
    pro.select(3),
  ].join('|')
}

function testIntlSeg() {
  const seg = new Intl.Segmenter('en', { granularity: 'word' })
  const segObj = seg.segment('Hi, JS!')
  const parts: string[] = []
  for (const item of segObj) {
    if (item.isWordLike) parts.push(`${item.segment}@${item.index}`)
  }
  const c: any = segObj.containing(4)
  return [seg instanceof Intl.Segmenter, parts.join(','), c.segment, c.index, c.isWordLike].join(
    '|',
  )
}

async function testDnsPromises(port: number) {
  const r = new dnsp.Resolver()
  r.setServers([`127.0.0.1:${port}`])
  const p1 = (await r.resolveTxt('a.test'))[0].join('+')
  const mx = (await r.resolveMx('a.test'))[0]
  const p2 = `${mx.exchange}:${mx.priority}`
  const srv = (await r.resolveSrv('a.test'))[0]
  const p3 = `${srv.name}:${srv.port}:${srv.weight}`
  const p4 = (await r.resolveCname('a.test'))[0]
  const p5 = (await r.resolveNs('a.test'))[0]
  const p6 = (await r.resolvePtr('a.test'))[0]
  const soa = await r.resolveSoa('a.test')
  const p7 = `${soa.nsname}:${soa.serial}:${soa.minttl}`
  const caa: any = (await r.resolveCaa('a.test'))[0]
  const p8 = `${caa.critical}:${caa.issue}`
  const anyR: any = (await r.resolveAny('a.test'))[0]
  const p9 = `${anyR.type}:${anyR.address}`
  const p10 = (await r.reverse('10.0.0.5'))[0]
  const dynMx: any = await r.resolve('a.test', 'MX')
  return [p1, p2, p3, p4, p5, p6, p7, p8, p9, p10, dynMx[0].exchange].join('|')
}

async function testDnsCallback(port: number) {
  const cbRes = new dns.Resolver()
  cbRes.setServers([`127.0.0.1:${port}`])
  const cbTxt = await new Promise<string[][]>((res, rej) =>
    cbRes.resolveTxt('a.test', (e: any, v: any) => (e ? rej(e) : res(v))),
  )
  return cbTxt[0].join('+')
}

async function testDnsRecords() {
  const sock = dgram.createSocket('udp4')
  sock.on('message', (msg: Buffer, rinfo: any) => {
    sock.send(makeReply(msg), rinfo.port, rinfo.address)
  })
  await new Promise<void>((res) => sock.bind(0, '127.0.0.1', res))
  try {
    const port = sock.address().port
    const a = await testDnsPromises(port)
    const b = await testDnsCallback(port)
    return `${a}|${b}`
  } finally {
    sock.close()
  }
}

async function runOnce() {
  const s1 = testErrorStack()
  const s2 = testIntlBasic()
  const s3 = testIntlSeg()
  const s4 = await testDnsRecords()
  return `${s1}\n${s2}\n${s3}\n${s4}`
}

const rounds = process.argv[2] === 'long' ? 4 : 1
let out = ''
for (let i = 0; i < rounds; i++) out = await runOnce()
console.log(out)
