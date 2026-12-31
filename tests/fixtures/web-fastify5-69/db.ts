import { createHash } from 'node:crypto'
import { DatabaseSync } from 'node:sqlite'
import type { ItemRow, ItemStore } from './types.ts'

export function openItemStore(dbPath: string): ItemStore {
  const db = new DatabaseSync(dbPath)
  db.exec(
    'CREATE TABLE IF NOT EXISTS items (id INTEGER PRIMARY KEY AUTOINCREMENT, title TEXT NOT NULL, digest TEXT NOT NULL)',
  )
  const insertStmt = db.prepare('INSERT INTO items (title, digest) VALUES (?, ?)')
  const getStmt = db.prepare('SELECT id, title, digest FROM items WHERE id = ?')
  const listStmt = db.prepare('SELECT id, title, digest FROM items ORDER BY id ASC LIMIT ?')
  const deleteStmt = db.prepare('DELETE FROM items WHERE id = ?')

  return {
    insert(title: string): ItemRow {
      const digest = createHash('sha256').update(title).digest('hex').slice(0, 12)
      const info = insertStmt.run(title, digest)
      return { id: Number(info.lastInsertRowid), title, digest }
    },
    getById(id: number): ItemRow | undefined {
      const row = getStmt.get(id) as { id: number; title: string; digest: string } | undefined
      if (!row) return undefined
      return { id: Number(row.id), title: String(row.title), digest: String(row.digest) }
    },
    list(limit: number): ItemRow[] {
      const rows = listStmt.all(limit) as Array<{ id: number; title: string; digest: string }>
      return rows.map((row) => ({
        id: Number(row.id),
        title: String(row.title),
        digest: String(row.digest),
      }))
    },
    remove(id: number): boolean {
      const info = deleteStmt.run(id)
      return Number(info.changes) > 0
    },
    close(): void {
      db.close()
    },
  }
}
