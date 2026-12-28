import crypto from 'node:crypto'
import punycode from 'node:punycode'
import tty from 'node:tty'
import { parseArgs } from 'node:util'

function testKdfAndCiphers() {
  const sc1 = crypto.scryptSync('password', 'salt', 16, { N: 1024, r: 8, p: 1 })
  const sc2 = crypto.scryptSync(Buffer.from('password'), Buffer.from('salt'), 16, {
    cost: 1024,
    blockSize: 8,
    parallelization: 1,
  })
  const sc0 = crypto.scryptSync('p', 's', 0, { N: 1024, r: 8, p: 1 })
  console.log('scrypt', Buffer.isBuffer(sc1), sc1.equals(sc2), sc1.toString('hex'), sc0.length)

  const hk256 = crypto.hkdfSync('sha256', 'secret', 'salt', 'info', 32)
  const hk512 = crypto.hkdfSync('sha512', Buffer.from('ikm'), '', 'ctx', 24)
  const hk1 = crypto.hkdfSync('sha1', 'ikm', 'salt', 'info', 20)
  console.log(
    'hkdf',
    hk256 instanceof ArrayBuffer,
    hk256.byteLength,
    Buffer.from(hk256).toString('hex'),
    Buffer.from(hk512).toString('hex').slice(0, 16),
    Buffer.from(hk1).toString('hex').slice(0, 16),
  )

  const ciphers = crypto.getCiphers()
  console.log(
    'ciphers',
    Array.isArray(ciphers),
    ciphers.includes('aes-256-gcm'),
    ciphers.includes('aes-128-cbc'),
    ciphers.includes('aes-256-ctr'),
    ciphers.includes('chacha20-poly1305'),
  )

  let errCodes = ''
  try {
    crypto.hkdfSync('sha256', 'a', 'b', 'c', 255 * 32 + 1)
  } catch (e: any) {
    errCodes += `${e.name}:${e.code}|`
  }
  try {
    crypto.scryptSync('p', 's', 16, { N: 3, r: 8, p: 1 })
  } catch (e: any) {
    errCodes += e.code
  }
  console.log('kdf-err', errCodes)
}

function testParseArgs() {
  const r1 = parseArgs({
    args: ['-ab', '--name=Ada', '--no-color', '-n', '1', '-n2', 'pos1', '--', '-raw', '--lit'],
    options: {
      a: { type: 'boolean', short: 'a' },
      b: { type: 'boolean', short: 'b' },
      name: { type: 'string' },
      color: { type: 'boolean', default: true },
      tag: { type: 'string', default: 'def' },
      num: { type: 'string', short: 'n', multiple: true },
    },
    allowPositionals: true,
    allowNegative: true,
    tokens: true,
  })
  console.log(
    'pa1',
    r1.values.a,
    r1.values.b,
    r1.values.name,
    r1.values.color,
    r1.values.tag,
    (r1.values.num as string[]).join(','),
    r1.positionals.join('|'),
    r1.tokens.length,
  )

  const r2 = parseArgs({
    args: ['--extra=ok', '-z', 'free'],
    strict: false,
  })
  console.log('pa2', r2.values.extra, r2.values.z, r2.positionals.join(','))

  let codes = ''
  try {
    parseArgs({ args: ['--unknown'], options: {} })
  } catch (e: any) {
    codes += `${e.code},`
  }
  try {
    parseArgs({ args: ['pos'], options: {} })
  } catch (e: any) {
    codes += `${e.code},`
  }
  try {
    parseArgs({ args: ['--name'], options: { name: { type: 'string' } } })
  } catch (e: any) {
    codes += `${e.code},`
  }
  try {
    parseArgs({ args: ['--flag=1'], options: { flag: { type: 'boolean' } } })
  } catch (e: any) {
    codes += e.code
  }
  console.log('pa-err', codes)
}

function testPunycodeTtyProcess() {
  console.log(
    'puny',
    typeof punycode.version,
    punycode.encode('mañana'),
    punycode.decode('maana-pta'),
    punycode.toASCII('mañana.com'),
    punycode.toUnicode('xn--maana-pta.com'),
    punycode.toASCII('user@bücher.example'),
    punycode.toUnicode('user@xn--bcher-kva.example'),
  )
  const cps = punycode.ucs2.decode('A😀中')
  console.log('ucs2', cps.join(','), punycode.ucs2.encode(cps))
  try {
    punycode.ucs2.encode([0x110000])
    console.log('missed-puny-err')
  } catch (e: any) {
    console.log('puny-err', e.name)
  }

  console.log('tty', typeof tty.isatty(0), tty.isatty(99), tty.isatty(-1))

  const t0 = process.hrtime()
  const dt = process.hrtime(t0)
  const mem = process.memoryUsage()
  console.log(
    'proc',
    process.uptime() >= 0,
    Array.isArray(t0),
    t0.length === 2,
    dt[0] >= 0,
    dt[1] >= 0 && dt[1] < 1000000000,
    mem.rss > 0,
    mem.heapTotal > 0,
    mem.heapUsed >= 0,
    process.version.startsWith('v'),
    typeof process.versions.node === 'string',
    process.execPath.length > 0,
    typeof process.title === 'string',
  )
}

if (process.argv[2] === 'long') {
  let acc = 0
  for (let i = 0; i < 300; i++) {
    const ab = crypto.hkdfSync('sha256', 'secret', 'salt', `i${i}`, 16)
    const pa = parseArgs({
      args: ['--k', `v${i}`, '-f'],
      options: { k: { type: 'string' }, f: { type: 'boolean', short: 'f' } },
    })
    const ascii = punycode.toASCII('bücher.test')
    acc += ab.byteLength + (pa.values.f ? 1 : 0) + punycode.toUnicode(ascii).length
  }
  console.log('long', acc)
} else {
  testKdfAndCiphers()
  testParseArgs()
  testPunycodeTtyProcess()
}
