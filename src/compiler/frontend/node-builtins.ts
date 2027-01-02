import type { Node } from 'oxc-parser'
import type { IR } from '../midend/ir.ts'
import type { Binding, BuiltinFnBinding, Exports } from './modules.ts'
import { resolveExtraBuiltinModule } from './node-builtins-extra.ts'
import { makeFsModule, makeFsPromisesExports } from './node-builtins-fs.ts'
import { makeProcessModule } from './node-builtins-proc.ts'
import type { ScopeEnv } from './scope.ts'

export {
  isProcessEnvMember,
  lowerProcessCall,
  lowerProcessMember,
  materializeNamespace,
} from './lower-process.ts'

function fnBinding(
  op: string,
  arity: number,
  throws = true,
  needsArc = false,
  arcMsg?: string,
): BuiltinFnBinding {
  return { kind: 'builtin_fn', op, arity, throws, needsArc, arcMsg }
}

function valBinding(op: string): Binding {
  return { kind: 'builtin_val', op }
}

function ctorBinding(name: string): Binding {
  return { kind: 'builtin_ctor', name }
}

function makePathExports(prefix: string): Exports {
  const exports: Exports = new Map([
    ['sep', valBinding(`${prefix}sep`)],
    ['delimiter', valBinding(`${prefix}delimiter`)],
    ['isAbsolute', fnBinding(`${prefix}isAbsolute`, 1)],
    ['normalize', fnBinding(`${prefix}normalize`, 1)],
    ['join', fnBinding(`${prefix}join`, 64)],
    ['resolve', fnBinding(`${prefix}resolve`, 64)],
    ['dirname', fnBinding(`${prefix}dirname`, 1)],
    ['basename', fnBinding(`${prefix}basename`, 2)],
    ['extname', fnBinding(`${prefix}extname`, 1)],
    ['parse', fnBinding(`${prefix}parse`, 1)],
    ['format', fnBinding(`${prefix}format`, 1)],
    ['relative', fnBinding(`${prefix}relative`, 2)],
    ['toNamespacedPath', fnBinding(`${prefix}toNamespacedPath`, 1, false)],
    ['matchesGlob', fnBinding(`${prefix}matchesGlob`, 2)],
  ])
  return exports
}

function makePathSubModule(prefix: string): Exports {
  const root = makePathExports(prefix)
  root.set('default', { kind: 'namespace', exports: root })
  return root
}

function makePathModule(): Exports {
  const posix = makePathExports('posix_')
  const win32 = makePathExports('win32_')
  const root = makePathExports('path_')
  root.set('posix', { kind: 'namespace', exports: posix })
  root.set('win32', { kind: 'namespace', exports: win32 })
  root.set('default', { kind: 'namespace', exports: root })
  return root
}

function makeOsModule(): Exports {
  const root: Exports = new Map([
    ['EOL', valBinding('os_EOL')],
    ['devNull', valBinding('os_devNull')],
    ['platform', fnBinding('os_platform', 0, false)],
    ['arch', fnBinding('os_arch', 0, false)],
    ['type', fnBinding('os_type', 0, false)],
    ['endianness', fnBinding('os_endianness', 0, false)],
    ['tmpdir', fnBinding('os_tmpdir', 0, false)],
    ['homedir', fnBinding('os_homedir', 0, false)],
    ['hostname', fnBinding('os_hostname', 0, false)],
    ['availableParallelism', fnBinding('os_availableParallelism', 0, false)],
    ['cpus', fnBinding('os_cpus', 0, false)],
    ['totalmem', fnBinding('os_totalmem', 0, false)],
    ['freemem', fnBinding('os_freemem', 0, false)],
    ['uptime', fnBinding('os_uptime', 0, false)],
    ['release', fnBinding('os_release', 0, false)],
    ['version', fnBinding('os_version', 0, false)],
    ['machine', fnBinding('os_machine', 0, false)],
    ['loadavg', fnBinding('os_loadavg', 0, false)],
    ['userInfo', fnBinding('os_userInfo', 1)],
    ['networkInterfaces', fnBinding('os_networkInterfaces', 0, false)],
    ['getPriority', fnBinding('os_getPriority', 1)],
    ['setPriority', fnBinding('os_setPriority', 2)],
    ['constants', valBinding('os_constants')],
  ])
  root.set('default', { kind: 'namespace', exports: root })

  return root
}

