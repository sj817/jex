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

export function lowerInstanceof(
  env: ScopeEnv,
  left: Node,
  right: Node,
  expr: (env: ScopeEnv, n: Node | null) => IR,
): IR {
  if (env.builtin(right, 'Error')) {
    return ['isError', expr(env, left)]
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

  if (env.builtin(right, 'Buffer')) {
    return ['isBuffer', expr(env, left)]
  }
  if (env.builtin(right, 'TextEncoder')) {
    return ['isTextEncoder', expr(env, left)]
  }

  if (env.builtin(right, 'TextDecoder')) {
    return ['isTextDecoder', expr(env, left)]
  }

  if (env.builtin(right, 'Event')) {
    return ['isEvent', expr(env, left)]
  }
  if (env.builtin(right, 'CustomEvent')) {
    return ['isCustomEvent', expr(env, left)]
  }

  if (env.builtin(right, 'EventTarget')) {
    return ['isEventTarget', expr(env, left)]
  }

  if (env.builtin(right, 'Blob')) {
    return ['isBlob', expr(env, left)]
  }
  if (env.builtin(right, 'File')) {
    return ['isFile', expr(env, left)]
  }

  for (const [name, tag] of typedArraySpecs) {
    if (env.builtin(right, name)) {
      return ['isTypedArray', tag, expr(env, left)]
    }
  }

  if (env.importedCtor(right, 'EventEmitter')) {
    return ['isKind', 'event_emitter', expr(env, left)]
  }

  if (env.importedCtor(right, 'StringDecoder')) {
    return ['isKind', 'string_decoder', expr(env, left)]
  }

  if (env.importedCtor(right, 'Server')) {
    return ['isKind', 'net_server', expr(env, left)]
  }

  if (env.importedCtor(right, 'Socket')) {
    return ['isKind', 'net_socket', expr(env, left)]
  }

  if (env.importedCtor(right, 'BlockList')) {
    return ['isKind', 'net_blocklist', expr(env, left)]
  }

  if (env.importedCtor(right, 'SocketAddress')) {
    return ['isKind', 'net_sockaddr', expr(env, left)]
  }

  if (env.importedCtor(right, 'BroadcastChannel')) {
    return ['isKind', 'broadcast_channel', expr(env, left)]
  }

  if (env.importedCtor(right, 'TLSSocket')) {
    return ['isKind', 'tls_socket', expr(env, left)]
  }

  if (env.importedCtor(right, 'Console')) {
    return ['isKind', 'console_obj', expr(env, left)]
  }

  if (env.importedCtor(right, 'AsyncLocalStorage')) {
    return ['isKind', 'async_local', expr(env, left)]
  }

  if (env.importedCtor(right, 'MIMEType')) {
    return ['isKind', 'mime_type', expr(env, left)]
  }

  if (env.importedCtor(right, 'MIMEParams')) {
    return ['isKind', 'mime_params', expr(env, left)]
  }

  if (env.importedCtor(right, 'X509Certificate')) {
    return ['isKind', 'x509_cert', expr(env, left)]
  }

  if (env.importedCtor(right, 'KeyObject')) {
    return ['isKind', 'crypto_key', expr(env, left)]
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

  for (const tag of [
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
  ]) {
    if (env.importedCtor(right, tag)) {
      return ['isTagged', tag, expr(env, left)]
    }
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

  for (const tag of [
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
  ]) {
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
