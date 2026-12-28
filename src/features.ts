import type { Compiled, IR } from './ir.ts'

export type RuntimeFeatures = {
  lang_ops: boolean
  weak: boolean
  obj_extra: boolean
  bigint: boolean
  symbol: boolean
  v8: boolean
  json: boolean
  date: boolean
  regex: boolean
  async_rt: boolean
  binary: boolean
  fs_os: boolean
  url: boolean
  events: boolean
  crypto: boolean
  crypto_asym: boolean
  zlib: boolean
  child_proc: boolean
  http_web: boolean
  fetch: boolean
  http_node: boolean
  net: boolean
  streams: boolean
  tls: boolean
  ws: boolean
  mc: boolean
  test_rt: boolean
  als_diag: boolean
  util_web: boolean
  constants: boolean
  mod_builtin: boolean
  proc_more: boolean
}

function emptyFeatures(): RuntimeFeatures {
  return {
    lang_ops: false,
    weak: false,
    obj_extra: false,
    bigint: false,
    symbol: false,
    v8: false,
    json: false,
    date: false,
    regex: false,
    async_rt: false,
    binary: false,
    fs_os: false,
    url: false,
    events: false,
    crypto: false,
    crypto_asym: false,
    zlib: false,
    child_proc: false,
    http_web: false,
    fetch: false,
    http_node: false,
    net: false,
    streams: false,
    tls: false,
    ws: false,
    mc: false,
    test_rt: false,
    als_diag: false,
    util_web: false,
    constants: false,
    mod_builtin: false,
    proc_more: false,
  }
}

function markObjExtraOp(f: RuntimeFeatures, op: string): boolean {
  if (
    op.startsWith('error_new_') ||
    op === 'error_isError' ||
    op.startsWith('dispose_') ||
    op === 'dstack_new' ||
    op === 'adstack_new' ||
    op === 'iter_from' ||
    op.startsWith('reflect_') ||
    op.startsWith('objproto_') ||
    op.startsWith('nav_') ||
    op === 'global_escape' ||
    op === 'global_unescape' ||
    op === 'map_groupBy' ||
    op === 'regex_escape' ||
    op === 'string_raw' ||
    (op.startsWith('object_') &&
      ![
        'object_keys',
        'object_values',
        'object_entries',
        'object_fromEntries',
        'object_assign',
        'object_hasOwn',
        'object_is',
        'object_getOwnPropertySymbols',
      ].includes(op))
  ) {
    f.obj_extra = true
    if (
      op.startsWith('dispose_') ||
      op === 'dstack_new' ||
      op === 'adstack_new' ||
      op === 'iter_from'
    )
      f.symbol = true
    if (op === 'dstack_new' || op === 'adstack_new' || op.startsWith('reflect_')) f.lang_ops = true
    if (op === 'reflect_ownKeys') f.symbol = true
    if (op === 'dispose_async' || op === 'adstack_new') f.async_rt = true
    return true
  }
  return false
}