function makeUrlModule(): Exports {
  const root: Exports = new Map([
    ['URL', ctorBinding('URL')],
    ['Url', ctorBinding('LegacyUrl')],
    ['URLSearchParams', ctorBinding('URLSearchParams')],
    ['URLPattern', ctorBinding('URLPattern')],
    ['fileURLToPath', fnBinding('url_fileURLToPath', 1)],
    ['pathToFileURL', fnBinding('url_pathToFileURL', 1)],
    ['domainToASCII', fnBinding('url_domainToASCII', 1, false)],
    ['domainToUnicode', fnBinding('url_domainToUnicode', 1, false)],
    ['format', fnBinding('url_format', 2)],
    ['urlToHttpOptions', fnBinding('url_urlToHttpOptions', 1)],
    ['parse', fnBinding('url_parse_legacy', 2)],
    ['resolve', fnBinding('url_resolve_legacy', 2)],
    ['fileURLToPathBuffer', fnBinding('url_fileURLToPathBuffer', 1)],
  ])
  root.set('default', { kind: 'namespace', exports: root })

  return root
}

function makeSubtleExports(): Exports {
  const msg = 'WebCrypto subtle requires ARC'
  return new Map([
    ['digest', fnBinding('subtle_digest', 2, true, true, msg)],
    ['generateKey', fnBinding('subtle_generateKey', 3, true, true, msg)],
    ['importKey', fnBinding('subtle_importKey', 5, true, true, msg)],
    ['exportKey', fnBinding('subtle_exportKey', 2, true, true, msg)],
    ['sign', fnBinding('subtle_sign', 3, true, true, msg)],
    ['verify', fnBinding('subtle_verify', 4, true, true, msg)],
    ['encrypt', fnBinding('subtle_encrypt', 3, true, true, msg)],
    ['decrypt', fnBinding('subtle_decrypt', 3, true, true, msg)],
    ['deriveBits', fnBinding('subtle_deriveBits', 3, true, true, msg)],
    ['deriveKey', fnBinding('subtle_deriveKey', 5, true, true, msg)],
    ['wrapKey', fnBinding('subtle_wrapKey', 4, true, true, msg)],
    ['unwrapKey', fnBinding('subtle_unwrapKey', 7, true, true, msg)],
  ])
}

