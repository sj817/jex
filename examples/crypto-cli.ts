import { Console } from 'node:console'
import crypto from 'node:crypto'
import punycode from 'node:punycode'
import { PassThrough } from 'node:stream'
import { parseArgs } from 'node:util'

async function pipeBytes(
  input: Uint8Array,
  stream: CompressionStream | DecompressionStream,
): Promise<Uint8Array> {
  const rs = new ReadableStream({
    start: (ctrl) => {
      ctrl.enqueue(input)
      ctrl.close()
    },
  })
  const reader = rs.pipeThrough(stream).getReader()
  const chunks: Buffer[] = []
  while (true) {
    const step = await reader.read()
    if (step.done) break
    chunks.push(Buffer.from(step.value))
  }
  reader.releaseLock()
  return Buffer.concat(chunks)
}

async function main() {
  const tag = process.argv[2] ?? 'Jex'
  const parsed = parseArgs({
    args: ['--name', tag, '-v', '--no-color', 'item1'],
    options: {
      name: { type: 'string' },
      verbose: { type: 'boolean', short: 'v' },
      color: { type: 'boolean', default: true },
    },
    allowPositionals: true,
    allowNegative: true,
  })

  const key = Buffer.from(crypto.hkdfSync('sha256', 'master-secret', 'salt', 'aes-key', 32))
  const iv = Buffer.from('0102030405060708090a0b0c', 'hex')
  const cipher = crypto.createCipheriv('aes-256-gcm', key, iv)
  cipher.setAAD(Buffer.from('hdr'))
  const enc = Buffer.concat([cipher.update(`hello:${parsed.values.name}`), cipher.final()])
  const authTag = cipher.getAuthTag()

  const decipher = crypto.createDecipheriv('aes-256-gcm', key, iv)
  decipher.setAAD(Buffer.from('hdr'))
  decipher.setAuthTag(authTag)
  const dec = Buffer.concat([decipher.update(enc), decipher.final()]).toString('utf8')

  const compressed = await pipeBytes(Buffer.from(dec), new CompressionStream('gzip'))
  const restored = Buffer.from(
    await pipeBytes(compressed, new DecompressionStream('gzip')),
  ).toString('utf8')

  const host = punycode.toASCII('mañana.example')
  const out = new PassThrough()
  const parts: string[] = []
  out.setEncoding('utf8')
  out.on('data', (s: string) => parts.push(s))
  const logger = new Console(out)
  logger.log('%s:%s', restored, host)

  console.log(
    parts.join('').trim(),
    parsed.values.verbose,
    parsed.values.color,
    parsed.positionals.join(','),
    punycode.toUnicode(host),
  )
}

main()
