import crypto from 'node:crypto'
import http from 'node:http'
import http2 from 'node:http2'
import https from 'node:https'
import tls from 'node:tls'

const CERT_PEM =
  '-----BEGIN CERTIFICATE-----\n' +
  'MIIC1DCCAbygAwIBAgIBATANBgkqhkiG9w0BAQsFADAUMRIwEAYDVQQDDAlsb2Nh\n' +
  'bGhvc3QwIBcNMjQwMTAxMDAwMDAwWhgPMjA5OTAxMDEwMDAwMDBaMBQxEjAQBgNV\n' +
  'BAMMCWxvY2FsaG9zdDCCASIwDQYJKoZIhvcNAQEBBQADggEPADCCAQoCggEBANg9\n' +
  'AY5i8eALQzySuCbka+Zom/Enh6o6ln+Xk8nnYA04V4ltIEuD4wXo/ruzWKfRVSN0\n' +
  'Bc4hajIfs203N038vfdBXrmdbRcSHw7FuhQH5A6zMiBhSgEJB8ewhPbEhp7zrpBH\n' +
  'N10aRwCoPp+Y/niyIaBH0b+ZuOLwJTlIRaCaZ2h+D/Krx2xF47dKCTBN47VWNwuV\n' +
  'uPyKav9uprrtyuGxJrFVoCNNaJatsBu6h0bRO3Kh72AUjIupH31lOE5pplf779CO\n' +
  'NlSv3upKFYbMrwS7mznryeNbY5d6mgNwh5bzFScmJ7xDBmWlLuXVF5HavcBnJiGV\n' +
  'sQH9MSI038CJqp72FjECAwEAAaMvMC0wDwYDVR0TAQH/BAUwAwEB/zAaBgNVHREE\n' +
  'EzARgglsb2NhbGhvc3SHBH8AAAEwDQYJKoZIhvcNAQELBQADggEBADn+C/2/z66s\n' +
  '60cavW4c/ua4tdrVQRlAPta9mbijs4dYDRCIA8Zxzf/rguHFTCbAwD6p9yl3x3ns\n' +
  'xc+7ag6Y2bBacz9CMXoYrDGvGtM/M0x8+cPzSNHb1ZQlr2LNVpuM0yXtq1RiWdBc\n' +
  'qx2eilJjOiavvEf0c9Y2piDNd3xoJXVClbvZfQCv28aM+ig98gOs1m1DM8Cj/rw4\n' +
  'cNhEH6/dla7hPjM8tJHAqKg6uA6p+VHl8VSzF68X2NniYFaVuFif+p5IeKPLkfXQ\n' +
  'RRtxINP9w13HYlDXjMbR2hE9G4q7D5bMYC1a96QOKK28kJEQ03vT/NGlmhl+/bb4\n' +
  'eC97GY1hLIE=\n' +
  '-----END CERTIFICATE-----\n'

