import { DatabaseSync, type StatementSync } from 'node:sqlite'
import type { NoteRow } from './types.ts'

export class NotesRepo {
  private readonly db: DatabaseSync
  private readonly insertStmt: StatementSync
  private readonly listStmt: StatementSync
  private readonly getStmt: StatementSync
  private readonly updateStmt: StatementSync
  private readonly deleteStmt: StatementSync

  constructor(dbPath = ':memory:') {
    this.db = new DatabaseSync(dbPath)
    this.db.exec(
      'CREATE TABLE notes (id INTEGER PRIMARY KEY AUTOINCREMENT, title TEXT NOT NULL, body TEXT NOT NULL, author TEXT NOT NULL)',
    )
    this.insertStmt = this.db.prepare('INSERT INTO notes (title, body, author) VALUES (?, ?, ?)')
    this.listStmt = this.db.prepare('SELECT id, title, body, author FROM notes ORDER BY id ASC')
    this.getStmt = this.db.prepare('SELECT id, title, body, author FROM notes WHERE id = ?')
    this.updateStmt = this.db.prepare('UPDATE notes SET title = ?, body = ? WHERE id = ?')
    this.deleteStmt = this.db.prepare('DELETE FROM notes WHERE id = ?')
  }

  create(title: string, body: string, author: string): NoteRow {
    const info = this.insertStmt.run(title, body, author)
    return { id: Number(info.lastInsertRowid), title, body, author }
  }

  list(): NoteRow[] {
    return this.listStmt.all() as unknown as NoteRow[]
  }

  getById(id: number): NoteRow | null {
    const row = this.getStmt.get(id) as unknown as NoteRow | undefined
    return row ?? null
  }

  update(id: number, title: string, body: string): NoteRow | null {
    const info = this.updateStmt.run(title, body, id)
    if (Number(info.changes) === 0) return null
    return this.getById(id)
  }

  remove(id: number): boolean {
    const info = this.deleteStmt.run(id)
    return Number(info.changes) > 0
  }

  close(): void {
    this.db.close()
  }
}
