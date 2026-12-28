// Full mutable Headers/Request/Response + loopback node:http server, fetch() and http.request/get (ARC only).
import http from 'node:http'

const mode = process.argv[2]

async function runTests() {
  // 1. Mutable Headers + Request/Response body consumption (text/json/bytes/clone/bodyUsed).
  const h = new Headers({ 'X-One': '1' })
  h.append('x-one', '2')
  h.append('Set-Cookie', 'c1=a')
  h.append('set-cookie', 'c2=b')
  h.set('x-two', 'val')
  h.delete('x-one')
  const rJson = Response.json({ a: 1, b: 'hi' })
  const rClone = rJson.clone()
  const jVal: any = await rJson.json()
  const usedErr = await rJson.text().then(
    () => 'ok',
    (e: any) => e.name,
  )
  const bVal = await rClone.bytes()
  const reqBody = new Request('https://example.com/u', {
    method: 'POST',
    body: new URLSearchParams({ k: 'v' }),
  })
  const reqText = await reqBody.text()

  console.log(
    'mut-web',
    h.has('x-one'),
    h.get('x-two'),
    h.getSetCookie().join(';'),
    jVal.a,
    jVal.b,
    rJson.bodyUsed,
    usedErr,
    bVal instanceof Uint8Array,
    bVal.length,
    reqBody.headers.get('content-type'),
    reqText,
  )

  // 2. Local loopback HTTP server.
  const server = http.createServer((req, res) => {
    if (req.url === '/get') {
      res.setHeader('X-Test', 'ok')
      const had = res.hasHeader('x-test')
      const got = res.getHeader('x-test')
      res.setHeader('X-Remove', 'bye')
      res.removeHeader('x-remove')
      res.statusCode = 200
      res.write('part1-')
      res.end(`part2:${had}:${got}:${res.hasHeader('x-remove')}`)
      return
    }
    if (req.url === '/post' && req.method === 'POST') {
      const chunks: Buffer[] = []
      req.on('data', (c: Buffer) => chunks.push(c))
      req.on('end', () => {
        const body = Buffer.concat(chunks).toString('utf8')
        res.writeHead(201, 'Created', { 'content-type': 'application/json' })
        res.end(
          JSON.stringify({
            method: req.method,
            ct: req.headers['content-type'],
            hdr: req.headers['x-in'],
            body,
          }),
        )
      })
      return
    }
    if (req.url === '/redir') {
      res.writeHead(302, { location: '/get' })
      res.end()
      return
    }
    if (req.url?.startsWith('/item/')) {
      res.writeHead(200, { 'content-type': 'text/plain' })
      res.end(req.url.slice(6))
      return
    }
    res.writeHead(404)
    res.end('miss')
  })

  await new Promise<void>((resolve) => {
    server.listen(0, '127.0.0.1', () => resolve())
  })
  const addr: any = server.address()
  const base = `http://127.0.0.1:${addr.port}`
  console.log('listen', server.listening, addr.address, addr.family, addr.port > 0)

  try {
    // 3. fetch() GET, POST, redirects (follow/manual/error), Request input, concurrent Promise.all.
    const f1 = await fetch(`${base}/get`)
    const t1 = await f1.text()

    const f2 = await fetch(`${base}/post`, {
      method: 'POST',
      headers: new Headers({ 'content-type': 'text/plain', 'x-in': 'native' }),
      body: Buffer.from('hello 世界'),
    })
    const j2: any = await f2.json()

    const fRedirFollow = await fetch(`${base}/redir`)
    const fRedirManual = await fetch(`${base}/redir`, { redirect: 'manual' })
    const fRedirErr = await fetch(`${base}/redir`, { redirect: 'error' }).then(
      () => 'ok',
      (e: any) => e.name,
    )
    const fBadUrl = await fetch('not-a-valid-url').then(
      () => 'ok',
      (e: any) => e.name,
    )
    const fReqObj = await fetch(new Request(`${base}/item/from-req`))
    const conc = await Promise.all([
      fetch(`${base}/item/a`).then((r) => r.text()),
      fetch(`${base}/item/b`).then((r) => r.text()),
      fetch(`${base}/item/c`).then((r) => r.text()),
    ])

    console.log(
      'fetch',
      f1.status,
      f1.headers.get('x-test'),
      t1,
      f2.status,
      j2.method,
      j2.ct,
      j2.hdr,
      j2.body,
      fRedirFollow.status,
      fRedirFollow.redirected,
      await fRedirFollow.text(),
      fRedirManual.status,
      fRedirManual.headers.get('location'),
      fRedirErr,
      fBadUrl,
      await fReqObj.text(),
      conc.join(','),
    )

    // 4. node:http client (http.get & http.request POST).
    const getRes = await new Promise<string>((resolve, reject) => {
      const req = http.get(`${base}/item/via-http-get`, (res: any) => {
        let out = ''
        res.on('data', (c: Buffer) => {
          out += c.toString('utf8')
        })
        res.on('end', () => resolve(`${res.statusCode}:${out}`))
      })
      req.on('error', reject)
    })

    const postRes = await new Promise<string>((resolve, reject) => {
      const req = http.request(
        {
          hostname: '127.0.0.1',
          port: addr.port,
          path: '/post',
          method: 'POST',
          headers: { 'content-type': 'text/plain', 'x-in': 'node-http' },
        },
        (res: any) => {
          let out = ''
          res.on('data', (c: Buffer) => {
            out += c.toString('utf8')
          })
          res.on('end', () => {
            const p = JSON.parse(out)
            resolve(`${res.statusCode}:${p.hdr}:${p.body}`)
          })
        },
      )
      req.on('error', reject)
      req.write('chunk1+')
      req.end('chunk2')
    })

    console.log('node-http', getRes, postRes)

    // 5. Loopback stress test (ARC zero-leak + thread cleanup verification).
    const rounds = mode === 'long' ? 80 : 10
    let sum = 0
    for (let i = 0; i < rounds; i++) {
      const r = await fetch(`${base}/item/${i}`)
      const txt = await r.text()
      sum += Number(txt)
    }
    console.log('stress', sum)
  } finally {
    await new Promise<void>((resolve) => {
      server.close(() => resolve())
    })
  }
  console.log('closed', server.listening)
}

runTests()
