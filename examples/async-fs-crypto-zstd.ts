import { exec } from 'node:child_process'
import crypto from 'node:crypto'
import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'
import zlib from 'node:zlib'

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

async function demoFsAndCp(): Promise<void> {
  const dir = await new Promise<string>((resolve, reject) => {
    fs.mkdtemp(path.join(os.tmpdir(), 'jex-ex29-'), (err, d) => (err ? reject(err) : resolve(d)))
  })
  try {
    const file = path.join(dir, 'note.txt')
    await new Promise<void>((resolve, reject) => {
      fs.writeFile(file, 'hello-cb-fs', (err) => (err ? reject(err) : resolve()))
    })
    const text = await new Promise<string>((resolve, reject) => {
      fs.readFile(file, 'utf8', (err, data) => (err ? reject(err) : resolve(data)))
    })
    const out = await new Promise<string>((resolve, reject) => {
      exec('echo jex-exec-ok', (err, stdout) => (err ? reject(err) : resolve(stdout.trim())))
    })
    console.log('fs+cp:', text, out)
  } finally {
    await new Promise<void>((resolve, reject) => {
      fs.rm(dir, { recursive: true, force: true }, (err) => (err ? reject(err) : resolve()))
    })
  }
}

async function demoZstdAndCrypto(): Promise<void> {
  const src = Buffer.from('zstd-native-demo-'.repeat(8))
  const z = zlib.zstdCompressSync(src)
  const back = zlib.zstdDecompressSync(z)

  const key = Buffer.from('0123456789abcdef01234567')
  const iv = Buffer.from('0102030405060708090a0b0c')
  const enc = crypto.createCipheriv('aes-192-gcm', key, iv)
  const ct = Buffer.concat([enc.update('aes192-ok', 'utf8'), enc.final()])
  const tag = enc.getAuthTag()
  const dec = crypto.createDecipheriv('aes-192-gcm', key, iv)
  dec.setAuthTag(tag)
  const plain = Buffer.concat([dec.update(ct), dec.final()]).toString('utf8')

  const alice = crypto.createECDH('prime256v1')
  const bob = crypto.createECDH('prime256v1')
  const aPub = alice.generateKeys()
  const bPub = bob.generateKeys()
  const s1 = alice.computeSecret(bPub)
  const s2 = bob.computeSecret(aPub)
  const cert = new crypto.X509Certificate(TEST_CERT_PEM)
  const prime = crypto.generatePrimeSync(48, { bigint: true })

  const wrapKey = await crypto.subtle.generateKey({ name: 'AES-GCM', length: 192 }, true, [
    'wrapKey',
    'unwrapKey',
  ])
  const inner = await crypto.subtle.generateKey({ name: 'AES-GCM', length: 128 }, true, [
    'encrypt',
    'decrypt',
  ])
  const wrapped = await crypto.subtle.wrapKey('raw', inner, wrapKey, { name: 'AES-GCM', iv })
  const unwrapped = await crypto.subtle.unwrapKey(
    'raw',
    wrapped,
    wrapKey,
    { name: 'AES-GCM', iv },
    { name: 'AES-GCM', length: 128 },
    true,
    ['encrypt'],
  )
  const rawA = Buffer.from(await crypto.subtle.exportKey('raw', inner))
  const rawB = Buffer.from(await crypto.subtle.exportKey('raw', unwrapped))

  console.log(
    'zstd+crypto:',
    back.equals(src),
    plain,
    s1.equals(s2),
    cert.ca,
    cert.verify(cert.publicKey),
    crypto.checkPrimeSync(prime),
    rawA.equals(rawB),
  )
}

async function main() {
  await demoFsAndCp()
  await demoZstdAndCrypto()
}

main()
