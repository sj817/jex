import crypto from 'node:crypto'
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

function runZstd() {
  const src = Buffer.from('noarc-zstd-check-'.repeat(6))
  const z = zlib.zstdCompressSync(src)
  const d = zlib.zstdDecompressSync(z)
  console.log('zstd-noarc:', d.equals(src))
}

function runPrimeAndKey() {
  const p = crypto.generatePrimeSync(40, { bigint: true })
  const k1 = crypto.createSecretKey(Buffer.from('0123456789abcdef'))
  const k2 = crypto.createSecretKey(Buffer.from('0123456789abcdef'))
  const k3 = crypto.createSecretKey(Buffer.from('fedcba9876543210'))
  console.log(
    'prime-key-noarc:',
    typeof p,
    crypto.checkPrimeSync(p),
    crypto.checkPrimeSync(99n),
    k1.equals(k2),
    k1.equals(k3),
  )
}

function runX509() {
  const cert = new crypto.X509Certificate(TEST_CERT_PEM)
  console.log(
    'x509-noarc:',
    cert instanceof crypto.X509Certificate,
    cert.serialNumber,
    cert.ca,
    cert.verify(cert.publicKey),
    cert.checkIssued(cert),
  )
}

runZstd()
runPrimeAndKey()
runX509()
