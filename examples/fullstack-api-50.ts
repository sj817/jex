// Full-stack zero-dep REST API server + self-test client (node:http + node:sqlite + node:crypto).
import { createHmac, randomBytes, timingSafeEqual } from 'node:crypto'
import http from 'node:http'
import { DatabaseSync } from 'node:sqlite'

const TOKEN_SECRET = 'jex-stage22-fullstack-secret'

type ItemRow = {
  id: number
  name: string
  qty: number
}

function signToken(user: string): string {
  const payload = Buffer.from(JSON.stringify({ user }), 'utf8').toString('hex')
  const sig = createHmac('sha256', TOKEN_SECRET).update(payload).digest('hex')
  return `${payload}.${sig}`
}

function verifyBearer(header: string | string[] | undefined): { user: string } | null {
  if (typeof header !== 'string' || !header.startsWith('Bearer ')) return null
  const token = header.slice(7)
  const dot = token.indexOf('.')
  if (dot <= 0) return null
  const payload = token.slice(0, dot)
  const sig = token.slice(dot + 1)
  const expected = createHmac('sha256', TOKEN_SECRET).update(payload).digest('hex')
  const a = Buffer.from(sig, 'utf8')
  const b = Buffer.from(expected, 'utf8')
  if (a.length !== b.length || !timingSafeEqual(a, b)) return null
  return JSON.parse(Buffer.from(payload, 'hex').toString('utf8')) as { user: string }
}

function sendJson(res: http.ServerResponse, status: number, body: unknown, closeConn = false) {
  const payload = JSON.stringify(body)
  const headers: Record<string, string> = { 'content-type': 'application/json' }
  if (closeConn) headers.connection = 'close'
  res.writeHead(status, headers)
  res.end(payload)
}

function readJsonBody(req: http.IncomingMessage): Promise<Record<string, unknown>> {
  return new Promise((resolve, reject) => {
    const chunks: Buffer[] = []
    req.on('data', (chunk: Buffer) => {
      chunks.push(chunk)
    })
    req.on('end', () => {
      try {
        const text = Buffer.concat(chunks).toString('utf8')
        resolve(text ? (JSON.parse(text) as Record<string, unknown>) : {})
      } catch (err) {
        reject(err)
      }
    })
    req.on('error', reject)
  })
}

function parseItemId(pathname: string): number | null {
  if (!pathname.startsWith('/items/')) return null
  const raw = pathname.slice(7)
  if (!/^\d+$/.test(raw)) return null
  return Number(raw)
}

function initDb(): DatabaseSync {
  const db = new DatabaseSync(':memory:')
  db.exec(
    'CREATE TABLE items (id INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT NOT NULL, qty INTEGER NOT NULL)',
  )
  return db
}

async function handleApiRequest(
  db: DatabaseSync,
  req: http.IncomingMessage,
  res: http.ServerResponse,
  serveMode: boolean,
  onShutdown: () => void,
) {
  const method = req.method ?? 'GET'
  const url = new URL(req.url ?? '/', 'http://127.0.0.1')
  const pathname = url.pathname

  if (serveMode && method === 'POST' && pathname === '/__shutdown') {
    sendJson(res, 200, { ok: true }, true)
    onShutdown()
    return
  }

  if (method === 'GET' && pathname === '/health') {
    sendJson(res, 200, { ok: true, db: 'sqlite' })
    return
  }

  if (method === 'POST' && pathname === '/auth/token') {
    const body = await readJsonBody(req)
    const user = typeof body.user === 'string' && body.user.length > 0 ? body.user : 'alice'
    sendJson(res, 200, { user, token: signToken(user) })
    return
  }

  if (method === 'GET' && pathname === '/items') {
    const rows = db.prepare('SELECT id, name, qty FROM items ORDER BY id ASC').all() as ItemRow[]
    sendJson(res, 200, { items: rows })
    return
  }

  if (method === 'POST' && pathname === '/items') {
    const claims = verifyBearer(req.headers.authorization)
    if (!claims) {
      sendJson(res, 401, { error: 'unauthorized' })
      return
    }
    const body = await readJsonBody(req)
    const name = typeof body.name === 'string' ? body.name : ''
    const qty = typeof body.qty === 'number' ? body.qty : 0
    if (!name || qty < 0) {
      sendJson(res, 400, { error: 'invalid_item' })
      return
    }
    const info = db.prepare('INSERT INTO items (name, qty) VALUES (?, ?)').run(name, qty)
    const id = Number(info.lastInsertRowid)
    sendJson(res, 201, { id, name, qty, createdBy: claims.user })
    return
  }

  const itemId = parseItemId(pathname)
  if (itemId !== null && method === 'GET') {
    const row = db
      .prepare('SELECT id, name, qty FROM items WHERE id = ?')
      .get(itemId) as ItemRow | undefined
    if (!row) {
      sendJson(res, 404, { error: 'not_found' })
      return
    }
    sendJson(res, 200, row)
    return
  }

  if (itemId !== null && method === 'DELETE') {
    const claims = verifyBearer(req.headers.authorization)
    if (!claims) {
      sendJson(res, 401, { error: 'unauthorized' })
      return
    }
    const info = db.prepare('DELETE FROM items WHERE id = ?').run(itemId)
    if (Number(info.changes) === 0) {
      sendJson(res, 404, { error: 'not_found' })
      return
    }
    sendJson(res, 200, { deleted: true, id: itemId })
    return
  }

  sendJson(res, 404, { error: 'not_found' })
}

