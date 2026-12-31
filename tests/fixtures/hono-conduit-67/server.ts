import { Buffer } from 'node:buffer'
import { createServer, type IncomingMessage, type Server, type ServerResponse } from 'node:http'
import type { AddressInfo } from 'node:net'
import { createApp, seedBenchmarkData } from './app.ts'

function readBody(req: IncomingMessage): Promise<string> {
  return new Promise<string>((resolve, reject) => {
    const chunks: Buffer[] = []
    req.on('data', (chunk: Buffer | string) => {
      chunks.push(typeof chunk === 'string' ? Buffer.from(chunk, 'utf8') : chunk)
    })
    req.on('end', () => resolve(Buffer.concat(chunks).toString('utf8')))
    req.on('error', (err: Error) => reject(err))
  })
}

function buildRequestHeadersInit(req: IncomingMessage): Record<string, string> | undefined {
  const src = req.headers
  const auth = src.authorization
  const inm = src['if-none-match']
  const ct = src['content-type']
  const origin = src.origin
  if (!auth && !inm && !ct && !origin) return undefined
  const out: Record<string, string> = {}
  if (typeof auth === 'string') out.authorization = auth
  if (typeof inm === 'string') out['if-none-match'] = inm
  if (typeof ct === 'string') out['content-type'] = ct
  if (typeof origin === 'string') out.origin = origin
  return out
}

async function sendWebResponse(res: ServerResponse, webRes: Response): Promise<void> {
  const outHeaders: Record<string, string> = {}
  webRes.headers.forEach((value, key) => {
    outHeaders[key] = value
  })
  if (webRes.status === 204 || webRes.status === 304) {
    res.writeHead(webRes.status, outHeaders)
    res.end()
    return
  }
  const text = await webRes.text()
  res.writeHead(webRes.status, outHeaders)
  res.end(text)
}

let activeServer: Server | null = null
let activeDb: { close(): void } | null = null

function closeActiveServer(): void {
  const srv = activeServer
  const db = activeDb
  activeServer = null
  activeDb = null
  if (srv) {
    srv.close(() => {
      if (db) db.close()
    })
  } else if (db) {
    db.close()
  }
}

function startHttpServer(port: number, withSeed: boolean): Promise<number> {
  const instance = createApp({ port })
  if (withSeed) seedBenchmarkData(instance)

  const server = createServer(async (req, res) => {
    const rawUrl = req.url ?? '/'
    if (rawUrl === '/__shutdown') {
      res.statusCode = 200
      res.setHeader('content-type', 'application/json')
      res.end('{"stopped":true}')
      setImmediate(() => {
        closeActiveServer()
      })
      return
    }
    const method = req.method ?? 'GET'
    const url = 'http://127.0.0.1:' + port + rawUrl
    const headers = buildRequestHeadersInit(req)
    const hasBody = method !== 'GET' && method !== 'HEAD'
    const body = hasBody ? await readBody(req) : undefined
    const request = hasBody
      ? new Request(url, {
          method,
          headers,
          body: body && body.length > 0 ? body : undefined,
        })
      : new Request(url, headers ? { method, headers } : { method })
    const response = await instance.app.fetch(request)
    await sendWebResponse(res, response)
  })

  activeServer = server
  activeDb = instance.db
  return new Promise((resolve, reject) => {
    server.once('error', reject)
    server.listen(port, '127.0.0.1', () => {
      const addr = (activeServer?.address() ?? { port }) as AddressInfo
      resolve(addr.port)
    })
  })
}

async function httpJson(
  port: number,
  method: string,
  path: string,
  opts: { token?: string; body?: unknown; ifNoneMatch?: string } = {},
): Promise<{ status: number; headers: Headers; text: string }> {
  const headers: Record<string, string> = {}
  if (opts.token) headers.authorization = 'Token ' + opts.token
  if (opts.body !== undefined) headers['content-type'] = 'application/json'
  if (opts.ifNoneMatch) headers['if-none-match'] = opts.ifNoneMatch
  const res = await fetch('http://127.0.0.1:' + port + path, {
    method,
    headers,
    body: opts.body !== undefined ? JSON.stringify(opts.body) : undefined,
  })
  const text = await res.text()
  return { status: res.status, headers: res.headers, text }
}

