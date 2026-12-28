// Native HTTP loopback server + fetch client example.
import http from 'node:http'

const who = process.argv[2] ?? 'Jex'

const server = http.createServer((req, res) => {
  if (req.url === '/hello') {
    res.writeHead(200, { 'content-type': 'text/plain', 'x-server': 'jex-native' })
    res.end(`hello ${who}`)
    return
  }
  if (req.url === '/redirect') {
    res.writeHead(302, { location: '/hello' })
    res.end()
    return
  }
  if (req.url === '/echo' && req.method === 'POST') {
    let body = ''
    req.on('data', (chunk: Buffer) => {
      body += chunk.toString('utf8')
    })
    req.on('end', () => {
      const parsed = JSON.parse(body)
      res.setHeader('content-type', 'application/json')
      res.statusCode = 201
      res.end(JSON.stringify({ echoed: parsed.msg, agent: req.headers['x-agent'] }))
    })
    return
  }
  res.writeHead(404)
  res.end('not found')
})

server.listen(0, '127.0.0.1', async () => {
  const addr: any = server.address()
  const base = `http://127.0.0.1:${addr.port}`
  try {
    const r1 = await fetch(`${base}/redirect`)
    const t1 = await r1.text()
    const r2 = await fetch(`${base}/echo`, {
      method: 'POST',
      headers: { 'content-type': 'application/json', 'x-agent': 'jex' },
      body: JSON.stringify({ msg: `hi ${who}` }),
    })
    const j2: any = await r2.json()
    console.log(
      'http',
      r1.status,
      r1.ok,
      r1.redirected,
      r1.headers.get('x-server'),
      t1,
      r2.status,
      j2.echoed,
      j2.agent,
    )
  } finally {
    server.close()
  }
})
