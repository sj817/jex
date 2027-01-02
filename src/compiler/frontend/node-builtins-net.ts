import type { Binding, BuiltinFnBinding, Exports } from './modules.ts'
import { resolveTlsBuiltinModule } from './node-builtins-tls.ts'

function fn(
  op: string,
  arity: number,
  throws = true,
  needsArc = false,
  arcMsg?: string,
): BuiltinFnBinding {
  return { kind: 'builtin_fn', op, arity, throws, needsArc, arcMsg }
}

function makeStreamPromisesModule(): Exports {
  const root: Exports = new Map<string, Binding | null>([
    ['pipeline', fn('stream_pipeline_promise', 64, true, true, 'node:stream requires ARC')],
    ['finished', fn('stream_finished_promise', 2, true, true, 'node:stream requires ARC')],
  ])
  root.set('default', { kind: 'namespace', exports: root })
  return root
}

function makeStreamModule(): Exports {
  const promises = makeStreamPromisesModule()

  const readableExports: Exports = new Map<string, Binding | null>([
    ['from', fn('stream_readable_from', 2, true, true, 'node:stream requires ARC')],
    ['toWeb', fn('stream_readable_toWeb', 2, true, true, 'node:stream requires ARC')],
    ['fromWeb', fn('stream_readable_fromWeb', 2, true, true, 'node:stream requires ARC')],
  ])
  const writableExports: Exports = new Map<string, Binding | null>([
    ['toWeb', fn('stream_writable_toWeb', 1, true, true, 'node:stream requires ARC')],
    ['fromWeb', fn('stream_writable_fromWeb', 2, true, true, 'node:stream requires ARC')],
  ])
  const duplexExports: Exports = new Map<string, Binding | null>([
    ['from', fn('stream_duplex_from', 1, true, true, 'node:stream requires ARC')],
    ['toWeb', fn('stream_duplex_toWeb', 1, true, true, 'node:stream requires ARC')],
    ['fromWeb', fn('stream_duplex_fromWeb', 2, true, true, 'node:stream requires ARC')],
  ])
  const root: Exports = new Map<string, Binding | null>([
    ['Readable', { kind: 'builtin_ctor', name: 'Readable', exports: readableExports }],
    ['Writable', { kind: 'builtin_ctor', name: 'Writable', exports: writableExports }],
    ['Duplex', { kind: 'builtin_ctor', name: 'Duplex', exports: duplexExports }],
    ['Transform', { kind: 'builtin_ctor', name: 'Transform' }],
    ['PassThrough', { kind: 'builtin_ctor', name: 'PassThrough' }],
    ['pipeline', fn('stream_pipeline', 64, true, true, 'node:stream requires ARC')],
    ['finished', fn('stream_finished', 3, true, true, 'node:stream requires ARC')],
    ['compose', fn('stream_compose', 64, true, true, 'node:stream requires ARC')],
    ['addAbortSignal', fn('stream_addAbortSignal', 2, true, true, 'node:stream requires ARC')],
    ['duplexPair', fn('stream_duplexPair', 1, true, true, 'node:stream requires ARC')],
    ['destroy', fn('stream_destroy', 2, true, true, 'node:stream requires ARC')],
    ['getDefaultHighWaterMark', fn('stream_getDefaultHwm', 1, false)],
    ['setDefaultHighWaterMark', fn('stream_setDefaultHwm', 2)],
    ['isErrored', fn('stream_isErrored', 1, false)],
    ['isReadable', fn('stream_isReadable', 1, false)],
    ['isWritable', fn('stream_isWritable', 1, false)],
    ['isDestroyed', fn('stream_isDestroyed', 1, false)],
    ['isDisturbed', fn('stream_isDisturbed', 1, false)],
    ['promises', { kind: 'namespace', exports: promises }],
  ])
  const streamCtor: Binding = { kind: 'builtin_ctor', name: 'Stream', exports: root }
  root.set('Stream', streamCtor)
  root.set('default', streamCtor)

  return root
}