async function runSelfTest(): Promise<void> {
  const p = await startHttpServer(0, false)
  try {
    const reg = await httpJson(p, 'POST', '/api/users', {
      body: { user: { username: 'alice', email: 'alice@jex.dev', password: 'secret-password' } },
    })
    const regJson = JSON.parse(reg.text) as { user: { username: string; email: string; token: string } }

    const badReg = await httpJson(p, 'POST', '/api/users', {
      body: { user: { username: 'a', email: 'not-an-email', password: '123' } },
    })

    const login = await httpJson(p, 'POST', '/api/users/login', {
      body: { user: { email: 'alice@jex.dev', password: 'secret-password' } },
    })
    const loginJson = JSON.parse(login.text) as { user: { token: string } }
    const token = loginJson.user.token

    const me = await httpJson(p, 'PUT', '/api/user', {
      token,
      body: { user: { bio: 'Native TS engineer' } },
    })
    const meJson = JSON.parse(me.text) as { user: { bio: string } }

    const created = await httpJson(p, 'POST', '/api/articles', {
      token,
      body: {
        article: {
          title: 'Hello Hono on Jex',
          description: 'Layered backend compiled cleanly.',
          body: 'Zero shim SQLite + Zod + Crypto + Hono.',
          tagList: ['zig', 'hono', 'zig'],
        },
      },
    })
    const createdJson = JSON.parse(created.text) as {
      article: { slug: string; tagList: string[]; favoritesCount: number }
    }
    const slug = createdJson.article.slug

    const listRes = await httpJson(p, 'GET', '/api/articles?tag=zig')
    const listJson = JSON.parse(listRes.text) as { articlesCount: number }
    const etagVal = listRes.headers.get('etag') ?? ''
    const notMod = await httpJson(p, 'GET', '/api/articles?tag=zig', { ifNoneMatch: etagVal })

    const fav = await httpJson(p, 'POST', '/api/articles/' + slug + '/favorite', { token })
    const favJson = JSON.parse(fav.text) as {
      article: { favorited: boolean; favoritesCount: number }
    }

    const commentCreate = await httpJson(p, 'POST', '/api/articles/' + slug + '/comments', {
      token,
      body: { comment: { body: 'First native comment' } },
    })
    const commentJson = JSON.parse(commentCreate.text) as { comment: { id: number } }
    const commentsList = await httpJson(p, 'GET', '/api/articles/' + slug + '/comments')
    const commentsListJson = JSON.parse(commentsList.text) as { comments: { body: string }[] }
    const commentDel = await httpJson(
      p,
      'DELETE',
      '/api/articles/' + slug + '/comments/' + commentJson.comment.id,
      { token },
    )
    const tagsRes = await httpJson(p, 'GET', '/api/tags')
    const tagsJson = JSON.parse(tagsRes.text) as { tags: string[] }
    const stopRes = await httpJson(p, 'GET', '/__shutdown')

    const summary = {
      registerStatus: reg.status,
      registerUser: regJson.user.username,
      runtimeHeader: reg.headers.get('x-runtime'),
      zodRejectStatus: badReg.status,
      loginStatus: login.status,
      updateBio: meJson.user.bio,
      articleSlug: slug,
      articleTags: createdJson.article.tagList,
      listCount: listJson.articlesCount,
      etagPresent: etagVal.length > 0,
      etag304Status: notMod.status,
      favorited: favJson.article.favorited,
      favoritesCount: favJson.article.favoritesCount,
      commentCountBeforeDelete: commentsListJson.comments.length,
      commentDeleteStatus: commentDel.status,
      tags: tagsJson.tags,
      shutdownStatus: stopRes.status,
    }
    console.log(JSON.stringify(summary))
  } finally {
    closeActiveServer()
  }
}

async function main(): Promise<void> {
  const args = process.argv.slice(2)
  const serveIdx = args.indexOf('--serve')
  if (serveIdx !== -1 && serveIdx + 1 < args.length) {
    const port = Number.parseInt(args[serveIdx + 1], 10)
    if (!Number.isFinite(port) || port <= 0) {
      throw new Error('invalid --serve port')
    }
    const listeningPort = await startHttpServer(port, true)
    console.log('LISTENING ' + listeningPort)
    return
  }
  await runSelfTest()
}

main()
