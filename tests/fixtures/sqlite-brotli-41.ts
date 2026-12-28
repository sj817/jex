import fs from 'node:fs'
import moduleMod from 'node:module'
import os from 'node:os'
import path from 'node:path'
import sqlite, { DatabaseSync, StatementSync } from 'node:sqlite'
import { Readable } from 'node:stream'
import { text as streamText } from 'node:stream/consumers'
import { pipeline } from 'node:stream/promises'
import zlib from 'node:zlib'

function testSqliteMemory() {
  const db = new DatabaseSync(':memory:')
  db.exec('CREATE TABLE t (id INTEGER PRIMARY KEY, k TEXT, v REAL, b BLOB)')
  const ins = db.prepare('INSERT INTO t (k, v, b) VALUES (?, ?, ?)')
  const r1 = ins.run('a', 1.5, new Uint8Array([7, 8]))
  const insN = db.prepare('INSERT INTO t (k, v, b) VALUES (:k, $v, @b)')
  const r2 = insN.run({ k: 'b', v: 2.5, b: null })
  const sel = db.prepare('SELECT id, k, v, b FROM t ORDER BY id')
  const first: any = sel.get()
  const all: any[] = sel.all()
  const cols = sel.columns()
  sel.setReturnArrays(true)
  const arrRow: any = sel.get()
  sel.setReturnArrays(false)
  sel.setReadBigInts(true)
  const bigRow: any = sel.get()
  sel.setReadBigInts(false)
  const itVals: string[] = []
  for (const row of sel.iterate() as any) itVals.push(row.k)
  let badCode = ''
  try {
    db.exec('SELECT * FROM missing_table_xyz')
  } catch (e: any) {
    badCode = e.code
  }
  const openBefore = db.isOpen
  const srcSql = sel.sourceSQL.startsWith('SELECT id')
  db.close()
  return [
    moduleMod.isBuiltin('node:sqlite'),
    moduleMod.isBuiltin('sqlite'),
    sqlite.constants.SQLITE_CHANGESET_ABORT,
    db instanceof DatabaseSync,
    sel instanceof StatementSync,
    openBefore,
    db.isOpen,
    r1.changes,
    r1.lastInsertRowid,
    r2.lastInsertRowid,
    first.k,
    all.length,
    all[0].b instanceof Uint8Array,
    Buffer.isBuffer(all[0].b),
    all[0].b[0],
    all[1].b,
    cols[0].table,
    cols[1].type,
    Array.isArray(arrRow),
    arrRow[1],
    typeof bigRow.id,
    bigRow.id === 1n,
    itVals.join(','),
    srcSql,
    badCode,
  ].join('|')
}

function testSqliteDisk() {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'jex-sq41-'))
  try {
    const dbPath = path.join(dir, 'app.db')
    {
      using db = new DatabaseSync(dbPath)
      db.exec('CREATE TABLE kv (k TEXT PRIMARY KEY, val TEXT)')
      db.prepare('INSERT INTO kv (k, val) VALUES (?, ?)').run('lang', 'zig')
    }
    const db2 = new DatabaseSync(dbPath, { readOnly: true })
    const row: any = db2.prepare('SELECT val FROM kv WHERE k = ?').get('lang')
    const locOk = db2.location() === dbPath
    db2.close()
    return `${row.val}|${locOk}`
  } finally {
    fs.rmSync(dir, { recursive: true, force: true })
  }
}

async function testBrotliAll() {
  const srcText = 'Native Brotli AOT stream & sync verification! '.repeat(25)
  const cSync = zlib.brotliCompressSync(srcText, {
    params: { [zlib.constants.BROTLI_PARAM_QUALITY]: 4 },
  })
  const dSync = zlib.brotliDecompressSync(cSync).toString()
  let badBr = false
  try {
    zlib.brotliDecompressSync(Buffer.from([0xff, 0x00, 0xab, 0xcd]))
  } catch {
    badBr = true
  }
  const cAsync = await new Promise<Buffer>((res, rej) =>
    zlib.brotliCompress(srcText, { params: { [zlib.constants.BROTLI_PARAM_QUALITY]: 3 } }, (e: any, b: Buffer) =>
      e ? rej(e) : res(b),
    ),
  )
  const dAsync = await new Promise<string>((res, rej) =>
    zlib.brotliDecompress(cAsync, (e: any, b: Buffer) => (e ? rej(e) : res(b.toString()))),
  )
  const enc = zlib.createBrotliCompress({ params: { [zlib.constants.BROTLI_PARAM_QUALITY]: 2 } })
  const dec = zlib.createBrotliDecompress()
  const p = pipeline(Readable.from(['part-A|', 'part-B|'.repeat(15), 'fin']), enc, dec)
  const piped = await streamText(dec)
  await p
  return [
    zlib.constants.BROTLI_PARAM_QUALITY,
    zlib.constants.BROTLI_OPERATION_FINISH,
    cSync.length < srcText.length,
    dSync === srcText,
    badBr,
    dAsync === srcText,
    piped.startsWith('part-A|part-B|'),
    piped.endsWith('fin'),
  ].join('|')
}

async function runOnce() {
  const s1 = testSqliteMemory()
  const s2 = testSqliteDisk()
  const s3 = await testBrotliAll()
  return `${s1}\n${s2}\n${s3}`
}

const rounds = process.argv[2] === 'long' ? 4 : 1
let out = ''
for (let i = 0; i < rounds; i++) out = await runOnce()
console.log(out)
