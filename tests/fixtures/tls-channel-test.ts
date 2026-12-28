import { spawn } from 'node:child_process'
import crypto, { subtle as nodeSubtle } from 'node:crypto'
import tls from 'node:tls'
import wt from 'node:worker_threads'

const CERT_B64 =
  'MIIBXTCCAQOgAwIBAgIEAQIDBDAKBggqhkjOPQQDAjAUMRIwEAYDVQQDDAlsb2NhbGhvc3QwIhgPMjAyMDAxMDEwMDAwMDBaGA8yMDk5MTIzMTIzNTk1OVowFDESMBAGA1UEAwwJbG9jYWxob3N0MFkwEwYHKoZIzj0CAQYIKoZIzj0DAQcDQgAE55DZfMZk4Xmz/LbKZuLAsnrdhl1z95W2u2InFF24wdG7HdpnXj8FEo8W7dEq74C2/k2Nv+XPPofVSfFU27T9SqM/MD0wDwYDVR0TAQH/BAUwAwEB/zAOBgNVHQ8BAf8EBAMCAYYwGgYDVR0RBBMwEYIJbG9jYWxob3N0hwR/AAABMAoGCCqGSM49BAMCA0gAMEUCIQCp+aexVuE1IuYb03ENwx7Ke1aiJ5wQ33NkKycQcTJo4QIgROuXoM6ZBe0ZJdeNDLVCcpHf4IHBbiZjupEJViHPP0g='
const KEY_B64 =
  'MIGHAgEAMBMGByqGSM49AgEGCCqGSM49AwEHBG0wawIBAQQgPWpA1DM2hn6o0zL0EFyczjWcwq+5Uu9LYOeZroesJn+hRANCAATnkNl8xmThebP8tspm4sCyet2GXXP3lba7YicUXbjB0bsd2mdePwUSjxbt0SrvgLb+TY2/5c8+h9VJ8VTbtP1K'

function toPem(label: string, b64: string): string {
  return `-----BEGIN ${label}-----\n${b64}\n-----END ${label}-----\n`
}

async function testSubtleEcdsa(curve: string, hash: string, sigLen: number) {
  const kp = await crypto.subtle.generateKey({ name: 'ECDSA', namedCurve: curve }, true, [
    'sign',
    'verify',
  ])
  const rawPub = await crypto.subtle.exportKey('raw', kp.publicKey)
  const spki = await crypto.subtle.exportKey('spki', kp.publicKey)
  const pkcs8 = await crypto.subtle.exportKey('pkcs8', kp.privateKey)
  const jwkPriv = await crypto.subtle.exportKey('jwk', kp.privateKey)

  const impPub = await crypto.subtle.importKey(
    'raw',
    rawPub,
    { name: 'ECDSA', namedCurve: curve },
    true,
    ['verify'],
  )
  const impPubSpki = await crypto.subtle.importKey(
    'spki',
    spki,
    { name: 'ECDSA', namedCurve: curve },
    true,
    ['verify'],
  )
  const impPriv = await crypto.subtle.importKey(
    'pkcs8',
    pkcs8,
    { name: 'ECDSA', namedCurve: curve },
    true,
    ['sign'],
  )
  const impJwk = await crypto.subtle.importKey(
    'jwk',
    jwkPriv,
    { name: 'ECDSA', namedCurve: curve },
    true,
    ['sign'],
  )

  const msg = new TextEncoder().encode(`webcrypto-${curve}`)
  const sig1 = await crypto.subtle.sign({ name: 'ECDSA', hash }, impPriv, msg)
  const sig2 = await crypto.subtle.sign({ name: 'ECDSA', hash }, impJwk, msg)
  const ok1 = await crypto.subtle.verify({ name: 'ECDSA', hash }, impPub, sig1, msg)
  const ok2 = await crypto.subtle.verify({ name: 'ECDSA', hash }, impPubSpki, sig2, msg)
  const nodeVerify = crypto.verify(
    hash.toLowerCase().replace('-', ''),
    msg,
    { key: Buffer.from(spki), format: 'der', type: 'spki', dsaEncoding: 'ieee-p1363' },
    new Uint8Array(sig1),
  )
  console.log(
    `subtle-${curve}`,
    kp.publicKey instanceof CryptoKey,
    kp.publicKey.algorithm.namedCurve === curve,
    jwkPriv.kty === 'EC',
    sig1.byteLength === sigLen,
    ok1,
    ok2,
    nodeVerify,
  )
}