const KEY_PEM =
  '-----BEGIN PRIVATE KEY-----\n' +
  'MIIEvAIBADANBgkqhkiG9w0BAQEFAASCBKYwggSiAgEAAoIBAQDYPQGOYvHgC0M8\n' +
  'krgm5GvmaJvxJ4eqOpZ/l5PJ52ANOFeJbSBLg+MF6P67s1in0VUjdAXOIWoyH7Nt\n' +
  'NzdN/L33QV65nW0XEh8OxboUB+QOszIgYUoBCQfHsIT2xIae866QRzddGkcAqD6f\n' +
  'mP54siGgR9G/mbji8CU5SEWgmmdofg/yq8dsReO3SgkwTeO1VjcLlbj8imr/bqa6\n' +
  '7crhsSaxVaAjTWiWrbAbuodG0Ttyoe9gFIyLqR99ZThOaaZX++/QjjZUr97qShWG\n' +
  'zK8Eu5s568njW2OXepoDcIeW8xUnJie8QwZlpS7l1ReR2r3AZyYhlbEB/TEiNN/A\n' +
  'iaqe9hYxAgMBAAECggEALmL54jxOBECOQiB8QhWWovT2XOdctjL+xWyz/qg0hel7\n' +
  '98ZR2vk2Gna2rHfG8SsZ/zK8qxEmeY2s3SUu5zssWi3q/tjrRbt0r6PRbMobjV66\n' +
  'BlGwgSPZiCgRAem7Mj52iEtKsF16dUTiODTnA+e8iGhXsaktjPs0lQLwssjknXim\n' +
  'MJ5SYqrQmnJLNUGPPc2zL089zhiSqe/IOJ9m+dydydfuOikOMNH+hJL9YqRPp6PQ\n' +
  'VCOlTy8tWW5jto3AW1psxR/FNXaJd4I6miUPjtAMd2J+pwdKyi4076g5lKd1rsXp\n' +
  'Qcj8/9aD1UIjKNLIyXY7R//JlD9Q90iL9mAcXRRV1QKBgQD/5g+/USc3LyXlgsI2\n' +
  '3z53QxmB0tRBBjg5Z17VFKKN+SzP9VslxTrO1BLJcmtEoW0su+IOZW/MKT5o43QG\n' +
  'fXGDgZGFPywH5iWOu3K5XGMx2awZXBu+wk/b3QHrGCcHI/Uu8icPtwW6b/u8h83h\n' +
  'rcAJLEcClised1AuAHjV+AGH5QKBgQDYUuyr5hc3hMUPrbtf2+Xmwo4Mpa2cJnIL\n' +
  'xZU0Q2EeTbQwwWHDiZPseQsUG4Uu4UbAbgi9YlsYEtzDl4cCVQw50DHqf46TWFRu\n' +
  '5Z2H1vDme/NNBe6FK/iDzQfUQklu7DR0LTtNGiFci+tUZxZNwOuFYmXkaBSbFv4c\n' +
  'K99hA91YXQKBgBGSJnqog9zSK/P6aoOCCLP/s3yqkVB1sN6gLm7LH+5HscAFxOBv\n' +
  'Dn6tKS0T4jGwM+Lic78xT9/g5RwmogzgCC9Tcj6H++n+741Babs4kMcXfy2umWkb\n' +
  'xof+QOd3nRZsbaVvkycNFiObFNn5KTXZzFnU5HtU/Fj3MFY4ShPHF7PRAoGAMeyp\n' +
  'bF602v5MUHsC9HOWknQyPl76O0BwL6FQ9vfZ8RlzzZDD1FHrDrc8xE45pYEeSAjd\n' +
  'AYAyj9LCmm1dHj+si6ct7fW0XPMUwWdCvPfxLvBKTWtiCeAFAb4O4YDO28etr2ZE\n' +
  '+l1ed7JfBGKqNhWhBW6ZH2aZ4tUinjPN4OD4c40CgYAbA995s/UGSFcue9b1mfIy\n' +
  'LQVHU4DoBQYIK0SeNR9dE6B0tLikYuwHSSoyYXYP0lh82UGlQBB/PbBcbJNW+JqZ\n' +
  'pVpORUX4yC/w7/KqszbwZvGCGQ62TkjnZIpmmasN4YR6oQCmqUl0by35+ua0eBh3\n' +
  'zJWvvQFTjVsp/HtLMHaj8A==\n' +
  '-----END PRIVATE KEY-----\n'

