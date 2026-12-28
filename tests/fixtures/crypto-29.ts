import crypto from 'node:crypto'

const TEST_CERT_PEM = [
  '-----BEGIN CERTIFICATE-----',
  'MIIBJjCB2aADAgECAgQBAgMEMAUGAytlcDAxMQswCQYDVQQGEwJVUzEMMAoGA1UE',
  'CgwDSmV4MRQwEgYDVQQDDAtKZXggVGVzdCBDQTAeFw0yNTAxMDEwMDAwMDBaFw0z',
  'NTAxMDEwMDAwMDBaMDExCzAJBgNVBAYTAlVTMQwwCgYDVQQKDANKZXgxFDASBgNV',
  'BAMMC0pleCBUZXN0IENBMCowBQYDK2VwAyEAebVWLo/mVPlAeLES6KmLp5AfhTrm',
  'lb7X4OORC60ElmSjEzARMA8GA1UdEwEB/wQFMAMBAf8wBQYDK2VwA0EA9z14EjAj',
  'BWCGKvAnLz2hpfpuAYc2OnuLW5OICRid0E/erTz22KDDtxJZFsek1TYZvTsdrOec',
  '+gNRohq4sJzKDA==',
  '-----END CERTIFICATE-----',
  '',
].join('\n')

function cb1<T>(fn: (cb: (err: any, val?: T) => void) => void): Promise<T> {
  return new Promise<T>((resolve, reject) => {
    fn((err: any, val: any) => {
      if (err) reject(err)
      else resolve(val as T)
    })
  })
}

async function testAes192(): Promise<void> {
  const key = Buffer.from('00112233445566778899aabbccddeeff0123456789abcdef', 'hex')
  const iv16 = Buffer.from('0102030405060708090a0b0c0d0e0f10', 'hex')
  const iv12 = Buffer.from('0102030405060708090a0b0c', 'hex')
  const msg = 'AES-192-FIPS-197-test-payload!'

  const cbcE = crypto.createCipheriv('aes-192-cbc', key, iv16)
  const cbcCt = Buffer.concat([cbcE.update(msg, 'utf8'), cbcE.final()])
  const cbcD = crypto.createDecipheriv('aes-192-cbc', key, iv16)
  const cbcPt = Buffer.concat([cbcD.update(cbcCt), cbcD.final()]).toString('utf8')

  const ctrE = crypto.createCipheriv('aes-192-ctr', key, iv16)
  const ctrCt = Buffer.concat([ctrE.update(msg, 'utf8'), ctrE.final()])
  const ctrD = crypto.createDecipheriv('aes-192-ctr', key, iv16)
  const ctrPt = Buffer.concat([ctrD.update(ctrCt), ctrD.final()]).toString('utf8')

  const ecbE = crypto.createCipheriv('aes-192-ecb', key, null)
  const ecbCt = Buffer.concat([ecbE.update(msg, 'utf8'), ecbE.final()])
  const ecbD = crypto.createDecipheriv('aes-192-ecb', key, null)
  const ecbPt = Buffer.concat([ecbD.update(ecbCt), ecbD.final()]).toString('utf8')

  const gcmE = crypto.createCipheriv('aes-192-gcm', key, iv12)
  gcmE.setAAD(Buffer.from('aad192'))
  const gcmCt = Buffer.concat([gcmE.update(msg, 'utf8'), gcmE.final()])
  const tag = gcmE.getAuthTag()
  const gcmD = crypto.createDecipheriv('aes-192-gcm', key, iv12)
  gcmD.setAAD(Buffer.from('aad192'))
  gcmD.setAuthTag(tag)
  const gcmPt = Buffer.concat([gcmD.update(gcmCt), gcmD.final()]).toString('utf8')

  const wKey = await crypto.subtle.importKey('raw', key, { name: 'AES-GCM' }, true, [
    'encrypt',
    'decrypt',
  ])
  const wJwk: any = await crypto.subtle.exportKey('jwk', wKey)
  const wCt = await crypto.subtle.encrypt({ name: 'AES-GCM', iv: iv12 }, wKey, Buffer.from(msg))
  const wPt = Buffer.from(
    await crypto.subtle.decrypt({ name: 'AES-GCM', iv: iv12 }, wKey, wCt),
  ).toString('utf8')

  const ciphers = crypto.getCiphers()
  console.log(
    'aes192:',
    cbcCt.toString('hex').slice(0, 16),
    cbcPt === msg,
    ctrCt.toString('hex').slice(0, 16),
    ctrPt === msg,
    ecbCt.toString('hex').slice(0, 16),
    ecbPt === msg,
    gcmCt.toString('hex').slice(0, 16),
    tag.toString('hex').slice(0, 16),
    gcmPt === msg,
    wJwk.alg,
    wPt === msg,
    ciphers.includes('aes-192-gcm'),
  )
}

