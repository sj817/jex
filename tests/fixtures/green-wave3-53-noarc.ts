// Stage 25 Wave-3 --no-arc parity test: crypto.parsePKCS12 (real OpenSSL PBES2 Ed25519 bundle).
import crypto, { X509Certificate } from 'node:crypto'

const P12_B64 =
  'MIIDhgIBAzCCAzwGCSqGSIb3DQEHAaCCAy0EggMpMIIDJTCCAioGCSqGSIb3DQEHBqCCAhswggIXAgEAMIICEAYJKoZIhvcNAQcBMF8GCSqGSIb3DQEFDTBSMDEGCSqGSIb3DQEFDDAkBBDh1Zio7hW32+sprHEnkaHBAgIIADAMBggqhkiG9w0CCQUAMB0GCWCGSAFlAwQBKgQQRJKOJhjlqHLnh1VJbhr4s4CCAaCsWtOpYoe+Vi0J/EvC539b4r2/O2uWtYwxqyhSetK5P1PRrbo3cJgKcBguN/FZKibtJRCFKAidezGFHH9brsXGCVJAhNQHCEezO2sHZ7bVGJv87bPAwBWHRl8fZNXotzC0UopCiuTl3bMaus2ij8Ge4NQHRaQ/UMTiHp3/LEhR4A+Fh7ilLk5X2i/cYurTvUcyc5zqla8inWWQB45vTwAh5/H01dOK5vgA4twz0ehCuP9uvKc8PRy+4QO3R13j3678dz1fsJrThL9isK6+u+ryp23amXr3PaRV/lvZw+hfZfP177oIdkPD6yQmVwIE6H/VWEbuhuc450ESwl1Uvp/dA0OgdTANa0s6u8I0S8+ZSKWYEQdC6ZH83Af84baClwnUyx+n9dsw+Bwq05h0FSdZKeL4eFz5uZPXBNJrjlXIV/bhjZhlbLqUKj7TYLUjRqghg54yzqiLBYDtOTPo//6I1HdgX23/KNznNCr8u0c1vfCIjv7ZHWUVulOrPIej512S7YoEmBe9Yi0iCtNlcuDLssvBBsyHNF1uiVKuWxkwIjCB9AYJKoZIhvcNAQcBoIHmBIHjMIHgMIHdBgsqhkiG9w0BDAoBAqCBpjCBozBfBgkqhkiG9w0BBQ0wUjAxBgkqhkiG9w0BBQwwJAQQtKgyQERBd6+NFFzsDyZ3bAICCAAwDAYIKoZIhvcNAgkFADAdBglghkgBZQMEASoEEG94XSo7E1DNXtkfoTLi0iUEQNxxTLr3b7WRuI0+i3vFmrsSXQCSACXAnIC29mzoZkte8WlldjOwVIp4BbybOKp5WaI6vUoy7jd9J96kb6a1VWoxJTAjBgkqhkiG9w0BCRUxFgQUa7Xjq0V0w9xMBQ3nFQs0RWNG/LgwQTAxMA0GCWCGSAFlAwQCAQUABCBMxi0UnbgZq8A2pN6b5KwJg5ELHzvkxPvjXYCZsIKvzAQIeKXFuR6+QKACAggA'

const rounds = process.argv[2] === 'long' ? 5 : 1
let out = ''
for (let i = 0; i < rounds; i++) {
  const buf = Buffer.from(P12_B64, 'base64')
  const parsed = (crypto as any).parsePKCS12(buf, { passphrase: 'jex53' })
  const data = Buffer.from('noarc-p12')
  const sig = crypto.sign(null, data, parsed.privateKey)
  const ok = crypto.verify(null, data, parsed.certificate.publicKey, sig)
  let badCode = ''
  try {
    ;(crypto as any).parsePKCS12(buf, { passphrase: 'bad' })
  } catch (e: any) {
    badCode = e.code
  }
  out = `${parsed.privateKey.asymmetricKeyType}|${parsed.certificate instanceof X509Certificate}|${parsed.additionalCertificates.length}|${ok}|${badCode}`
}
console.log(out)
