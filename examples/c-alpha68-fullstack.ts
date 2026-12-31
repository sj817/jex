import { createHash } from 'node:crypto'
import { createServer, type IncomingMessage, type ServerResponse } from 'node:http'
import type { AddressInfo } from 'node:net'
import { DatabaseSync } from 'node:sqlite'

interface ItemRow {
  id: number
  title: string
  tag: string
}

function sendJson(res: ServerResponse, status: number, payload: unknown, etag?: string): void {
  const body = JSON.stringify(payload)
  const headers: Record<string, string> = {
    'content-type': 'application/json',
    'x-runtime': 'jex-alpha68',
  }
  if (etag) headers.etag = etag
  res.writeHead(status, headers)
  res.end(body)
}

function readJsonBody(req: IncomingMessage): Promise<string> {
  return new Promise<string>((resolve, reject) => {
    const chunks: string[] = []
    req.setEncoding('utf8')
    req.on('data', (chunk: string) => {
      chunks.push(chunk)
    })
    req.on('end', () => resolve(chunks.join('')))
    req.on('error', (err: Error) => reject(err))
  })
}

function makeEtag(text: string): string {
  return '"' + createHash('sha256').update(text).digest('hex').slice(0, 16) + '"'
}

async function run(): Promise<void> {
  const db = new DatabaseSync(':memory:')
  db.exec('CREATE TABLE items (id INTEGER PRIMARY KEY AUTOINCREMENT, title TEXT NOT NULL, tag TEXT NOT NULL)')
  const insertStmt = db.prepare('INSERT INTO items (title, tag) VALUES (?, ?)')
  const listByTagStmt = db.prepare('SELECT id, title, tag FROM items WHERE tag = ? ORDER BY id ASC')
  insertStmt.run('WSAPoll Fast Pipeline', 'http')
  insertStmt.run('Zero-Alloc Headers', 'http')
  insertStmt.run('Cached Prepared Stmt', 'sqlite')

  const server = createServer(async (req, res) => {
    const url = req.url ?? '/'
    const method = req.method ?? 'GET'
    if (method === 'GET' && url.startsWith('/items?tag=')) {
      const tag = url.slice('/items?tag='.length)
      const rows = listByTagStmt.all(tag) as unknown as ItemRow[]
      const body = JSON.stringify({ items: rows, count: rows.length })
      const etag = makeEtag(body)
      if (req.headers['if-none-match'] === etag) {
        res.writeHead(304, { etag, 'x-runtime': 'jex-alpha68' })
        res.end()
        return
      }
      res.writeHead(200, {
        'content-type': 'application/json',
        'x-runtime': 'jex-alpha68',
        etag,
      })
      res.end(body)
      return
    }
    if (method === 'POST' && url === '/items') {
      const raw = await readJsonBody(req)
      const parsed = JSON.parse(raw) as { title: string; tag: string }
      const info = insertStmt.run(parsed.title, parsed.tag)
      sendJson(res, 201, { id: Number(info.lastInsertRowid), title: parsed.title, tag: parsed.tag })
      return
    }
    sendJson(res, 404, { error: 'not_found' })
  })

  await new Promise<void>((resolve) => {
    server.listen(0, '127.0.0.1', () => resolve())
  })
  const addr = server.address() as AddressInfo
  const base = 'http://127.0.0.1:' + addr.port
  try {
    const r1 = await fetch(base + '/items?tag=http')
    const t1 = await r1.text()
    const etag = r1.headers.get('etag') ?? ''
    const r2 = await fetch(base + '/items?tag=http', { headers: { 'if-none-match': etag } })
    const r3 = await fetch(base + '/items', {
      method: 'POST',
      headers: { 'content-type': 'application/json' },
      body: JSON.stringify({ title: 'Async Keep-Alive', tag: 'http' }),
    })
    const t3 = await r3.text()
    const r4 = await fetch(base + '/items?tag=http')
    const j4 = JSON.parse(await r4.text()) as { count: number }
    console.log(
      JSON.stringify({
        listStatus: r1.status,
        runtime: r1.headers.get('x-runtime'),
        countBefore: (JSON.parse(t1) as { count: number }).count,
        notModified: r2.status,
        createStatus: r3.status,
        createdId: (JSON.parse(t3) as { id: number }).id,
        countAfter: j4.count,
      }),
    )
  } finally {
    await new Promise<void>((resolve) => {
      server.close(() => resolve())
    })
    db.close()
  }
}

run()