async function testRsa(): Promise<string> {
  const { publicKey, privateKey } = crypto.generateKeyPairSync('rsa', {
    modulusLength: 1024,
    publicExponent: 65537,
  })
  const det: any = publicKey.asymmetricKeyDetails
  const spkiPem = publicKey.export({ type: 'spki', format: 'pem' }) as string
  const pkcs1Pub = publicKey.export({ type: 'pkcs1', format: 'pem' }) as string
  const pkcs8Pem = privateKey.export({ type: 'pkcs8', format: 'pem' }) as string
  const pkcs1Priv = privateKey.export({ type: 'pkcs1', format: 'pem' }) as string
  const pub2 = crypto.createPublicKey(pkcs1Pub)
  const priv2 = crypto.createPrivateKey(pkcs1Priv)
  const pubFromPriv = crypto.createPublicKey(priv2)
  const ctOaep = crypto.publicEncrypt(
    { key: pub2, oaepHash: 'sha256', oaepLabel: Buffer.from('lbl') },
    Buffer.from('secret-oaep'),
  )
  const ptOaep = crypto
    .privateDecrypt(
      { key: priv2, oaepHash: 'sha256', oaepLabel: Buffer.from('lbl') },
      ctOaep,
    )
    .toString()
  const ctPkcs1 = crypto.publicEncrypt(
    { key: spkiPem, padding: crypto.constants.RSA_PKCS1_PADDING },
    Buffer.from('secret-pkcs1'),
  )
  const ptPkcs1 = crypto
    .privateDecrypt({ key: pkcs8Pem, padding: crypto.constants.RSA_PKCS1_PADDING }, ctPkcs1)
    .toString()
  const pe = crypto.privateEncrypt(privateKey, Buffer.from('priv-enc'))
  const pd = crypto.publicDecrypt(pubFromPriv, pe).toString()

  const s1 = crypto.sign('sha256', Buffer.from('hello'), privateKey)
  const v1 = crypto.verify('sha256', Buffer.from('hello'), pub2, s1)
  const v1Bad = crypto.verify('sha256', Buffer.from('tamper'), pub2, s1)
  const pssSig = crypto.sign('sha256', Buffer.from('pss-data'), {
    key: privateKey,
    padding: crypto.constants.RSA_PKCS1_PSS_PADDING,
    saltLength: crypto.constants.RSA_PSS_SALTLEN_DIGEST,
  })
  const pssOk = crypto.verify(
    'sha256',
    Buffer.from('pss-data'),
    {
      key: publicKey,
      padding: crypto.constants.RSA_PKCS1_PSS_PADDING,
      saltLength: crypto.constants.RSA_PSS_SALTLEN_DIGEST,
    },
    pssSig,
  )
  const signer = crypto.createSign('SHA256')
  signer.update('stream-rsa')
  const stSig = signer.sign(privateKey)
  const verifier = crypto.createVerify('SHA256')
  verifier.update('stream-rsa')
  const stOk = verifier.verify(publicKey, stSig)

  const asyncRes = await new Promise<string>((resolve, reject) => {
    crypto.generateKeyPair('rsa-pss', { modulusLength: 1024 }, (err: any, pub: any, priv: any) => {
      if (err) reject(err)
      else resolve(`${pub.asymmetricKeyType}:${priv.asymmetricKeyType}`)
    })
  })
  const x509 = new crypto.X509Certificate(CERT_PEM)
  return [
    publicKey.asymmetricKeyType,
    det.modulusLength,
    det.publicExponent.toString(),
    spkiPem.startsWith('-----BEGIN PUBLIC KEY-----'),
    pkcs1Pub.startsWith('-----BEGIN RSA PUBLIC KEY-----'),
    pkcs8Pem.startsWith('-----BEGIN PRIVATE KEY-----'),
    pkcs1Priv.startsWith('-----BEGIN RSA PRIVATE KEY-----'),
    ptOaep,
    ptPkcs1,
    pd,
    v1,
    v1Bad,
    pssOk,
    stOk,
    asyncRes,
    x509.verify(x509.publicKey),
  ].join('|')
}

async function testTlsServer(): Promise<string> {
  const srv = tls.createServer({ key: KEY_PEM, cert: CERT_PEM }, (sock: any) => {
    sock.setEncoding('utf8')
    let buf = ''
    sock.on('data', (chunk: any) => {
      buf += chunk
      if (buf.includes('\n')) sock.end(`echo:${buf.trim()}`)
    })
  })
  const isSrv = srv instanceof tls.Server
  await new Promise<void>((r) => srv.listen(0, '127.0.0.1', () => r()))
  const addr: any = srv.address()
  const reply = await new Promise<string>((resolve, reject) => {
    const cli = tls.connect({
      host: '127.0.0.1',
      port: addr.port,
      ca: CERT_PEM,
      servername: 'localhost',
    })
    cli.setEncoding('utf8')
    cli.on('secureConnect', () => {
      cli.write('ping-tls\n')
    })
    let out = ''
    cli.on('data', (c: any) => {
      out += c
    })
    cli.on('end', () => resolve(`${cli.authorized}|${out}`))
    cli.on('error', reject)
  })
  await new Promise<void>((r) => srv.close(() => r()))
  return `${isSrv}|${reply}`
}

