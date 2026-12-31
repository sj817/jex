import type { DatabaseSync, StatementSync } from 'node:sqlite'
import type { UserRecord } from '../types.ts'

interface RawUserRow {
  id: number
  username: string
  email: string
  password_hash: string
  bio: string
  image: string
}

function mapUserRow(row: RawUserRow | undefined): UserRecord | null {
  if (!row) return null
  return {
    id: row.id,
    username: row.username,
    email: row.email,
    passwordHash: row.password_hash,
    bio: row.bio,
    image: row.image,
  }
}

export class UsersRepo {
  private readonly insertStmt: StatementSync
  private readonly findByEmailStmt: StatementSync
  private readonly findByIdStmt: StatementSync
  private readonly updateStmt: StatementSync

  constructor(db: DatabaseSync) {
    this.insertStmt = db.prepare(
      'INSERT INTO users (username, email, password_hash, bio, image) VALUES (?, ?, ?, ?, ?)',
    )
    this.findByEmailStmt = db.prepare(
      'SELECT id, username, email, password_hash, bio, image FROM users WHERE email = ?',
    )
    this.findByIdStmt = db.prepare(
      'SELECT id, username, email, password_hash, bio, image FROM users WHERE id = ?',
    )
    this.updateStmt = db.prepare(
      'UPDATE users SET username = ?, bio = ?, image = ? WHERE id = ?',
    )
  }

  create(username: string, email: string, passwordHash: string): UserRecord {
    const res = this.insertStmt.run(username, email, passwordHash, '', '')
    const id = Number(res.lastInsertRowid)
    const created = this.findById(id)
    if (!created) throw new Error('failed to load created user')
    return created
  }

  findByEmail(email: string): UserRecord | null {
    const row = this.findByEmailStmt.get(email) as RawUserRow | undefined
    return mapUserRow(row)
  }

  findById(id: number): UserRecord | null {
    const row = this.findByIdStmt.get(id) as RawUserRow | undefined
    return mapUserRow(row)
  }

  updateProfile(id: number, patch: { username?: string; bio?: string; image?: string }): UserRecord | null {
    const current = this.findById(id)
    if (!current) return null
    const nextUsername = patch.username ?? current.username
    const nextBio = patch.bio ?? current.bio
    const nextImage = patch.image ?? current.image
    this.updateStmt.run(nextUsername, nextBio, nextImage, id)
    return this.findById(id)
  }
}
