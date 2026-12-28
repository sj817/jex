import crypto from 'node:crypto'
import http2 from 'node:http2'

function runOnce() {
  const { publicKey, privateKey } = crypto.generateKeyPairSync('rsa', { modulusLength: 1024 })
  const spki = publicKey.export({ type: 'spki', format: 'pem' }) as string
  const pkcs8 = privateKey.export({ type: 'pkcs8', format: 'pem' }) as string
  const p2 = crypto.createPublicKey(spki)
  const k2 = crypto.createPrivateKey(pkcs8)
  const ct = crypto.publicEncrypt(p2, Buffer.from('noarc-rsa'))
  const pt = crypto.privateDecrypt(k2, ct).toString()
  const pe = crypto.privateEncrypt(k2, Buffer.from('noarc-pe'))
  const pd = crypto.publicDecrypt(p2, pe).toString()
  const sig = crypto.sign('sha256', Buffer.from('noarc-sig'), k2)
  const ok = crypto.verify('sha256', Buffer.from('noarc-sig'), p2, sig)
  const defs = http2.getDefaultSettings()
  return [
    publicKey.asymmetricKeyType,
    pt,
    pd,
    ok,
    http2.constants.HTTP2_HEADER_STATUS,
    http2.constants.NGHTTP2_NO_ERROR,
    defs.headerTableSize,
    defs.initialWindowSize,
  ].join('|')
}

const rounds = process.argv[2] === 'long' ? 3 : 1
let out = ''
for (let i = 0; i < rounds; i++) out = runOnce()
console.log(out)