async function testSubtleX25519() {
  const a = await nodeSubtle.generateKey({ name: 'X25519' }, true, ['deriveBits', 'deriveKey'])
  const b = await nodeSubtle.generateKey({ name: 'X25519' }, true, ['deriveBits', 'deriveKey'])
  const bRaw = await nodeSubtle.exportKey('raw', b.publicKey)
  const bJwk = await nodeSubtle.exportKey('jwk', b.privateKey)
  const bPubImp = await nodeSubtle.importKey('raw', bRaw, { name: 'X25519' }, true, [])
  const bPrivImp = await nodeSubtle.importKey('jwk', bJwk, { name: 'X25519' }, true, [
    'deriveBits',
    'deriveKey',
  ])

  const bitsA = new Uint8Array(
    await nodeSubtle.deriveBits({ name: 'X25519', public: bPubImp }, a.privateKey, 256),
  )
  const bitsB = new Uint8Array(
    await nodeSubtle.deriveBits({ name: 'X25519', public: a.publicKey }, bPrivImp, 256),
  )
  const aesA = await nodeSubtle.deriveKey(
    { name: 'X25519', public: bPubImp },
    a.privateKey,
    { name: 'AES-GCM', length: 256 },
    false,
    ['encrypt'],
  )
  const aesB = await nodeSubtle.deriveKey(
    { name: 'X25519', public: a.publicKey },
    bPrivImp,
    { name: 'AES-GCM', length: 256 },
    false,
    ['decrypt'],
  )
  const iv = new Uint8Array([1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12])
  const ct = await nodeSubtle.encrypt(
    { name: 'AES-GCM', iv },
    aesA,
    new TextEncoder().encode('secret'),
  )
  const pt = new TextDecoder().decode(await nodeSubtle.decrypt({ name: 'AES-GCM', iv }, aesB, ct))
  console.log(
    'subtle-x25519',
    bRaw.byteLength,
    bJwk.crv === 'X25519',
    Buffer.from(bitsA).equals(Buffer.from(bitsB)),
    pt,
  )
}

async function testMessageChannel() {
  const mc = new MessageChannel()
  const wtMc = new wt.MessageChannel()
  const instOk =
    mc instanceof MessageChannel &&
    mc.port1 instanceof MessagePort &&
    mc.port1 instanceof EventTarget &&
    wtMc instanceof MessageChannel

  const orig = { arr: [1, 2], nested: { ok: true } }
  mc.port1.postMessage('queued-first')
  mc.port1.postMessage(orig)
  orig.arr[0] = 999

  const got = await new Promise<string>((resolve) => {
    let out = ''
    let count = 0
    mc.port2.onmessage = (ev: any) => {
      count++
      if (count === 1) {
        out = `${ev.type}:${ev.data}`
      } else {
        out = `${out}|${ev.data.arr[0]}:${ev.data.nested.ok}`
        resolve(out)
      }
    }
  })

  let cloneErrOk = false
  try {
    mc.port1.postMessage(() => 1)
  } catch (e) {
    cloneErrOk = e instanceof DOMException && (e as any).code === 25
  }
  mc.port1.close()
  mc.port2.close()

  const evGot = await new Promise<string>((resolve) => {
    wtMc.port2.addEventListener('message', (ev: any) => {
      resolve(`evt:${ev.data}`)
    })
    wtMc.port2.start()
    wtMc.port1.postMessage('started')
  })
  wtMc.port1.close()
  wtMc.port2.close()

  const eeMc = new MessageChannel()
  const eeGot = await new Promise<string>((resolve) => {
    eeMc.port2.on('message', (payload: any) => {
      resolve(`on:${payload.k}`)
    })
    eeMc.port1.postMessage({ k: 'node-style' })
  })
  eeMc.port1.close()
  eeMc.port2.close()
  console.log('mc', instOk, got, cloneErrOk, evGot, eeGot)
}

