import constants, { EACCES, ENOENT, F_OK, R_OK, SIGINT, TLS1_3_VERSION } from 'node:constants'
import crypto from 'node:crypto'
import fs from 'node:fs'
import { constants as fspConstants } from 'node:fs/promises'
import mod from 'node:module'
import os from 'node:os'
import tls from 'node:tls'
import wt from 'node:worker_threads'
import zlib from 'node:zlib'

function testDomException() {
  const def = new DOMException()
  const ab = new DOMException('stopped', 'AbortError')
  const dc = new DOMException('bad clone', 'DataCloneError')
  const to = new DOMException('slow', 'TimeoutError')
  const syn = new DOMException('syntax', 'SyntaxError')
  const ns = new DOMException('no', 'NotSupportedError')
  const custom = new DOMException('msg', 'MyError')
  const sigReason = AbortSignal.abort().reason
  const cloned = structuredClone(syn)

  let atobIsDom = false
  try {
    atob('!!!')
  } catch (e) {
    atobIsDom = e instanceof DOMException && e instanceof Error && (e as any).code === 5
  }

  console.log(
    'dom',
    def.name,
    def.message === '',
    def.code,
    ab.code,
    dc.code,
    to.code,
    syn.code,
    ns.code,
    custom.code,
    ab instanceof DOMException,
    ab instanceof Error,
    sigReason instanceof DOMException,
    cloned instanceof DOMException,
    cloned.name === 'SyntaxError',
    atobIsDom,
  )
}

function testConstants() {
  const fsOk =
    fs.constants.F_OK === 0 &&
    fs.constants.R_OK === 4 &&
    fs.constants.W_OK === 2 &&
    fs.constants.X_OK === 1 &&
    fs.constants.COPYFILE_EXCL === 1 &&
    fspConstants.F_OK === fs.constants.F_OK &&
    F_OK === 0 &&
    R_OK === 4
  const osOk =
    os.constants.priority.PRIORITY_LOW === 19 &&
    os.constants.priority.PRIORITY_NORMAL === 0 &&
    os.constants.priority.PRIORITY_HIGHEST === -20 &&
    os.constants.signals.SIGINT === 2 &&
    os.constants.signals.SIGTERM === 15 &&
    os.constants.errno.ENOENT === ENOENT &&
    os.constants.errno.EACCES === EACCES &&
    constants.SIGINT === SIGINT &&
    constants.ENOENT === ENOENT
  const zOk =
    zlib.constants.Z_NO_FLUSH === 0 &&
    zlib.constants.Z_OK === 0 &&
    zlib.constants.Z_DATA_ERROR === -3 &&
    zlib.constants.Z_BEST_COMPRESSION === 9 &&
    zlib.constants.Z_DEFAULT_COMPRESSION === -1
  const cOk =
    crypto.constants.TLS1_2_VERSION === 0x0303 &&
    crypto.constants.TLS1_3_VERSION === 0x0304 &&
    crypto.constants.TLS1_3_VERSION === TLS1_3_VERSION &&
    crypto.constants.RSA_PKCS1_PADDING === 1 &&
    crypto.constants.RSA_PKCS1_OAEP_PADDING === 4
  const metaOk =
    wt.isMainThread === true &&
    wt.threadId === 0 &&
    tls.DEFAULT_MIN_VERSION === 'TLSv1.2' &&
    tls.DEFAULT_MAX_VERSION === 'TLSv1.3' &&
    Array.isArray(tls.rootCertificates) &&
    tls.rootCertificates.length > 0 &&
    tls.rootCertificates[0].startsWith('-----BEGIN CERTIFICATE-----') &&
    mod.isBuiltin('node:test') === true &&
    mod.isBuiltin('test') === false &&
    mod.builtinModules.includes('node:test') === true
  console.log('consts', fsOk, osOk, zOk, cOk, metaOk)
}

function testEcCurve(curve: string, hash: string, expectedDetails: string, ieeeLen: number) {
  const kp = crypto.generateKeyPairSync('ec', { namedCurve: curve })
  const pubPem = kp.publicKey.export({ format: 'pem', type: 'spki' })
  const privPem = kp.privateKey.export({ format: 'pem', type: 'pkcs8' })
  const pubDer = kp.publicKey.export({ format: 'der', type: 'spki' })
  const privDer = kp.privateKey.export({ format: 'der', type: 'pkcs8' })
  const pub2 = crypto.createPublicKey(pubPem)
  const priv2 = crypto.createPrivateKey({ key: privDer, format: 'der', type: 'pkcs8' })
  const pubFromPriv = crypto.createPublicKey(privPem)

  const msg = `ec-${curve}-payload`
  const sigDer = crypto.sign(hash, msg, priv2)
  const sigIeee = crypto.sign(hash, msg, { key: kp.privateKey, dsaEncoding: 'ieee-p1363' })
  const okDer = crypto.verify(hash, msg, pub2, sigDer)
  const okFromPriv = crypto.verify(hash, msg, pubFromPriv, sigDer)
  const okIeee = crypto.verify(hash, msg, { key: pubDer, format: 'der', type: 'spki', dsaEncoding: 'ieee-p1363' }, sigIeee)
  const badVerify = crypto.verify(hash, `${msg}!`, pub2, sigDer)

  console.log(
    curve,
    kp.publicKey.asymmetricKeyType,
    kp.publicKey.asymmetricKeyDetails.namedCurve === expectedDetails,
    sigIeee.length === ieeeLen,
    okDer,
    okFromPriv,
    okIeee,
    badVerify,
  )
}

function testDiffieHellman() {
  const x1 = crypto.generateKeyPairSync('x25519')
  const x2 = crypto.generateKeyPairSync('x25519')
  const x1PubPem = x1.publicKey.export({ format: 'pem', type: 'spki' })
  const x1PrivDer = x1.privateKey.export({ format: 'der', type: 'pkcs8' })
  const s1 = crypto.diffieHellman({
    privateKey: crypto.createPrivateKey({ key: x1PrivDer, format: 'der', type: 'pkcs8' }),
    publicKey: x2.publicKey,
  })
  const s2 = crypto.diffieHellman({
    privateKey: x2.privateKey,
    publicKey: crypto.createPublicKey(x1PubPem),
  })
  const ec1 = crypto.generateKeyPairSync('ec', { namedCurve: 'P-256' })
  const ec2 = crypto.generateKeyPairSync('ec', { namedCurve: 'P-256' })
  const e1 = crypto.diffieHellman({ privateKey: ec1.privateKey, publicKey: ec2.publicKey })
  const e2 = crypto.diffieHellman({ privateKey: ec2.privateKey, publicKey: ec1.publicKey })
  console.log('dh', x1.publicKey.asymmetricKeyType, s1.length, s1.equals(s2), e1.length, e1.equals(e2))
}

function runLong() {
  let okCount = 0
  for (let i = 0; i < 60; i++) {
    const e = new DOMException(`m${i}`, 'AbortError')
    const x = crypto.generateKeyPairSync('x25519')
    const y = crypto.generateKeyPairSync('x25519')
    const a = crypto.diffieHellman({ privateKey: x.privateKey, publicKey: y.publicKey })
    const b = crypto.diffieHellman({ privateKey: y.privateKey, publicKey: x.publicKey })
    if (e.code === 20 && a.equals(b) && fs.constants.F_OK === 0) okCount++
  }
  console.log('long', okCount)
}

testDomException()
testConstants()
testEcCurve('P-256', 'sha256', 'prime256v1', 64)
testEcCurve('P-384', 'sha384', 'secp384r1', 96)
testDiffieHellman()
if (process.argv[2] === 'long') runLong()