function makeNetModule(): Exports {
  const connectFn = fn('net_connect', 3, true, true, 'node:net requires ARC')
  const blockListExports: Exports = new Map<string, Binding | null>([
    ['isBlockList', fn('net_blocklist_isBlockList', 1, false)],
  ])

  const sockAddrExports: Exports = new Map<string, Binding | null>([
    ['parse', fn('net_sockaddr_parse', 1)],
  ])
  const root: Exports = new Map<string, Binding | null>([
    ['createServer', fn('net_createServer', 2, true, true, 'node:net requires ARC')],
    ['Server', { kind: 'builtin_ctor', name: 'Server' }],
    ['Socket', { kind: 'builtin_ctor', name: 'Socket' }],
    ['BlockList', { kind: 'builtin_ctor', name: 'BlockList', exports: blockListExports }],
    ['SocketAddress', { kind: 'builtin_ctor', name: 'SocketAddress', exports: sockAddrExports }],
    ['connect', connectFn],
    ['createConnection', connectFn],
    ['isIP', fn('net_isIP', 1, false)],
    ['isIPv4', fn('net_isIPv4', 1, false)],
    ['isIPv6', fn('net_isIPv6', 1, false)],
    ['getDefaultAutoSelectFamily', fn('net_getDefaultAutoSelectFamily', 0, false)],
    ['setDefaultAutoSelectFamily', fn('net_setDefaultAutoSelectFamily', 1)],
    [
      'getDefaultAutoSelectFamilyAttemptTimeout',
      fn('net_getDefaultAutoSelectFamilyAttemptTimeout', 0, false),
    ],
    [
      'setDefaultAutoSelectFamilyAttemptTimeout',
      fn('net_setDefaultAutoSelectFamilyAttemptTimeout', 1),
    ],
  ])
  root.set('default', { kind: 'namespace', exports: root })

  return root
}

function makeDgramModule(): Exports {
  const root: Exports = new Map<string, Binding | null>([
    ['createSocket', fn('dgram_createSocket', 2, true, true, 'node:dgram requires ARC')],
  ])
  root.set('default', { kind: 'namespace', exports: root })
  return root
}

const dnsErrorCodes = [
  'NODATA',
  'FORMERR',
  'SERVFAIL',
  'NOTFOUND',
  'NOTIMP',
  'REFUSED',
  'BADQUERY',
  'BADNAME',
  'BADFAMILY',
  'BADRESP',
  'CONNREFUSED',
  'TIMEOUT',
  'EOF',
  'FILE',
  'NOMEM',
  'DESTRUCTION',
  'BADSTR',
  'BADFLAGS',
  'NONAME',
  'BADHINTS',
  'NOTINITIALIZED',
  'LOADIPHLPAPI',
  'ADDRGETNETWORKPARAMS',
  'CANCELLED',
]

function addDnsErrorCodes(root: Exports) {
  for (const code of dnsErrorCodes) {
    root.set(code, { kind: 'builtin_val', op: `dns_err_${code}` })
  }
}

function makeDnsPromisesModule(): Exports {
  const root: Exports = new Map<string, Binding | null>([
    ['lookup', fn('dns_lookup_promise', 2, true, true, 'node:dns requires ARC')],
    ['lookupService', fn('dns_lookupService_promise', 2, true, true, 'node:dns requires ARC')],
    ['resolve', fn('dns_resolve_promise', 2, true, true, 'node:dns requires ARC')],
    ['resolve4', fn('dns_resolve4_promise', 2, true, true, 'node:dns requires ARC')],
    ['resolve6', fn('dns_resolve6_promise', 2, true, true, 'node:dns requires ARC')],
    ['resolveTxt', fn('dns_resolveTxt_promise', 1, true, true, 'node:dns requires ARC')],
    ['resolveMx', fn('dns_resolveMx_promise', 1, true, true, 'node:dns requires ARC')],
    ['resolveSrv', fn('dns_resolveSrv_promise', 1, true, true, 'node:dns requires ARC')],
    ['resolveCname', fn('dns_resolveCname_promise', 1, true, true, 'node:dns requires ARC')],
    ['resolveNs', fn('dns_resolveNs_promise', 1, true, true, 'node:dns requires ARC')],
    ['resolvePtr', fn('dns_resolvePtr_promise', 1, true, true, 'node:dns requires ARC')],
    ['resolveSoa', fn('dns_resolveSoa_promise', 1, true, true, 'node:dns requires ARC')],
    ['resolveCaa', fn('dns_resolveCaa_promise', 1, true, true, 'node:dns requires ARC')],
    ['resolveAny', fn('dns_resolveAny_promise', 1, true, true, 'node:dns requires ARC')],
    ['reverse', fn('dns_reverse_promise', 1, true, true, 'node:dns requires ARC')],
    ['getServers', fn('dns_getServers', 0, false)],
    ['setServers', fn('dns_setServers', 1)],
    ['getDefaultResultOrder', fn('dns_getDefaultResultOrder', 0, false)],
    ['setDefaultResultOrder', fn('dns_setDefaultResultOrder', 1)],
    ['Resolver', { kind: 'builtin_ctor', name: 'DnsPromisesResolver' }],
  ])
  addDnsErrorCodes(root)
  root.set('default', { kind: 'namespace', exports: root })

  return root
}