async function testAsyncCrypto(): Promise<void> {
  const dk1 = await cb1<Buffer>((cb) => crypto.pbkdf2('pass', 'salt', 100, 16, 'sha256', cb))
  const dk1s = crypto.pbkdf2Sync('pass', 'salt', 100, 16, 'sha256')
  const dk2 = await cb1<Buffer>((cb) => crypto.scrypt('pass', 'salt', 16, { N: 16, r: 1, p: 1 }, cb))
  const dk2s = crypto.scryptSync('pass', 'salt', 16, { N: 16, r: 1, p: 1 })
  const dk3 = await cb1<ArrayBuffer>((cb) => crypto.hkdf('sha256', 'ikm', 'salt', 'info', 16, cb))
  const dk3s = crypto.hkdfSync('sha256', 'ikm', 'salt', 'info', 16)
  const rb = await cb1<Buffer>((cb) => crypto.randomBytes(12, cb))
  const rfBuf = Buffer.alloc(12)
  const rf = await cb1<Buffer>((cb) => crypto.randomFill(rfBuf, cb))
  const gk = await cb1<any>((cb) => crypto.generateKey('aes', { length: 192 }, cb))
  const kp = await new Promise<string>((resolve, reject) => {
    crypto.generateKeyPair('ed25519', (err: any, pub: any, priv: any) => {
      if (err) reject(err)
      else resolve(`${pub.type}:${priv.type}:${pub.asymmetricKeyType}`)
    })
  })
  const ap = await cb1<bigint>((cb) => crypto.generatePrime(48, { bigint: true }, cb))
  const isP = await cb1<boolean>((cb) => crypto.checkPrime(ap, cb))
  const notP = await cb1<boolean>((cb) => crypto.checkPrime(100n, cb))
  console.log(
    'async-crypto:',
    dk1.equals(dk1s),
    dk2.equals(dk2s),
    Buffer.from(dk3).equals(Buffer.from(dk3s)),
    rb.length,
    rf === rfBuf,
    gk.symmetricKeySize,
    kp,
    typeof ap,
    isP,
    notP,
  )
}

