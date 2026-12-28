import assert from 'node:assert/strict'
import { lower } from '../src/frontend.ts'
import type { RunnerHooks } from './runner.ts'

function stage3RejectTests() {
  const noArcRejects: [string, RegExp][] = [
    ["import fs from 'node:fs'; fs.readFile('a', () => {})", /callback fs APIs require ARC/],
    ["import fs from 'node:fs'; fs.writeFile('a', 'b', () => {})", /callback fs APIs require ARC/],
    ["import fs from 'node:fs'; fs.stat('a', () => {})", /callback fs APIs require ARC/],
    ["import fs from 'node:fs'; fs.open('a', 'r', () => {})", /callback fs APIs require ARC/],
    ["import fs from 'node:fs'; fs.cp('a', 'b', () => {})", /callback fs APIs require ARC/],
    [
      "import { exec } from 'node:child_process'; exec('echo hi', () => {})",
      /child_process\.exec requires ARC/,
    ],
    [
      "import { execFile } from 'node:child_process'; execFile('cmd', [], () => {})",
      /child_process\.execFile requires ARC/,
    ],
    ["import zlib from 'node:zlib'; zlib.gzip('a', () => {})", /callback zlib APIs require ARC/],
    [
      "import zlib from 'node:zlib'; zlib.zstdCompress('a', () => {})",
      /callback zlib APIs require ARC/,
    ],
    [
      "import crypto from 'node:crypto'; crypto.pbkdf2('p', 's', 1, 8, 'sha256', () => {})",
      /node:crypto async requires ARC/,
    ],
    [
      "import crypto from 'node:crypto'; crypto.scrypt('p', 's', 8, () => {})",
      /node:crypto async requires ARC/,
    ],
    [
      "import crypto from 'node:crypto'; crypto.hkdf('sha256', 'k', 's', 'i', 8, () => {})",
      /node:crypto async requires ARC/,
    ],
    [
      "import crypto from 'node:crypto'; crypto.randomFill(Buffer.alloc(4), () => {})",
      /node:crypto async requires ARC/,
    ],
    [
      "import crypto from 'node:crypto'; crypto.generateKey('aes', { length: 128 }, () => {})",
      /node:crypto async requires ARC/,
    ],
    [
      "import crypto from 'node:crypto'; crypto.generateKeyPair('ed25519', () => {})",
      /node:crypto async requires ARC/,
    ],
    [
      "import crypto from 'node:crypto'; crypto.generatePrime(32, () => {})",
      /node:crypto async requires ARC/,
    ],
    [
      "import crypto from 'node:crypto'; crypto.checkPrime(17n, () => {})",
      /node:crypto async requires ARC/,
    ],
    [
      "import crypto from 'node:crypto'; crypto.createECDH('prime256v1')",
      /crypto ECDH requires ARC/,
    ],
    [
      "import crypto from 'node:crypto'; crypto.getDiffieHellman('modp1')",
      /crypto DiffieHellman requires ARC/,
    ],
    [
      "import crypto from 'node:crypto'; crypto.createDiffieHellman(64)",
      /crypto DiffieHellman requires ARC/,
    ],
    [
      'crypto.subtle.wrapKey("raw", null, null, { name: "AES-GCM" })',
      /WebCrypto subtle requires ARC/,
    ],
    [
      'crypto.subtle.unwrapKey("raw", null, null, { name: "AES-GCM" }, { name: "AES-GCM" }, true, [])',
      /WebCrypto subtle requires ARC/,
    ],
  ]
  for (const [code, pattern] of noArcRejects) {
    assert.throws(() => lower('noarc-29.ts', code, { noArc: true }), pattern)
  }

  const invalid = [
    "import crypto from 'node:crypto'; crypto.X509Certificate('pem')",
    "import { X509Certificate } from 'node:crypto'; X509Certificate('pem')",
    "import crypto from 'node:crypto'; crypto.ECDH.unknown()",
    "import crypto from 'node:crypto'; crypto.KeyObject.unknown()",
  ]
  for (const code of invalid) {
    assert.throws(() => lower('invalid-29.ts', code), /invalid-29\.ts:\d+:\d+/)
  }
}

export function stage3ApiTests({ compare, checkCollections }: RunnerHooks) {
  stage3RejectTests()
  compare('examples/async-fs-crypto-zstd.ts')
  checkCollections('tests/fixtures/async-fs-cp-zlib-29.ts', [], [[], ['long']])
  checkCollections('tests/fixtures/crypto-29.ts', [], [[], ['long']])
  for (const flags of [[], ['--no-arc']]) {
    checkCollections('tests/fixtures/crypto-zlib-29-noarc.ts', flags, [[]])
  }
}