function makeCryptoModule(): Exports {
  const arcMsg = 'stateful crypto Hash/Hmac requires ARC'
  const cipherMsg = 'node:crypto Cipher requires ARC'
  const asyncMsg = 'node:crypto async requires ARC'
  const subtle = makeSubtleExports()
  const webcrypto: Exports = new Map<string, Binding | null>([
    ['subtle', { kind: 'namespace', exports: subtle }],
    ['randomUUID', fnBinding('crypto_randomUUID', 0, false)],
    [
      'getRandomValues',
      fnBinding('crypto_getRandomValues', 1, true, true, 'crypto.getRandomValues requires ARC'),
    ],
  ])
  const ecdhNs: Exports = new Map([['convertKey', fnBinding('crypto_ecdh_convertKey', 5)]])
  const keyObjectNs: Exports = new Map([['from', fnBinding('crypto_keyObject_from', 1)]])
  const root: Exports = new Map<string, Binding | null>([
    ['createHash', fnBinding('crypto_createHash', 1, true, true, arcMsg)],
    ['createHmac', fnBinding('crypto_createHmac', 2, true, true, arcMsg)],
    ['createCipheriv', fnBinding('crypto_createCipheriv', 4, true, true, cipherMsg)],
    ['createDecipheriv', fnBinding('crypto_createDecipheriv', 4, true, true, cipherMsg)],
    ['generateKeyPairSync', fnBinding('crypto_generateKeyPairSync', 2)],
    ['generateKeySync', fnBinding('crypto_generateKeySync', 2)],
    ['generateKeyPair', fnBinding('crypto_generateKeyPair', 3, true, true, asyncMsg)],
    ['generateKey', fnBinding('crypto_generateKey', 3, true, true, asyncMsg)],
    ['createSecretKey', fnBinding('crypto_createSecretKey', 2)],
    ['createPublicKey', fnBinding('crypto_createPublicKey', 1)],
    ['createPrivateKey', fnBinding('crypto_createPrivateKey', 1)],
    [
      'createSign',
      fnBinding('crypto_createSign', 1, true, true, 'crypto Sign/Verify requires ARC'),
    ],
    [
      'createVerify',
      fnBinding('crypto_createVerify', 1, true, true, 'crypto Sign/Verify requires ARC'),
    ],
    ['sign', fnBinding('crypto_sign', 3)],
    ['verify', fnBinding('crypto_verify', 4)],
    ['publicEncrypt', fnBinding('crypto_publicEncrypt', 2)],
    ['privateDecrypt', fnBinding('crypto_privateDecrypt', 2)],
    ['privateEncrypt', fnBinding('crypto_privateEncrypt', 2)],
    ['publicDecrypt', fnBinding('crypto_publicDecrypt', 2)],
    ['diffieHellman', fnBinding('crypto_diffieHellman', 1)],
    ['createECDH', fnBinding('crypto_createECDH', 1, true, true, 'crypto ECDH requires ARC')],
    [
      'createDiffieHellman',
      fnBinding('crypto_createDiffieHellman', 4, true, true, 'crypto DiffieHellman requires ARC'),
    ],
    [
      'getDiffieHellman',
      fnBinding('crypto_getDiffieHellman', 1, true, true, 'crypto DiffieHellman requires ARC'),
    ],
    [
      'createDiffieHellmanGroup',
      fnBinding('crypto_getDiffieHellman', 1, true, true, 'crypto DiffieHellman requires ARC'),
    ],
    ['randomUUIDv7', fnBinding('crypto_randomUUIDv7', 0, false)],
    ['getCipherInfo', fnBinding('crypto_getCipherInfo', 2)],
    ['getFips', fnBinding('crypto_getFips', 0, false)],
    ['setFips', fnBinding('crypto_setFips', 1)],
    ['secureHeapUsed', fnBinding('crypto_secureHeapUsed', 0, false)],
    ['encapsulate', fnBinding('crypto_encapsulate', 2)],
    ['decapsulate', fnBinding('crypto_decapsulate', 3)],
    ['parsePKCS12', fnBinding('crypto_parsePKCS12', 2)],
    ['ECDH', { kind: 'namespace', exports: ecdhNs }],
    ['KeyObject', { kind: 'builtin_ctor', name: 'KeyObject', exports: keyObjectNs }],
    ['X509Certificate', ctorBinding('X509Certificate')],
    ['generatePrimeSync', fnBinding('crypto_generatePrimeSync', 2)],
    ['checkPrimeSync', fnBinding('crypto_checkPrimeSync', 2)],
    ['generatePrime', fnBinding('crypto_generatePrime', 3, true, true, asyncMsg)],
    ['checkPrime', fnBinding('crypto_checkPrime', 3, true, true, asyncMsg)],
    ['constants', valBinding('crypto_constants')],
    ['hash', fnBinding('crypto_hash', 3)],
    ['randomBytes', fnBinding('crypto_randomBytes', 2)],
    [
      'randomFillSync',
      fnBinding('crypto_randomFillSync', 3, true, true, 'crypto.randomFillSync requires ARC'),
    ],
    ['randomFill', fnBinding('crypto_randomFill', 4, true, true, asyncMsg)],
    ['randomInt', fnBinding('crypto_randomInt', 2)],
    ['randomUUID', fnBinding('crypto_randomUUID', 0, false)],
    [
      'getRandomValues',
      fnBinding('crypto_getRandomValues', 1, true, true, 'crypto.getRandomValues requires ARC'),
    ],
    ['timingSafeEqual', fnBinding('crypto_timingSafeEqual', 2)],
    ['pbkdf2Sync', fnBinding('crypto_pbkdf2Sync', 5)],
    ['scryptSync', fnBinding('crypto_scryptSync', 4)],
    ['hkdfSync', fnBinding('crypto_hkdfSync', 5)],
    ['argon2Sync', fnBinding('crypto_argon2Sync', 2)],
    ['pbkdf2', fnBinding('crypto_pbkdf2', 6, true, true, asyncMsg)],
    ['scrypt', fnBinding('crypto_scrypt', 5, true, true, asyncMsg)],
    ['hkdf', fnBinding('crypto_hkdf', 6, true, true, asyncMsg)],
    ['argon2', fnBinding('crypto_argon2', 3, true, true, asyncMsg)],
    ['getHashes', fnBinding('crypto_getHashes', 0, false)],
    ['getCiphers', fnBinding('crypto_getCiphers', 0, false)],
    ['getCurves', fnBinding('crypto_getCurves', 0, false)],
    ['subtle', { kind: 'namespace', exports: subtle }],
    ['webcrypto', { kind: 'namespace', exports: webcrypto }],
  ])
  root.set('default', { kind: 'namespace', exports: root })

  return root
}