function makeDnsModule(): Exports {
  const promises = makeDnsPromisesModule()
  const root: Exports = new Map<string, Binding | null>([
    ['lookup', fn('dns_lookup', 3, true, true, 'node:dns requires ARC')],
    ['lookupService', fn('dns_lookupService', 3, true, true, 'node:dns requires ARC')],
    ['resolve', fn('dns_resolve', 3, true, true, 'node:dns requires ARC')],
    ['resolve4', fn('dns_resolve4', 3, true, true, 'node:dns requires ARC')],
    ['resolve6', fn('dns_resolve6', 3, true, true, 'node:dns requires ARC')],
    ['resolveTxt', fn('dns_resolveTxt', 2, true, true, 'node:dns requires ARC')],
    ['resolveMx', fn('dns_resolveMx', 2, true, true, 'node:dns requires ARC')],
    ['resolveSrv', fn('dns_resolveSrv', 2, true, true, 'node:dns requires ARC')],
    ['resolveCname', fn('dns_resolveCname', 2, true, true, 'node:dns requires ARC')],
    ['resolveNs', fn('dns_resolveNs', 2, true, true, 'node:dns requires ARC')],
    ['resolvePtr', fn('dns_resolvePtr', 2, true, true, 'node:dns requires ARC')],
    ['resolveSoa', fn('dns_resolveSoa', 2, true, true, 'node:dns requires ARC')],
    ['resolveCaa', fn('dns_resolveCaa', 2, true, true, 'node:dns requires ARC')],
    ['resolveAny', fn('dns_resolveAny', 2, true, true, 'node:dns requires ARC')],
    ['reverse', fn('dns_reverse', 2, true, true, 'node:dns requires ARC')],
    ['getServers', fn('dns_getServers', 0, false)],
    ['setServers', fn('dns_setServers', 1)],
    ['getDefaultResultOrder', fn('dns_getDefaultResultOrder', 0, false)],
    ['setDefaultResultOrder', fn('dns_setDefaultResultOrder', 1)],
    ['Resolver', { kind: 'builtin_ctor', name: 'DnsResolver' }],
    ['ADDRCONFIG', { kind: 'builtin_val', op: 'dns_const_ADDRCONFIG' }],
    ['V4MAPPED', { kind: 'builtin_val', op: 'dns_const_V4MAPPED' }],
    ['ALL', { kind: 'builtin_val', op: 'dns_const_ALL' }],
    ['promises', { kind: 'namespace', exports: promises }],
  ])
  addDnsErrorCodes(root)
  root.set('default', { kind: 'namespace', exports: root })

  return root
}