async function testEcdhDhPrimeX509(): Promise<void> {
  const a256 = crypto.createECDH('prime256v1')
  const b256 = crypto.createECDH('prime256v1')
  const aPub = a256.generateKeys()
  const bPub = b256.generateKeys(undefined, 'compressed')
  const s1 = a256.computeSecret(bPub)
  const s2 = b256.computeSecret(aPub)
  const aComp = crypto.ECDH.convertKey(aPub, 'prime256v1', undefined, undefined, 'compressed')
  const aUncomp = crypto.ECDH.convertKey(aComp, 'prime256v1', undefined, undefined, 'uncompressed')
  const aClone = crypto.createECDH('prime256v1')
  aClone.setPrivateKey(a256.getPrivateKey())
  const s3 = aClone.computeSecret(bPub)

  const a384 = crypto.createECDH('secp384r1')
  const b384 = crypto.createECDH('secp384r1')
  const a384Pub = a384.generateKeys()
  const b384Pub = b384.generateKeys()
  const s384a = a384.computeSecret(b384Pub)
  const s384b = b384.computeSecret(a384Pub)

  const dh1 = crypto.getDiffieHellman('modp1')
  const dh2 = crypto.getDiffieHellman('modp1')
  const dhp1 = dh1.generateKeys()
  const dhp2 = dh2.generateKeys()
  const dhs1 = dh1.computeSecret(dhp2)
  const dhs2 = dh2.computeSecret(dhp1)
  const dhCustom = crypto.createDiffieHellman(dh1.getPrime(), dh1.getGenerator())
  dhCustom.setPrivateKey(dh1.getPrivateKey())
  dhCustom.setPublicKey(dh1.getPublicKey())
  const dhs3 = dhCustom.computeSecret(dhp2)

  const pBuf = crypto.generatePrimeSync(48)
  const pSafe = crypto.generatePrimeSync(32, { bigint: true, safe: true })
  const k1 = crypto.createSecretKey(Buffer.from('0123456789abcdef'))
  const k2 = crypto.createSecretKey(Buffer.from('0123456789abcdef'))
  const k3 = crypto.createSecretKey(Buffer.from('fedcba9876543210'))
  const wk = await crypto.subtle.importKey(
    'raw',
    Buffer.from('0123456789abcdef'),
    { name: 'AES-GCM' },
    true,
    ['encrypt'],
  )
  const kFrom = crypto.KeyObject.from(wk)

  const cert = new crypto.X509Certificate(TEST_CERT_PEM)
  const certDer = new crypto.X509Certificate(cert.raw)
  const otherPair = crypto.generateKeyPairSync('ed25519')
  console.log(
    'ecdh-dh-x509:',
    s1.equals(s2),
    s1.equals(s3),
    aUncomp.equals(aPub),
    s384a.length,
    s384a.equals(s384b),
    dh1.getPrime().length,
    dhs1.equals(dhs2),
    dhs1.equals(dhs3),
    crypto.checkPrimeSync(pBuf),
    crypto.checkPrimeSync(pSafe),
    crypto.checkPrimeSync((pSafe - 1n) / 2n),
    k1.equals(k2),
    k1.equals(k3),
    kFrom.equals(k1),
    cert instanceof crypto.X509Certificate,
    cert.subject === certDer.subject,
    cert.issuer,
    cert.serialNumber,
    cert.validFrom,
    cert.validTo,
    cert.ca,
    cert.fingerprint,
    cert.fingerprint256,
    cert.verify(cert.publicKey),
    cert.verify(otherPair.publicKey),
    cert.checkIssued(certDer),
    JSON.stringify(cert) === JSON.stringify(cert.toString()),
  )
}

