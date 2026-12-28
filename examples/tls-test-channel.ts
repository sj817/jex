import constants from 'node:constants'
import crypto from 'node:crypto'
import fs from 'node:fs'
import os from 'node:os'
import tls from 'node:tls'
import workerThreads from 'node:worker_threads'
import zlib from 'node:zlib'

async function main() {
  const label = process.argv[2] ?? 'Jex'
  const err = new DOMException('aborted by user', 'AbortError')
  console.log(
    'dom',
    err.name,
    err.message,
    err.code,
    err instanceof DOMException,
    err instanceof Error,
  )

  console.log(
    'consts',
    fs.constants.F_OK,
    os.constants.priority.PRIORITY_NORMAL,
    zlib.constants.Z_DEFAULT_COMPRESSION,
    crypto.constants.TLS1_3_VERSION,
    constants.SIGINT === os.constants.signals.SIGINT,
  )

  const ec = crypto.generateKeyPairSync('ec', { namedCurve: 'P-256' })
  const sig = crypto.sign('sha256', label, ec.privateKey)
  const ecOk = crypto.verify('sha256', label, ec.publicKey, sig)

  const alice = crypto.generateKeyPairSync('x25519')
  const bob = crypto.generateKeyPairSync('x25519')
  const s1 = crypto.diffieHellman({ privateKey: alice.privateKey, publicKey: bob.publicKey })
  const s2 = crypto.diffieHellman({ privateKey: bob.privateKey, publicKey: alice.publicKey })
  console.log('asym', ec.publicKey.asymmetricKeyType, ecOk, s1.length, s1.equals(s2))

  const wEc = await crypto.subtle.generateKey({ name: 'ECDSA', namedCurve: 'P-256' }, true, [
    'sign',
    'verify',
  ])
  const msgBytes = new TextEncoder().encode(label)
  const wSig = await crypto.subtle.sign({ name: 'ECDSA', hash: 'SHA-256' }, wEc.privateKey, msgBytes)
  const wOk = await crypto.subtle.verify(
    { name: 'ECDSA', hash: 'SHA-256' },
    wEc.publicKey,
    wSig,
    msgBytes,
  )
  console.log('subtle-ec', wSig.byteLength, wOk)

  const mc = new MessageChannel()
  const received = await new Promise<string>((resolve) => {
    mc.port2.onmessage = (ev: any) => {
      resolve(`${ev.type}:${ev.data.tag}:${ev.data.n}`)
    }
    mc.port1.postMessage({ tag: label, n: 42 })
  })
  mc.port1.close()
  mc.port2.close()
  console.log('channel', workerThreads.isMainThread, workerThreads.threadId, received)

  const hasRoots =
    Array.isArray(tls.rootCertificates) &&
    tls.rootCertificates.length > 0 &&
    tls.rootCertificates[0].startsWith('-----BEGIN CERTIFICATE-----')
  console.log('tls-meta', tls.DEFAULT_MIN_VERSION, tls.DEFAULT_MAX_VERSION, hasRoots)
}

main()