function markCoreBuiltinOp(f: RuntimeFeatures, op: string): boolean {
  if (op === 'weakmap_new' || op === 'weakset_new') f.weak = true
  else if (markObjExtraOp(f, op)) return true
  else if (op === 'global_BigInt' || op.startsWith('bigint_') || op === 'process_hrtime_bigint')
    f.bigint = true
  else if (
    op === 'global_Symbol' ||
    op.startsWith('symbol_') ||
    op === 'object_getOwnPropertySymbols'
  )
    f.symbol = true
  else if (op.startsWith('v8_')) f.v8 = true
  else if (op.startsWith('json_')) f.json = true
  else if (op.startsWith('date_')) f.date = true
  else if (op.startsWith('regex_') && op !== 'regex_escape') f.regex = true
  else if (
    op.startsWith('promise_') ||
    op === 'array_fromAsync' ||
    op.startsWith('tp_') ||
    op.startsWith('perf_') ||
    op === 'global_queueMicrotask' ||
    op === 'global_setTimeout' ||
    op === 'global_clearTimeout' ||
    op === 'global_setInterval' ||
    op === 'global_clearInterval' ||
    op === 'global_setImmediate' ||
    op === 'global_clearImmediate' ||
    op === 'process_nextTick'
  ) {
    f.async_rt = true
    if (op.startsWith('tp_')) f.events = true
    if (op === 'tp_setInterval' || op === 'array_fromAsync') f.symbol = true
  } else if (
    op.startsWith('uint8_') ||
    op.startsWith('buffer_') ||
    op.startsWith('arraybuffer_') ||
    op.startsWith('dataview_') ||
    op.startsWith('ta_') ||
    op.startsWith('blob_') ||
    op.startsWith('file_') ||
    op.startsWith('text_encoder_') ||
    op.startsWith('text_decoder_') ||
    op.startsWith('string_decoder_')
  ) {
    f.binary = true
    if (op.startsWith('ta_bigint64_') || op.startsWith('ta_biguint64_')) f.bigint = true
    if (op === 'blob_new' || op === 'file_new' || op === 'buffer_resolveObjectURL') {
      f.async_rt = true
      f.date = true
    }
  } else if (
    op.startsWith('path_') ||
    op.startsWith('posix_') ||
    op.startsWith('win32_') ||
    op.startsWith('os_') ||
    op.startsWith('fs_') ||
    op.startsWith('fsp_') ||
    op === 'process_chdir'
  ) {
    if (op === 'fs_constants' || op === 'os_constants') f.constants = true
    else {
      f.fs_os = true
      if (
        op.startsWith('fsp_') ||
        op.startsWith('fs_cb_') ||
        op === 'fs_watch' ||
        op === 'fs_watchFile' ||
        op === 'fs_unwatchFile' ||
        op === 'fs_openAsBlob'
      )
        f.async_rt = true
      if (op === 'fs_watch' || op === 'fsp_watch') f.events = true
      if (op === 'fsp_watch' || op === 'fs_mkdtempDisposableSync' || op === 'fsp_mkdtempDisposable')
        f.symbol = true
      if (op === 'fs_openAsBlob') f.date = true
      if (op === 'fs_createReadStream' || op === 'fs_createWriteStream') f.streams = true
    }
  } else if (op.startsWith('url_') || op.startsWith('urlparams_')) {
    f.url = true
    if (op === 'url_fileURLToPath' || op === 'url_pathToFileURL') f.fs_os = true
    if (
      op === 'url_domainToASCII' ||
      op === 'url_domainToUnicode' ||
      op === 'url_format' ||
      op === 'url_urlToHttpOptions'
    )
      f.util_web = true
  } else if (
    op.startsWith('events_') ||
    op.startsWith('event_') ||
    op.startsWith('custom_event_') ||
    op === 'message_event_new' ||
    op === 'close_event_new' ||
    op.startsWith('abort_') ||
    op.startsWith('abortsignal_') ||
    op === 'process_on' ||
    op === 'process_addListener' ||
    op === 'process_once' ||
    op === 'process_prependListener' ||
    op === 'process_prependOnceListener' ||
    op === 'process_off' ||
    op === 'process_removeListener' ||
    op === 'process_removeAllListeners' ||
    op === 'process_emit' ||
    op === 'process_listenerCount' ||
    op === 'process_listeners' ||
    op === 'process_eventNames'
  ) {
    f.events = true
    if (op === 'events_addAbortListener' || op === 'events_on') f.symbol = true
  } else return false
  return true
}

