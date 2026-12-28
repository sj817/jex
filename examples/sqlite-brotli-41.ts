import { DatabaseSync, StatementSync } from 'node:sqlite'
import { Readable } from 'node:stream'
import { text as streamText } from 'node:stream/consumers'
import { pipeline } from 'node:stream/promises'
import zlib from 'node:zlib'

async function main() {
  // 1. node:sqlite (DatabaseSync + StatementSync + using)
  let dbWasOpen = false
  let stmtSummary = ''
  {
    using db = new DatabaseSync(':memory:')
    dbWasOpen = db.isOpen
    db.exec('CREATE TABLE users (id INTEGER PRIMARY KEY, name TEXT, score REAL, tag BLOB)')
    const ins = db.prepare('INSERT INTO users (name, score, tag) VALUES (?, ?, ?)')
    const r1 = ins.run('Ada', 98.5, new Uint8Array([10, 20, 30]))
    const insNamed = db.prepare('INSERT INTO users (name, score, tag) VALUES (:name, $score, @tag)')
    const r2 = insNamed.run({ name: 'Lin', score: 91.25, tag: null })
    const sel = db.prepare('SELECT id, name, score, tag FROM users ORDER BY id')
    const rows = sel.all() as any[]
    const iterNames: string[] = []
    for (const row of sel.iterate() as any) iterNames.push(row.name)
    const cols = sel.columns()
    stmtSummary = [
      db instanceof DatabaseSync,
      sel instanceof StatementSync,
      r1.changes,
      r1.lastInsertRowid,
      r2.lastInsertRowid,
      rows.length,
      rows[0].name,
      rows[0].tag instanceof Uint8Array,
      Buffer.isBuffer(rows[0].tag),
      rows[0].tag[1],
      rows[1].tag,
      iterNames.join(','),
      cols.length,
      cols[1].name,
      cols[1].type,
    ].join('|')
  }
  console.log('sqlite:', dbWasOpen, stmtSummary)

  // 2. node:zlib Brotli sync, async callback, and streaming pipeline
  const payload = 'Jex native Brotli compression test payload! '.repeat(30)
  const compressed = zlib.brotliCompressSync(payload, {
    params: { [zlib.constants.BROTLI_PARAM_QUALITY]: 4 },
  })
  const roundtrip = zlib.brotliDecompressSync(compressed).toString()
  const asyncOut = await new Promise<string>((resolve, reject) => {
    zlib.brotliCompress(payload, (err: any, buf: Buffer) => {
      if (err) return reject(err)
      zlib.brotliDecompress(buf, (e2: any, out: Buffer) => {
        if (e2) return reject(e2)
        resolve(out.toString())
      })
    })
  })
  const brEnc = zlib.createBrotliCompress({ params: { [zlib.constants.BROTLI_PARAM_QUALITY]: 3 } })
  const brDec = zlib.createBrotliDecompress()
  const src = Readable.from(['chunk-one-', 'chunk-two-'.repeat(20), 'end'])
  const pPipe = pipeline(src, brEnc, brDec)
  const streamed = await streamText(brDec)
  await pPipe
  console.log(
    'brotli:',
    compressed.length < payload.length,
    roundtrip === payload,
    asyncOut === payload,
    streamed.startsWith('chunk-one-chunk-two-'),
    streamed.endsWith('end'),
  )
}

await main()