async function testHttpsServer(): Promise<string> {
  const srv = https.createServer({ key: KEY_PEM, cert: CERT_PEM }, (req: any, res: any) => {
    let body = ''
    req.on('data', (c: any) => {
      body += c.toString()
    })
    req.on('end', () => {
      res.writeHead(201, { 'x-echo': req.headers['x-in'] || '' })
      res.end(`${req.method}:${req.url}:${body}`)
    })
  })
  const inst = `${srv instanceof https.Server}|${srv instanceof http.Server}`
  await new Promise<void>((r) => srv.listen(0, '127.0.0.1', () => r()))
  const addr: any = srv.address()
  const r1 = await new Promise<string>((resolve, reject) => {
    const req = https.request(
      {
        host: '127.0.0.1',
        port: addr.port,
        path: '/item',
        method: 'POST',
        headers: { 'x-in': 'ok42' },
        ca: CERT_PEM,
      },
      (res: any) => {
        let b = ''
        res.on('data', (c: any) => {
          b += c.toString()
        })
        res.on('end', () => resolve(`${res.statusCode}|${res.headers['x-echo']}|${b}`))
      },
    )
    req.on('error', reject)
    req.end('payload')
  })
  const r2 = await new Promise<string>((resolve, reject) => {
    https
      .get({ host: '127.0.0.1', port: addr.port, path: '/unauth', rejectUnauthorized: false }, (res: any) => {
        let b = ''
        res.on('data', (c: any) => {
          b += c.toString()
        })
        res.on('end', () => resolve(`${res.statusCode}|${b}`))
      })
      .on('error', reject)
  })
  await new Promise<void>((r) => srv.close(() => r()))
  return `${inst}|${r1}|${r2}`
}

async function testHttp2(): Promise<string> {
  // 1) Cleartext h2c with GET + POST body
  const s1 = http2.createServer()
  s1.on('stream', (stream: any, headers: any) => {
    let body = ''
    stream.on('data', (c: any) => {
      body += c.toString()
    })
    stream.on('end', () => {
      stream.respond({ ':status': 200, 'x-method': headers[':method'] })
      stream.end(`${headers[':path']}:${body}`)
    })
  })
  await new Promise<void>((r) => s1.listen(0, '127.0.0.1', () => r()))
  const a1: any = s1.address()
  const c1 = http2.connect(`http://127.0.0.1:${a1.port}`)
  const g1 = await new Promise<string>((resolve, reject) => {
    const req = c1.request({ ':path': '/get1' })
    let st = 0
    let data = ''
    req.on('response', (h: any) => {
      st = h[':status']
    })
    req.on('data', (c: any) => {
      data += c.toString()
    })
    req.on('end', () => resolve(`${st}:${data}`))
    req.on('error', reject)
  })
  const p1 = await new Promise<string>((resolve, reject) => {
    const req = c1.request({ ':method': 'POST', ':path': '/post1' })
    let st = 0
    let xm = ''
    let data = ''
    req.on('response', (h: any) => {
      st = h[':status']
      xm = h['x-method']
    })
    req.on('data', (c: any) => {
      data += c.toString()
    })
    req.on('end', () => resolve(`${st}:${xm}:${data}`))
    req.on('error', reject)
    req.write('part1-')
    req.end('part2')
  })
  await new Promise<void>((r) => c1.close(() => r()))
  await new Promise<void>((r) => s1.close(() => r()))

  // 2) Secure HTTP/2 over TLS + ALPN h2
  const s2 = http2.createSecureServer({ key: KEY_PEM, cert: CERT_PEM })
  s2.on('stream', (stream: any, headers: any) => {
    stream.respond({ ':status': 200, 'x-tls': 'yes' })
    stream.end(`sec:${headers[':path']}`)
  })
  await new Promise<void>((r) => s2.listen(0, '127.0.0.1', () => r()))
  const a2: any = s2.address()
  const c2 = http2.connect(`https://127.0.0.1:${a2.port}`, { ca: CERT_PEM })
  const sec = await new Promise<string>((resolve, reject) => {
    const req = c2.request({ ':path': '/secure' })
    let st = 0
    let xt = ''
    let data = ''
    req.on('response', (h: any) => {
      st = h[':status']
      xt = h['x-tls']
    })
    req.on('data', (c: any) => {
      data += c.toString()
    })
    req.on('end', () => resolve(`${st}:${xt}:${data}`))
    req.on('error', reject)
  })
  await new Promise<void>((r) => c2.close(() => r()))
  await new Promise<void>((r) => s2.close(() => r()))

  const defs = http2.getDefaultSettings()
  return `${http2.constants.HTTP2_HEADER_STATUS}|${http2.constants.HTTP_STATUS_OK}|${defs.initialWindowSize}|${g1}|${p1}|${sec}`
}

const rounds = process.argv[2] === 'long' ? 3 : 1
let rsaOut = ''
let tlsOut = ''
let httpsOut = ''
let h2Out = ''
for (let i = 0; i < rounds; i++) {
  rsaOut = await testRsa()
  tlsOut = await testTlsServer()
  httpsOut = await testHttpsServer()
  h2Out = await testHttp2()
}
console.log(rsaOut)
console.log(tlsOut)
console.log(httpsOut)
console.log(h2Out)
