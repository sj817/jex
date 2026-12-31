import { createHash, timingSafeEqual } from 'node:crypto'
import { DatabaseSync, type StatementSync } from 'node:sqlite'

export interface TodoRow {
  readonly id: number
  readonly title: string
  readonly done: number
  readonly digest: string
}

export interface TodoStore {
  readonly db: DatabaseSync
  list: () => TodoRow[]
  getById: (id: number) => TodoRow | undefined
  create: (title: string) => TodoRow
  update: (id: number, title: string | undefined, done: boolean | undefined) => TodoRow | undefined
  remove: (id: number) => boolean
  verifyToken: (candidate: string) => boolean
  close: () => void
}

function sha256Hex(input: string): string {
  return createHash('sha256').update(input).digest('hex')
}

function sha256Buf(input: string): Buffer {
  return createHash('sha256').update(input).digest()
}

export function createTodoStore(apiToken: string): TodoStore {
  const db = new DatabaseSync(':memory:')
  db.exec(
    'CREATE TABLE todos (id INTEGER PRIMARY KEY AUTOINCREMENT, title TEXT NOT NULL, done INTEGER NOT NULL DEFAULT 0, digest TEXT NOT NULL)',
  )

  const listStmt: StatementSync = db.prepare(
    'SELECT id, title, done, digest FROM todos ORDER BY id ASC',
  )
  const getStmt: StatementSync = db.prepare(
    'SELECT id, title, done, digest FROM todos WHERE id = ?',
  )
  const insertStmt: StatementSync = db.prepare(
    'INSERT INTO todos (title, done, digest) VALUES (?, 0, ?)',
  )
  const updateStmt: StatementSync = db.prepare(
    'UPDATE todos SET title = ?, done = ?, digest = ? WHERE id = ?',
  )
  const deleteStmt: StatementSync = db.prepare('DELETE FROM todos WHERE id = ?')

  const expectedDigest = sha256Buf(apiToken)

  return {
    db,
    list: () => listStmt.all() as unknown as TodoRow[],
    getById: (id: number) => getStmt.get(id) as unknown as TodoRow | undefined,
    create: (title: string) => {
      const digest = sha256Hex(`todo:${title}`).slice(0, 16)
      const info = insertStmt.run(title, digest)
      const id = Number(info.lastInsertRowid)
      return { id, title, done: 0, digest }
    },
    update: (id: number, title: string | undefined, done: boolean | undefined) => {
      const existing = getStmt.get(id) as unknown as TodoRow | undefined
      if (!existing) return undefined
      const nextTitle = title ?? existing.title
      const nextDone = done === undefined ? existing.done : done ? 1 : 0
      const nextDigest = sha256Hex(`todo:${nextTitle}:${nextDone}`).slice(0, 16)
      updateStmt.run(nextTitle, nextDone, nextDigest, id)
      return { id, title: nextTitle, done: nextDone, digest: nextDigest }
    },
    remove: (id: number) => {
      const info = deleteStmt.run(id)
      return Number(info.changes) > 0
    },
    verifyToken: (candidate: string) => {
      if (!candidate) return false
      const actual = sha256Buf(candidate)
      return timingSafeEqual(expectedDigest, actual)
    },
    close: () => {
      db.close()
    },
  }
}
