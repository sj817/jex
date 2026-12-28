import crypto from 'node:crypto'
import posix from 'node:path/posix'
import win32 from 'node:path/win32'
import types from 'node:util/types'

function testAsymEd25519() {
  const kp = crypto.generateKeyPairSync('ed25519')
  const spkiDer = kp.publicKey.export({ format: 'der', type: 'spki' }) as Buffer
  const pkcs8Der = kp.privateKey.export({ format: 'der', type: 'pkcs8' }) as Buffer
  const pubPem = kp.publicKey.export({ format: 'pem', type: 'spki' }) as string
  const privPem = kp.privateKey.export({ format: 'pem', type: 'pkcs8' }) as string

  const rePub = crypto.createPublicKey(pubPem)
  const rePriv = crypto.createPrivateKey(privPem)
  const fromPriv = crypto.createPublicKey(kp.privateKey)
  const fromDerPub = crypto.createPublicKey({ key: spkiDer, format: 'der', type: 'spki' })
  const fromDerPriv = crypto.createPrivateKey({ key: pkcs8Der, format: 'der', type: 'pkcs8' })

  const msg = Buffer.from('native ed25519 message')
  const sig = crypto.sign(null, msg, kp.privateKey)
  const sig2 = crypto.sign(null, msg, rePriv)
  const sig3 = crypto.sign(null, msg, fromDerPriv)

  console.log(
    'ed-kp',
    kp.publicKey.type,
    kp.publicKey.asymmetricKeyType,
    kp.privateKey.type,
    spkiDer.length,
    pkcs8Der.length,
    pubPem.includes('BEGIN PUBLIC KEY'),
    privPem.includes('BEGIN PRIVATE KEY'),
  )
  console.log(
    'ed-sig',
    sig.length,
    sig.equals(sig2),
    sig.equals(sig3),
    crypto.verify(null, msg, kp.publicKey, sig),
    crypto.verify(null, msg, rePub, sig),
    crypto.verify(null, msg, fromPriv, sig),
    crypto.verify(null, msg, fromDerPub, sig),
    crypto.verify(null, Buffer.from('tampered'), kp.publicKey, sig),
  )

  const encKp = crypto.generateKeyPairSync('ed25519', {
    publicKeyEncoding: { type: 'spki', format: 'pem' },
    privateKeyEncoding: { type: 'pkcs8', format: 'pem' },
  })
  const encSig = crypto.sign(null, 'pem-inline', encKp.privateKey)
  console.log(
    'ed-enc',
    typeof encKp.publicKey === 'string',
    typeof encKp.privateKey === 'string',
    crypto.verify(null, 'pem-inline', encKp.publicKey, encSig),
  )
}

function testSubpathModules() {
  console.log(
    'subpaths',
    posix.sep,
    posix.join('a', 'b', '..', 'c'),
    win32.sep,
    win32.basename('C:\\dir\\file.txt'),
    types.isDate(new Date(0)),
    types.isMap(new Map()),
    types.isUint8Array(new Uint8Array(2)),
    types.isArrayBuffer(new ArrayBuffer(2)),
  )
}

if (process.argv[2] === 'long') {
  let acc = 0
  for (let i = 0; i < 120; i++) {
    const kp = crypto.generateKeyPairSync('ed25519')
    const msg = `item-${i}`
    const sig = crypto.sign(null, msg, kp.privateKey)
    if (crypto.verify(null, msg, kp.publicKey, sig)) acc += 1
    if (types.isUint8Array(sig)) acc += posix.join('x', 'y').length
  }
  console.log('long', acc)
} else {
  testAsymEd25519()
  testSubpathModules()
}
