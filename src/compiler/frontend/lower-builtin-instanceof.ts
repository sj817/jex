import type { Node } from 'oxc-parser'
import {
  builtinInstanceKinds,
  errorSubclasses,
  type IR,
  intlCtors,
  streamRoles,
  typedArraySpecs,
  webStreamKinds,
} from '../midend/ir.ts'
import type { ScopeEnv } from './scope.ts'

const BUILTIN_SIMPLE_OPS: [string, string][] = [
  ['Error', 'isError'],
  ['DOMException', 'isDomException'],
  ['Buffer', 'isBuffer'],
  ['TextEncoder', 'isTextEncoder'],
  ['TextDecoder', 'isTextDecoder'],
  ['Event', 'isEvent'],
  ['CustomEvent', 'isCustomEvent'],
  ['EventTarget', 'isEventTarget'],
  ['Blob', 'isBlob'],
  ['File', 'isFile'],
]

const IMPORTED_KIND_MAP: [string, string][] = [
  ['EventEmitter', 'event_emitter'],
  ['StringDecoder', 'string_decoder'],
  ['Server', 'net_server'],
  ['Socket', 'net_socket'],
  ['BlockList', 'net_blocklist'],
  ['SocketAddress', 'net_sockaddr'],
  ['BroadcastChannel', 'broadcast_channel'],
  ['TLSSocket', 'tls_socket'],
  ['Console', 'console_obj'],
  ['AsyncLocalStorage', 'async_local'],
  ['MIMEType', 'mime_type'],
  ['MIMEParams', 'mime_params'],
  ['X509Certificate', 'x509_cert'],
  ['KeyObject', 'crypto_key'],
  ['FsDir', 'fs_dir'],
]

const IMPORTED_TAGGED_LIST = [
  'FsStats',
  'FsDirent',
  'HttpAgent',
  'HttpsAgent',
  'HttpServer',
  'HttpsServer',
  'TlsServer',
  'HttpIncoming',
  'HttpServerRes',
  'HttpClientReq',
  'DatabaseSync',
  'StatementSync',
  'Session',
  'AsyncResource',
  'TtyReadStream',
  'TtyWriteStream',
  'NodeModule',
  'SourceMap',
  'Worker',
  'LegacyUrl',
  'ZlibGzip',
  'ZlibGunzip',
  'ZlibDeflate',
  'ZlibInflate',
  'ZlibDeflateRaw',
  'ZlibInflateRaw',
  'ZlibUnzip',
  'ZlibZstdCompress',
  'ZlibZstdDecompress',
  'ZlibBrotliCompress',
  'ZlibBrotliDecompress',
]

const BUILTIN_TAGGED_LIST = [
  'DisposableStack',
  'AsyncDisposableStack',
  'ByteLengthQueuingStrategy',
  'CountQueuingStrategy',
  'TextEncoderStream',
  'TextDecoderStream',
  'MessageEvent',
  'CloseEvent',
  'URLPattern',
  'PerformanceObserver',
]

function matchBuiltinInstanceof(
  env: ScopeEnv,
  left: Node,
  right: Node,
  expr: (env: ScopeEnv, n: Node | null) => IR,
): IR | null {
  for (const [name, op] of BUILTIN_SIMPLE_OPS) {
    if (name === 'Error' && env.builtin(right, 'Error')) {
      return [op, expr(env, left)]
    }
  }

  for (const errName of errorSubclasses) {
    if (errName !== 'Error' && env.builtin(right, errName)) {
      return ['isErrorNamed', errName, expr(env, left)]
    }
  }

  if (env.builtin(right, 'DOMException')) {
    return ['isDomException', expr(env, left)]
  }

  for (const [name, kind] of builtinInstanceKinds) {
    if (env.builtin(right, name)) {
      return ['isKind', kind, expr(env, left)]
    }
  }

  for (const [name, op] of BUILTIN_SIMPLE_OPS) {
    if (name !== 'Error' && name !== 'DOMException' && env.builtin(right, name)) {
      return [op, expr(env, left)]
    }
  }

  for (const [name, tag] of typedArraySpecs) {
    if (env.builtin(right, name)) {
      return ['isTypedArray', tag, expr(env, left)]
    }
  }

  return null
}

function matchImportedInstanceof(
  env: ScopeEnv,
  left: Node,
  right: Node,
  expr: (env: ScopeEnv, n: Node | null) => IR,
): IR | null {
  for (const [name, kind] of IMPORTED_KIND_MAP) {
    if (name !== 'FsDir' && env.importedCtor(right, name)) {
      return ['isKind', kind, expr(env, left)]
    }
  }

  if (env.importedCtor(right, 'AssertionError')) {
    return ['isErrorNamed', 'AssertionError', expr(env, left)]
  }

  if (env.importedCtor(right, 'DnsResolver') || env.importedCtor(right, 'DnsPromisesResolver')) {
    return ['isTagged', 'DnsResolver', expr(env, left)]
  }

  if (env.importedCtor(right, 'FsDir')) {
    return ['isKind', 'fs_dir', expr(env, left)]
  }
  if (env.importedCtor(right, 'FsReadStream')) {
    return ['isStream', 'readable', expr(env, left)]
  }
  if (env.importedCtor(right, 'FsWriteStream')) {
    return ['isStream', 'writable', expr(env, left)]
  }
  for (const tag of IMPORTED_TAGGED_LIST) {
    if (env.importedCtor(right, tag)) {
      return ['isTagged', tag, expr(env, left)]
    }
  }
  return null
}

export function lowerInstanceof(
  env: ScopeEnv,
  left: Node,
  right: Node,
  expr: (env: ScopeEnv, n: Node | null) => IR,
): IR {
  const b = matchBuiltinInstanceof(env, left, right, expr)
  if (b) {
    return b
  }
  const imp = matchImportedInstanceof(env, left, right, expr)
  if (imp) {
    return imp
  }
  if (env.builtin(right, 'CryptoKey')) {
    return ['isCryptoKey', expr(env, left)]
  }
  for (const [name, role] of streamRoles) {
    if (env.importedCtor(right, name)) {
      return ['isStream', role, expr(env, left)]
    }
  }
  for (const [name, kind] of webStreamKinds) {
    if (env.builtin(right, name)) {
      return ['isWebStream', kind, expr(env, left)]
    }
  }
  for (const tag of BUILTIN_TAGGED_LIST) {
    if (env.builtin(right, tag)) {
      return ['isTagged', tag, expr(env, left)]
    }
  }
  if (
    right.type === 'MemberExpression' &&
    !right.computed &&
    right.property.type === 'Identifier' &&
    env.builtin(right.object, 'Intl') &&
    intlCtors.has(right.property.name)
  ) {
    return ['isTagged', `Intl${right.property.name}`, expr(env, left)]
  }
  if (env.builtin(right, 'Object')) {
    return ['isObjectInstance', expr(env, left)]
  }
  return ['instance', expr(env, left), expr(env, right)]
}