function makeStreamWebModule(): Exports {
  const root: Exports = new Map<string, Binding | null>([
    ['ReadableStream', { kind: 'builtin_ctor', name: 'ReadableStream' }],
    ['WritableStream', { kind: 'builtin_ctor', name: 'WritableStream' }],
    ['TransformStream', { kind: 'builtin_ctor', name: 'TransformStream' }],
    ['CompressionStream', { kind: 'builtin_ctor', name: 'CompressionStream' }],
    ['DecompressionStream', { kind: 'builtin_ctor', name: 'DecompressionStream' }],
    ['TextEncoderStream', { kind: 'builtin_ctor', name: 'TextEncoderStream' }],
    ['TextDecoderStream', { kind: 'builtin_ctor', name: 'TextDecoderStream' }],
    ['ByteLengthQueuingStrategy', { kind: 'builtin_ctor', name: 'ByteLengthQueuingStrategy' }],
    ['CountQueuingStrategy', { kind: 'builtin_ctor', name: 'CountQueuingStrategy' }],
  ])
  root.set('default', { kind: 'namespace', exports: root })
  return root
}

function makeReadlinePromisesModule(): Exports {
  const root: Exports = new Map<string, Binding | null>([
    [
      'createInterface',
      fn('rl_createInterface_promises', 2, true, true, 'node:readline requires ARC'),
    ],
  ])
  root.set('default', { kind: 'namespace', exports: root })
  return root
}

function makeReadlineModule(): Exports {
  const promises = makeReadlinePromisesModule()
  const msg = 'node:readline requires ARC'
  const root: Exports = new Map<string, Binding | null>([
    ['createInterface', fn('rl_createInterface', 2, true, true, msg)],
    ['clearLine', fn('rl_clearLine', 3, true, true, msg)],
    ['clearScreenDown', fn('rl_clearScreenDown', 2, true, true, msg)],
    ['cursorTo', fn('rl_cursorTo', 4, true, true, msg)],
    ['moveCursor', fn('rl_moveCursor', 4, true, true, msg)],
    ['emitKeypressEvents', fn('rl_emitKeypressEvents', 2, true, true, msg)],
    ['promises', { kind: 'namespace', exports: promises }],
  ])
  root.set('default', { kind: 'namespace', exports: root })
  return root
}

function makeHttpsModule(): Exports {
  const arcMsg = 'node:https requires ARC'
  const root: Exports = new Map<string, Binding | null>([
    ['createServer', fn('https_createServer', 2, true, true, arcMsg)],
    ['request', fn('https_request', 3, true, true, arcMsg)],
    ['get', fn('https_get', 3, true, true, arcMsg)],
    ['Agent', { kind: 'builtin_ctor', name: 'HttpsAgent' }],
    ['globalAgent', { kind: 'builtin_val', op: 'https_globalAgent' }],
    ['Server', { kind: 'builtin_ctor', name: 'HttpsServer' }],
  ])
  root.set('default', { kind: 'namespace', exports: root })
  return root
}

function makeHttp2Module(): Exports {
  const arcMsg = 'node:http2 requires ARC'
  const root: Exports = new Map<string, Binding | null>([
    ['createServer', fn('http2_createServer', 2, true, true, arcMsg)],
    ['createSecureServer', fn('http2_createSecureServer', 2, true, true, arcMsg)],
    ['connect', fn('http2_connect', 3, true, true, arcMsg)],
    ['constants', { kind: 'builtin_val', op: 'http2_constants' }],
    ['getDefaultSettings', fn('http2_getDefaultSettings', 0, false)],
    ['Http2ServerRequest', { kind: 'builtin_ctor', name: 'Http2ServerRequest' }],
  ])
  root.set('default', { kind: 'namespace', exports: root })
  return root
}

export function resolveNetBuiltinModule(name: string): Exports | null {
  if (name === 'stream') {
    return makeStreamModule()
  }
  if (name === 'stream/promises') {
    return makeStreamPromisesModule()
  }
  if (name === 'stream/web') {
    return makeStreamWebModule()
  }
  if (name === 'net') {
    return makeNetModule()
  }
  if (name === 'dgram') {
    return makeDgramModule()
  }
  if (name === 'dns') {
    return makeDnsModule()
  }
  if (name === 'dns/promises') {
    return makeDnsPromisesModule()
  }
  if (name === 'readline') {
    return makeReadlineModule()
  }
  if (name === 'readline/promises') {
    return makeReadlinePromisesModule()
  }
  if (name === 'https') {
    return makeHttpsModule()
  }
  if (name === 'http2') {
    return makeHttp2Module()
  }
  return resolveTlsBuiltinModule(name)
}
