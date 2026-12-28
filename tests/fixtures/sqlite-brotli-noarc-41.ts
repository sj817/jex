import sqlite, { DatabaseSync, StatementSync } from 'node:sqlite'
import zlib from 'node:zlib'

function runOnce() {
  const db = new DatabaseSync(':memory:')
  db.exec('CREATE TABLE nums (id INTEGER PRIMARY KEY, label TEXT, n INTEGER)')
  const ins = db.prepare('INSERT INTO nums (label, n) VALUES (?, ?)')
  const r = ins.run('pi', 314)
  const sel = db.prepare('SELECT id, label, n FROM nums WHERE id = ?')
  const row: any = sel.get(1)
  const all: any[] = sel.all(1)
  const cols = sel.columns()
  const open1 = db.isOpen
  db.close()
  const msg = 'Brotli no-arc mode works natively! '.repeat(20)
  const comp = zlib.brotliCompressSync(msg, {
    params: { [zlib.constants.BROTLI_PARAM_QUALITY]: 4 },
  })
  const dec = zlib.brotliDecompressSync(comp).toString()
  return [
    sqlite.constants.SQLITE_CHANGESET_OMIT,
    db instanceof DatabaseSync,
    sel instanceof StatementSync,
    open1,
    db.isOpen,
    r.changes,
    r.lastInsertRowid,
    row.label,
    row.n,
    all.length,
    cols[1].name,
    zlib.constants.BROTLI_PARAM_QUALITY,
    comp.length < msg.length,
    dec === msg,
  ].join('|')
}

const rounds = process.argv[2] === 'long' ? 4 : 1
let out = ''
for (let i = 0; i < rounds; i++) out = runOnce()
console.log(out)