async function testWebCryptoEcdhAndWrap(): Promise<void> {
  const p256A: any = await crypto.subtle.generateKey({ name: 'ECDH', namedCurve: 'P-256' }, true, [
    'deriveBits',
    'deriveKey',
  ])
  const p256B: any = await crypto.subtle.generateKey({ name: 'ECDH', namedCurve: 'P-256' }, true, [
    'deriveBits',
    'deriveKey',
  ])
  const bitsA = Buffer.from(
    await crypto.subtle.deriveBits({ name: 'ECDH', public: p256B.publicKey }, p256A.privateKey, 256),
  )
  const bitsB = Buffer.from(
    await crypto.subtle.deriveBits({ name: 'ECDH', public: p256A.publicKey }, p256B.privateKey, 256),
  )
  const pubRaw = await crypto.subtle.exportKey('raw', p256B.publicKey)
  const pubImp = await crypto.subtle.importKey(
    'raw',
    pubRaw,
    { name: 'ECDH', namedCurve: 'P-256' },
    true,
    [],
  )
  const bitsC = Buffer.from(
    await crypto.subtle.deriveBits({ name: 'ECDH', public: pubImp }, p256A.privateKey, 256),
  )
  const privJwk = await crypto.subtle.exportKey('jwk', p256A.privateKey)
  const privImp = await crypto.subtle.importKey(
    'jwk',
    privJwk,
    { name: 'ECDH', namedCurve: 'P-256' },
    true,
    ['deriveBits'],
  )
  const bitsD = Buffer.from(
    await crypto.subtle.deriveBits({ name: 'ECDH', public: p256B.publicKey }, privImp, 256),
  )
  const p384A: any = await crypto.subtle.generateKey({ name: 'ECDH', namedCurve: 'P-384' }, true, [
    'deriveBits',
  ])
  const p384B: any = await crypto.subtle.generateKey({ name: 'ECDH', namedCurve: 'P-384' }, true, [
    'deriveBits',
  ])
  const b384A = Buffer.from(
    await crypto.subtle.deriveBits({ name: 'ECDH', public: p384B.publicKey }, p384A.privateKey, 384),
  )
  const b384B = Buffer.from(
    await crypto.subtle.deriveBits({ name: 'ECDH', public: p384A.publicKey }, p384B.privateKey, 384),
  )

  const iv = Buffer.from('101112131415161718191a1b', 'hex')
  const kek = await crypto.subtle.generateKey({ name: 'AES-GCM', length: 192 }, true, [
    'wrapKey',
    'unwrapKey',
  ])
  const target = await crypto.subtle.generateKey({ name: 'AES-GCM', length: 256 }, true, [
    'encrypt',
    'decrypt',
  ])
  const wrappedRaw = await crypto.subtle.wrapKey('raw', target, kek, { name: 'AES-GCM', iv })
  const unwrappedRaw = await crypto.subtle.unwrapKey(
    'raw',
    wrappedRaw,
    kek,
    { name: 'AES-GCM', iv },
    { name: 'AES-GCM', length: 256 },
    true,
    ['encrypt', 'decrypt'],
  )
  const wrappedJwk = await crypto.subtle.wrapKey('jwk', target, kek, { name: 'AES-GCM', iv })
  const unwrappedJwk = await crypto.subtle.unwrapKey(
    'jwk',
    wrappedJwk,
    kek,
    { name: 'AES-GCM', iv },
    { name: 'AES-GCM', length: 256 },
    true,
    ['encrypt', 'decrypt'],
  )
  const origBytes = Buffer.from(await crypto.subtle.exportKey('raw', target))
  const rawBytes = Buffer.from(await crypto.subtle.exportKey('raw', unwrappedRaw))
  const jwkBytes = Buffer.from(await crypto.subtle.exportKey('raw', unwrappedJwk))

  console.log(
    'webcrypto-29:',
    bitsA.length,
    bitsA.equals(bitsB),
    bitsA.equals(bitsC),
    bitsA.equals(bitsD),
    b384A.length,
    b384A.equals(b384B),
    origBytes.equals(rawBytes),
    origBytes.equals(jwkBytes),
  )
}

async function stressCrypto(): Promise<void> {
  const key = Buffer.from('00112233445566778899aabbccddeeff0123456789abcdef', 'hex')
  const iv = Buffer.from('0102030405060708090a0b0c', 'hex')
  let count = 0
  for (let i = 0; i < 200; i++) {
    const c = crypto.createCipheriv('aes-192-gcm', key, iv)
    const ct = Buffer.concat([c.update('stress'), c.final()])
    const tag = c.getAuthTag()
    const d = crypto.createDecipheriv('aes-192-gcm', key, iv)
    d.setAuthTag(tag)
    const pt = Buffer.concat([d.update(ct), d.final()]).toString('utf8')
    if (pt === 'stress') count++
  }
  for (let i = 0; i < 50; i++) {
    const cert = new crypto.X509Certificate(TEST_CERT_PEM)
    if (cert.ca && cert.verify(cert.publicKey)) count++
  }
  console.log('crypto-stress:', count)
}

async function main() {
  await testAes192()
  await testAsyncCrypto()
  await testEcdhDhPrimeX509()
  await testWebCryptoEcdhAndWrap()
  if (process.argv[2] === 'long') await stressCrypto()
}

main()