function markCryptoOp(f: RuntimeFeatures, op: string): boolean {
  if (op.startsWith('subtle_')) {
    f.crypto_asym = true
    if (op === 'subtle_wrapKey' || op === 'subtle_unwrapKey') f.json = true
    return true
  }
  if (!op.startsWith('crypto_')) return false
  if (op === 'crypto_constants') f.constants = true
  else if (op === 'crypto_getRandomValues') {
    f.crypto = true
    f.util_web = true
  } else if (
    op === 'crypto_pbkdf2' ||
    op === 'crypto_scrypt' ||
    op === 'crypto_hkdf' ||
    op === 'crypto_argon2' ||
    op === 'crypto_randomFill'
  ) {
    f.crypto = true
    f.async_rt = true
  } else if (
    op === 'crypto_generateKeyPairSync' ||
    op === 'crypto_generateKeySync' ||
    op === 'crypto_generateKeyPair' ||
    op === 'crypto_generateKey' ||
    op === 'crypto_createSecretKey' ||
    op === 'crypto_createPublicKey' ||
    op === 'crypto_createPrivateKey' ||
    op === 'crypto_createSign' ||
    op === 'crypto_createVerify' ||
    op === 'crypto_randomFillSync' ||
    op === 'crypto_getCurves' ||
    op === 'crypto_sign' ||
    op === 'crypto_verify' ||
    op === 'crypto_diffieHellman' ||
    op === 'crypto_createECDH' ||
    op === 'crypto_ecdh_convertKey' ||
    op === 'crypto_createDiffieHellman' ||
    op === 'crypto_getDiffieHellman' ||
    op === 'crypto_generatePrimeSync' ||
    op === 'crypto_checkPrimeSync' ||
    op === 'crypto_generatePrime' ||
    op === 'crypto_checkPrime' ||
    op === 'crypto_keyObject_from' ||
    op === 'crypto_x509_new'
  ) {
    f.crypto_asym = true
    if (
      op === 'crypto_generatePrimeSync' ||
      op === 'crypto_checkPrimeSync' ||
      op === 'crypto_generatePrime' ||
      op === 'crypto_checkPrime'
    )
      f.bigint = true
  } else f.crypto = true
  return true
}

function markNodeBuiltinOp(f: RuntimeFeatures, op: string): void {
  if (markCryptoOp(f, op)) return
  if (op.startsWith('zlib_') || op === 'web_cstream_new' || op === 'web_dstream_new') {
    if (op === 'zlib_constants') f.constants = true
    else {
      f.zlib = true
      if (op.startsWith('zlib_create') || op.startsWith('web_')) f.streams = true
      else if (!op.endsWith('Sync') && op !== 'zlib_crc32') f.async_rt = true
    }
  } else if (op.startsWith('cp_')) {
    f.child_proc = true
  } else if (
    op.startsWith('headers_') ||
    op.startsWith('request_') ||
    op.startsWith('response_') ||
    op.startsWith('formdata_') ||
    op === 'global_fetch'
  ) {
    f.http_web = true
    if (op === 'global_fetch') f.fetch = true
  } else if (op.startsWith('http_') || op.startsWith('https_')) {
    f.http_node = true
  } else if (op.startsWith('net_') || op.startsWith('dgram_') || op.startsWith('dns_')) {
    f.net = true
  } else if (
    op.startsWith('stream_') ||
    op.startsWith('rl_') ||
    op === 'web_rstream_new' ||
    op === 'web_wstream_new' ||
    op === 'web_tstream_new' ||
    op === 'web_tenc_stream_new' ||
    op === 'web_tdec_stream_new' ||
    op === 'qs_bytelength_new' ||
    op === 'qs_count_new'
  ) {
    f.streams = true
  } else if (op.startsWith('sc_') || op.startsWith('dc_') || op.startsWith('als_')) {
    f.als_diag = true
    if (op === 'dc_tracingChannel') f.lang_ops = true
    if (op.startsWith('sc_')) {
      f.streams = true
      f.json = true
    }
  } else if (
    op === 'process_argv0' ||
    op === 'process_execArgv' ||
    op === 'process_ppid' ||
    op === 'process_release' ||
    op === 'process_features' ||
    op === 'process_availableMemory' ||
    op === 'process_constrainedMemory' ||
    op === 'process_memoryUsage_rss' ||
    op === 'process_emitWarning' ||
    op === 'process_env_delete' ||
    op === 'process_env_has'
  ) {
    f.proc_more = true
  } else if (op.startsWith('tls_')) {
    f.tls = true
  } else if (op === 'ws_new') {
    f.ws = true
  } else if (op === 'mc_new' || op === 'bc_new' || op.startsWith('wt_')) {
    f.mc = true
  } else if (op.startsWith('test_')) {
    f.test_rt = true
  } else if (op === 'constants_all' || op === 'dom_exception_new') {
    f.constants = true
  } else if (op.startsWith('mod_')) {
    f.mod_builtin = true
  } else if (
    op.startsWith('util_') ||
    op.startsWith('assert_') ||
    op.startsWith('qs_') ||
    op.startsWith('console_') ||
    op.startsWith('tty_') ||
    op.startsWith('punycode_') ||
    op === 'global_encodeURI' ||
    op === 'global_decodeURI' ||
    op === 'global_encodeURIComponent' ||
    op === 'global_decodeURIComponent' ||
    op === 'global_atob' ||
    op === 'global_btoa' ||
    op === 'global_structuredClone'
  ) {
    f.util_web = true
    if (op === 'console_obj_new') f.streams = true
    if (
      op === 'global_structuredClone' ||
      op === 'util_aborted' ||
      op === 'util_transferableAbortSignal' ||
      op === 'util_transferableAbortController'
    )
      f.events = true
    if (op.startsWith('qs_')) f.url = true
    if (op === 'assert_match' || op === 'assert_doesNotMatch') f.regex = true
  }
}