async function runSelfTest(base: string) {
  const nonceLen = randomBytes(16).length
  const rHealth = await fetch(`${base}/health`)
  const healthText = await rHealth.text()

  const rNoAuth = await fetch(`${base}/items`, {
    method: 'POST',
    headers: { 'content-type': 'application/json' },
    body: JSON.stringify({ name: 'blocked', qty: 1 }),
  })
  const noAuthText = await rNoAuth.text()

  const rBadAuth = await fetch(`${base}/items`, {
    method: 'POST',
    headers: { 'content-type': 'application/json', authorization: 'Bearer invalid.token' },
    body: JSON.stringify({ name: 'blocked', qty: 1 }),
  })
  await rBadAuth.text()

  const rToken = await fetch(`${base}/auth/token`, {
    method: 'POST',
    headers: { 'content-type': 'application/json' },
    body: JSON.stringify({ user: 'alice' }),
  })
  const tokenJson = (await rToken.json()) as { user: string; token: string }
  const authHeader = `Bearer ${tokenJson.token}`

  const rAdd1 = await fetch(`${base}/items`, {
    method: 'POST',
    headers: { 'content-type': 'application/json', authorization: authHeader },
    body: JSON.stringify({ name: 'widget', qty: 3 }),
  })
  const add1Text = await rAdd1.text()

  const rAdd2 = await fetch(`${base}/items`, {
    method: 'POST',
    headers: { 'content-type': 'application/json', authorization: authHeader },
    body: JSON.stringify({ name: 'gadget', qty: 7 }),
  })
  const add2Text = await rAdd2.text()

  const rList1 = await fetch(`${base}/items`)
  const list1Text = await rList1.text()

  const rOne = await fetch(`${base}/items/2`)
  const oneText = await rOne.text()

  const rMiss = await fetch(`${base}/items/999`)
  const missText = await rMiss.text()

  const rDelUnauth = await fetch(`${base}/items/1`, { method: 'DELETE' })
  await rDelUnauth.text()
  const rDelOk = await fetch(`${base}/items/1`, {
    method: 'DELETE',
    headers: { authorization: authHeader },
  })
  const delOkText = await rDelOk.text()

  const rList2 = await fetch(`${base}/items`)
  const list2Text = await rList2.text()

  console.log('health:', rHealth.status, healthText, `nonce=${nonceLen}`)
  console.log('auth-reject:', rNoAuth.status, rBadAuth.status, noAuthText)
  console.log('token:', rToken.status, tokenJson.user, tokenJson.token.slice(0, 24))
  console.log('create1:', rAdd1.status, add1Text)
  console.log('create2:', rAdd2.status, add2Text)
  console.log('list1:', rList1.status, list1Text)
  console.log('get2:', rOne.status, oneText)
  console.log('get404:', rMiss.status, missText)
  console.log('del:', rDelUnauth.status, rDelOk.status, delOkText)
  console.log('list2:', rList2.status, list2Text)
}

async function main() {
  const serveMode = process.argv[2] === '--serve'
  const db = initDb()
  let resolveShutdown: (() => void) | null = null
  const shutdownSignal = serveMode
    ? new Promise<void>((resolve) => {
        resolveShutdown = resolve
      })
    : null
  const server = http.createServer((req, res) => {
    handleApiRequest(db, req, res, serveMode, () => {
      if (resolveShutdown) {
        const done = resolveShutdown
        resolveShutdown = null
        done()
      }
    }).catch(() => {
      if (!res.writableEnded) sendJson(res, 500, { error: 'internal_error' })
    })
  })

  await new Promise<void>((resolve) => {
    server.listen(0, '127.0.0.1', () => resolve())
  })
  const addr = server.address() as { port: number }

  try {
    if (serveMode && shutdownSignal) {
      console.log(`READY ${addr.port}`)
      await shutdownSignal
      await new Promise<void>((resolve) => setTimeout(resolve, 10))
    } else {
      await runSelfTest(`http://127.0.0.1:${addr.port}`)
    }
  } finally {
    await new Promise<void>((resolve) => {
      server.close(() => resolve())
    })
    db.close()
  }
}

await main()