function makeHttpModule(): Exports {
  const arcMsg = 'node:http requires ARC'
  const root: Exports = new Map([
    ['STATUS_CODES', valBinding('http_STATUS_CODES')],
    ['METHODS', valBinding('http_METHODS')],
    ['maxHeaderSize', valBinding('http_maxHeaderSize')],
    ['validateHeaderName', fnBinding('http_validateHeaderName', 1)],
    ['validateHeaderValue', fnBinding('http_validateHeaderValue', 2)],
    ['createServer', fnBinding('http_createServer', 2, true, true, arcMsg)],
    ['request', fnBinding('http_request', 3, true, true, arcMsg)],
    ['get', fnBinding('http_get', 3, true, true, arcMsg)],
    ['Agent', ctorBinding('HttpAgent')],
    ['globalAgent', valBinding('http_globalAgent')],
    ['Server', ctorBinding('HttpServer')],
    ['IncomingMessage', ctorBinding('HttpIncoming')],
    ['ServerResponse', ctorBinding('HttpServerRes')],
    ['ClientRequest', ctorBinding('HttpClientReq')],
    ['WebSocket', ctorBinding('WebSocket')],
    ['CloseEvent', ctorBinding('CloseEvent')],
    ['MessageEvent', ctorBinding('MessageEvent')],
  ])
  root.set('default', { kind: 'namespace', exports: root })

  return root
}

export function resolveBuiltinModule(spec: string): Exports | null {
  if (
    spec === 'node:test' ||
    spec === 'node:test/reporters' ||
    spec === 'node:sqlite' ||
    spec === 'jex:ffi' ||
    spec === 'node:ffi'
  ) {
    return resolveExtraBuiltinModule(spec)
  }

  const name = spec.startsWith('node:') ? spec.slice(5) : spec
  if (name === 'path') {
    return makePathModule()
  }
  if (name === 'path/posix') {
    return makePathSubModule('posix_')
  }
  if (name === 'path/win32') {
    return makePathSubModule('win32_')
  }
  if (name === 'os') {
    return makeOsModule()
  }
  if (name === 'fs') {
    return makeFsModule()
  }
  if (name === 'fs/promises') {
    return makeFsPromisesExports()
  }
  if (name === 'process') {
    return makeProcessModule()
  }
  if (name === 'url') {
    return makeUrlModule()
  }
  if (name === 'crypto') {
    return makeCryptoModule()
  }
  if (name === 'http') {
    return makeHttpModule()
  }

  return resolveExtraBuiltinModule(name)
}

export function isBuiltinSpecifier(spec: string): boolean {
  return spec.startsWith('node:') || spec.startsWith('jex:')
}

export function wrapBuiltinFn(
  env: ScopeEnv,
  site: Node,
  b: Extract<Binding, { kind: 'builtin_fn' }>,
): IR {
  if (b.needsArc && env.state.noArc) {
    env.unit.fail(site, b.arcMsg ?? 'Promise and async require ARC')
  }
  if (b.throws) {
    env.state.control = env.state.exceptions = true
  }
  let id = env.state.builtinWrappers.get(b.op)
  if (id === undefined) {
    id = ++env.state.nextId
    env.state.all[id] = [0, 0, [['return', ['builtin', b.op, ['spread', ['rest', 0]]]]]]
    env.state.builtinWrappers.set(b.op, id)
  }
  return ['named', id, b.arity]
}