function markBuiltinOp(f: RuntimeFeatures, op: string): void {
  if (!markCoreBuiltinOp(f, op)) markNodeBuiltinOp(f, op)
}

function closeFeatures(f: RuntimeFeatures): RuntimeFeatures {
  if (f.ws) {
    f.tls = true
    f.url = true
    f.events = true
  }
  if (f.tls) {
    f.net = true
    f.crypto_asym = true
  }
  if (f.http_node) {
    f.url = true
    f.async_rt = true
    f.binary = true
  }
  if (f.net) {
    f.async_rt = true
    f.binary = true
  }
  if (f.fetch) f.http_web = true
  if (f.http_web) {
    f.binary = true
    f.url = true
    f.json = true
    f.date = true
    f.async_rt = true
    f.events = true
  }
  if (f.mc) {
    f.async_rt = true
    f.events = true
    f.util_web = true
  }
  if (f.test_rt) {
    f.async_rt = true
    f.util_web = true
  }
  if (f.als_diag) {
    f.async_rt = true
    f.events = true
    f.binary = true
  }
  if (f.streams) {
    f.binary = true
    f.async_rt = true
    f.events = true
  }
  if (f.child_proc) {
    f.binary = true
    f.async_rt = true
  }
  if (f.zlib) f.binary = true
  if (f.crypto_asym) {
    f.crypto = true
    f.async_rt = true
  }
  if (f.crypto) f.binary = true
  if (f.events) f.async_rt = true
  if (f.util_web) {
    f.async_rt = true
    f.binary = true
    f.json = true
  }
  if (f.v8) f.binary = true
  if (f.url) f.binary = true
  if (f.fs_os) f.binary = true
  return f
}

function markMethodFeature(f: RuntimeFeatures, m: string): void {
  if (m === 'stream' && (f.binary || f.http_web)) f.streams = true
  if (m === 'match' || m === 'matchAll' || m === 'search') f.regex = true
  if (
    m === 'take' ||
    m === 'drop' ||
    m === 'toArray' ||
    m === 'call' ||
    m === 'apply' ||
    m === 'bind' ||
    m === 'toExponential' ||
    m === 'toPrecision' ||
    m === 'substr'
  ) {
    f.obj_extra = true
    if (m === 'take' || m === 'drop' || m === 'toArray') f.symbol = true
  }
  if (
    m === 'union' ||
    m === 'intersection' ||
    m === 'difference' ||
    m === 'symmetricDifference' ||
    m === 'isSubsetOf' ||
    m === 'isSupersetOf' ||
    m === 'isDisjointFrom'
  )
    f.obj_extra = true
  if (
    m.startsWith('readBig') ||
    m.startsWith('writeBig') ||
    m.startsWith('getBig') ||
    m.startsWith('setBig')
  )
    f.bigint = true
}

