import crypto from 'node:crypto'
import http2 from 'node:http2'
import https from 'node:https'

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

async function main() {
  const { publicKey, privateKey } = crypto.generateKeyPairSync('rsa', { modulusLength: 1024 })
  const ct = crypto.publicEncrypt(publicKey, Buffer.from('hello-rsa'))
  const pt = crypto.privateDecrypt(privateKey, ct).toString()
  const sig = crypto.sign('sha256', Buffer.from('jex-msg'), privateKey)
  const ok = crypto.verify('sha256', Buffer.from('jex-msg'), publicKey, sig)

  const hs = https.createServer({ key: KEY_PEM, cert: CERT_PEM }, (req: any, res: any) => {
    res.writeHead(200, { 'x-via': 'https-native' })
    res.end(`https:${req.url}`)
  })
  await new Promise<void>((r) => hs.listen(0, '127.0.0.1', () => r()))
  const hAddr: any = hs.address()
  const httpsRes = await new Promise<string>((resolve, reject) => {
    https
      .get({ host: '127.0.0.1', port: hAddr.port, path: '/hello', ca: CERT_PEM }, (res: any) => {
        let body = ''
        res.on('data', (c: any) => {
          body += c.toString()
        })
        res.on('end', () => resolve(`${res.statusCode}|${res.headers['x-via']}|${body}`))
      })
      .on('error', reject)
  })
  await new Promise<void>((r) => hs.close(() => r()))

  const h2s = http2.createSecureServer({ key: KEY_PEM, cert: CERT_PEM })
  h2s.on('stream', (stream: any, headers: any) => {
    stream.respond({ ':status': 200, 'x-proto': 'h2' })
    stream.end(`h2:${headers[':path']}`)
  })
  await new Promise<void>((r) => h2s.listen(0, '127.0.0.1', () => r()))
  const h2Addr: any = h2s.address()
  const client = http2.connect(`https://127.0.0.1:${h2Addr.port}`, { ca: CERT_PEM })
  const h2Res = await new Promise<string>((resolve, reject) => {
    const req = client.request({ ':path': '/stream' })
    let st = 0
    let xp = ''
    let body = ''
    req.on('response', (h: any) => {
      st = h[':status']
      xp = h['x-proto']
    })
    req.on('data', (c: any) => {
      body += c.toString()
    })
    req.on('end', () => resolve(`${st}|${xp}|${body}`))
    req.on('error', reject)
  })
  await new Promise<void>((r) => client.close(() => r()))
  await new Promise<void>((r) => h2s.close(() => r()))

  console.log(`RSA=${pt}:${ok} HTTPS=${httpsRes} H2=${h2Res}`)
}

await main()