function tlsRoundtrip(
  port: number,
  opts: any,
  msg: string,
): Promise<{ auth: boolean; proto: string; data: string }> {
  return new Promise((resolve, reject) => {
    const sock = tls.connect({ host: '127.0.0.1', port, ...opts })
    sock.setEncoding('utf8')
    let buf = ''
    sock.on('secureConnect', () => {
      sock.write(msg)
      sock.end()
    })
    sock.on('data', (chunk: string) => {
      buf += chunk
    })
    sock.on('end', () => {
      resolve({
        auth: sock.authorized,
        proto: sock.getProtocol(),
        data: buf,
      })
    })
    sock.on('error', (err: any) => {
      reject(err)
    })
  })
}

async function testTlsAndWss() {
  const certPem = toPem('CERTIFICATE', CERT_B64)
  const srvScript = `
    const tls = require('node:tls');
    const cert = '-----BEGIN CERTIFICATE-----\\n${CERT_B64}\\n-----END CERTIFICATE-----\\n';
    const key = '-----BEGIN PRIVATE KEY-----\\n${KEY_B64}\\n-----END PRIVATE KEY-----\\n';
    let done = 0;
    const srv = tls.createServer({ cert, key }, (s) => {
      let data = '';
      s.on('data', (c) => { data += c.toString(); });
      s.on('end', () => { s.end('tls-echo:' + data); });
      s.on('error', () => {});
    });
    srv.on('tlsClientError', () => {});
    srv.listen(0, '127.0.0.1', () => {
      console.log('PORT:' + srv.address().port);
    });
    process.stdin.on('data', () => { srv.close(); process.exit(0); });
  `
  const child = spawn('node', ['-e', srvScript])
  const port = await new Promise<number>((resolve, reject) => {
    let out = ''
    child.stdout.on('data', (chunk: Buffer) => {
      out += chunk.toString('utf8')
      const idx = out.indexOf('PORT:')
      const nl = out.indexOf('\n', idx)
      if (idx >= 0 && nl > idx) resolve(Number(out.slice(idx + 5, nl).trim()))
    })
    child.on('error', (err: any) => reject(err))
  })

  try {
    const verified = await tlsRoundtrip(port, { servername: 'localhost', ca: certPem }, 'hello-ca')
    const insecure = await tlsRoundtrip(port, { rejectUnauthorized: false }, 'hello-insec')

    let rejectedBadCa = false
    try {
      await tlsRoundtrip(port, { servername: 'localhost', rejectUnauthorized: true }, 'should-fail')
    } catch (_e) {
      rejectedBadCa = true
    }

    const wssHandshakeAttempted = await new Promise<boolean>((resolve) => {
      const ws = new WebSocket(`wss://127.0.0.1:${port}/ws`)
      let sawErr = false
      ws.onerror = () => {
        sawErr = true
      }
      ws.onclose = () => {
        resolve(sawErr && ws.readyState === WebSocket.CLOSED)
      }
    })

    console.log(
      'tls',
      verified.auth,
      verified.proto.startsWith('TLSv1.'),
      verified.data,
      insecure.auth,
      insecure.data,
      rejectedBadCa,
      wssHandshakeAttempted,
    )
  } finally {
    child.kill()
  }
}

async function runLong() {
  let ok = 0
  for (let i = 0; i < 40; i++) {
    const mc = new MessageChannel()
    const got = await new Promise<number>((resolve) => {
      mc.port2.onmessage = (ev: any) => resolve(ev.data)
      mc.port1.postMessage(i)
    })
    mc.port1.close()
    mc.port2.close()
    if (got === i) ok++
  }
  console.log('long-mc', ok)
}

async function main() {
  await testSubtleEcdsa('P-256', 'SHA-256', 64)
  await testSubtleEcdsa('P-384', 'SHA-384', 96)
  await testSubtleX25519()
  await testMessageChannel()
  await testTlsAndWss()
  if (process.argv[2] === 'long') await runLong()
}

main()