export function collectFeatures(functions: Compiled[]): RuntimeFeatures {
  const f = emptyFeatures()
  function walk(ir: IR) {
    const op = ir[0]
    if (op === 'bigint') f.bigint = true
    else if (op === 'isErrorNamed') f.obj_extra = true
    else if (op === 'isTagged') {
      const tagName = ir[1]
      if (tagName === 'DisposableStack' || tagName === 'AsyncDisposableStack') f.obj_extra = true
      else if (tagName === 'MessageEvent' || tagName === 'CloseEvent') f.events = true
      else if (tagName === 'URLPattern') f.url = true
      else if (tagName === 'PerformanceObserver') f.async_rt = true
      else if (tagName === 'DnsResolver') f.net = true
      else f.streams = true
    } else if (op === 'tryDispose') {
      f.obj_extra = true
      f.symbol = true
    } else if (op === 'classError' || op === 'classExprError') {
      f.obj_extra = true
      f.lang_ops = true
    } else if (
      op === '==' ||
      op === '!=' ||
      op === 'in' ||
      op === 'delete' ||
      op === 'hasPriv' ||
      op === 'getPriv' ||
      op === 'setPriv' ||
      op === 'stepPriv' ||
      op === 'callPriv' ||
      op === 'defineOwn'
    )
      f.lang_ops = true
    else if (op === 'str' && typeof ir[1] === 'string' && ir[1].startsWith('\x00'))
      f.lang_ops = true
    else if (op === 'builtin' && typeof ir[1] === 'string') {
      if (ir[1] === 'forin_keys') f.lang_ops = true
      else markBuiltinOp(f, ir[1])
      if (
        ir[1] === 'crypto_randomBytes' &&
        (ir.length >= 4 || (ir.length === 3 && Array.isArray(ir[2]) && ir[2][0] === 'spread'))
      )
        f.async_rt = true
    } else if (op === 'method' && typeof ir[1] === 'string') {
      markMethodFeature(f, ir[1])
    }
    for (const item of ir) if (Array.isArray(item)) walk(item)
  }
  for (const fn of functions) {
    if (fn[3]) f.async_rt = true
    for (const stmt of fn[2]) walk(stmt)
    if (fn[3]) {
      for (const st of fn[3]) for (const stmt of st[2]) walk(stmt)
    }
  }
  // Second pass for `.stream()` / `.body` / `.formData()` and iterator helpers
  let hasIterSrc = f.async_rt
  let hasIterHelper = false
  for (const fn of functions) {
    const checkSecond = (ir: IR) => {
      if (ir[0] === 'method' && typeof ir[1] === 'string') {
        const m = ir[1]
        if (m === 'stream' && (f.binary || f.http_web)) f.streams = true
        if (m === 'keys' || m === 'values' || m === 'entries') hasIterSrc = true
        if (
          m === 'map' ||
          m === 'filter' ||
          m === 'flatMap' ||
          m === 'reduce' ||
          m === 'forEach' ||
          m === 'some' ||
          m === 'every' ||
          m === 'find'
        )
          hasIterHelper = true
      }
      if (ir[0] === 'get' && f.http_web) {
        const key = ir[2]
        if (!Array.isArray(key) || key[0] !== 'str' || key[1] === 'body') f.streams = true
      }
      for (const item of ir) if (Array.isArray(item)) checkSecond(item)
    }
    for (const stmt of fn[2]) checkSecond(stmt)
    if (fn[3]) for (const st of fn[3]) for (const stmt of st[2]) checkSecond(stmt)
  }
  if (hasIterSrc && hasIterHelper) {
    f.obj_extra = true
    f.symbol = true
  }
  return closeFeatures(f)
}
