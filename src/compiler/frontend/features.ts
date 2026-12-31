import type { Compiled, IR } from '../midend/ir.ts'
import {
  arrayExtraMethods,
  baseObjectOps,
  closeFeatures,
  cryptoAsymOps,
  emptyFeatures,
  genIrOps,
  iterHelperMethods,
  procEventOps,
  procMoreOps,
  promiseCombOps,
  type RuntimeFeatures,
  stackApiOps,
  statBigIntOps,
  timersObjOps,
} from './feature-tables.ts'

export type { RuntimeFeatures }

function markObjExtraOp(f: RuntimeFeatures, op: string): boolean {
  if (op === 'string_raw') {
    f.number_fmt = true
    return true
  }
  if (op === 'iter_from') {
    f.iter_helpers = true
    f.symbol = true
    return true
  }
  if (op === 'dstack_new' || op === 'adstack_new') {
    f.disposable = true
    if (op === 'adstack_new') f.async_rt = true
    return true
  }
  if (
    op.startsWith('error_new_') ||
    op === 'error_isError' ||
    op.startsWith('dispose_') ||
    op.startsWith('reflect_') ||
    op.startsWith('objproto_') ||
    op.startsWith('proto_') ||
    op === 'global_this_obj' ||
    op.startsWith('nav_') ||
    op === 'global_escape' ||
    op === 'global_unescape' ||
    op === 'map_groupBy' ||
    op === 'regex_escape' ||
    (op.startsWith('object_') && !baseObjectOps.has(op))
  ) {
    f.obj_core = true
    if (op.startsWith('dispose_')) f.symbol = true
    if (
      op.startsWith('reflect_') ||
      op === 'global_this_obj' ||
      op === 'object_defineProperty' ||
      op === 'object_defineProperties' ||
      op === 'object_create'
    )
      f.lang_ops = true
    if (op === 'reflect_ownKeys') f.symbol = true
    if (op === 'proto_regexp') f.regex = true
    if (op === 'proto_date') f.date = true
    if (op === 'proto_weakmap' || op === 'proto_weakset') f.weak = true
    if (op === 'dispose_async') f.async_rt = true
    return true
  }
  return false
}

function markFsOsOp(f: RuntimeFeatures, op: string): boolean {
  if (op === 'fs_constants' || op === 'os_constants') {
    f.constants = true
    return true
  }
  if (op.startsWith('path_') || op.startsWith('posix_') || op.startsWith('win32_')) {
    f.node_path = true
    return true
  }
  if (op.startsWith('os_')) {
    f.node_os = true
    if (op === 'os_userInfo') f.binary = true
    return true
  }
  if (!op.startsWith('fs_') && !op.startsWith('fsp_') && op !== 'process_chdir') return false
  f.fs_core = true
  if (op.startsWith('fs_cb_') || op === 'fs_watch' || op === 'fsp_watch') f.fs_async = true
  if (
    op.startsWith('fsp_') ||
    op === 'fs_watchFile' ||
    op === 'fs_unwatchFile' ||
    op === 'fs_openAsBlob'
  )
    f.async_rt = true
  if (op === 'fs_watchFile' || op === 'fs_unwatchFile') f.timers_obj = true
  if (op === 'fs_watch' || op === 'fsp_watch') {
    f.events = true
    f.gen_rt = true
  }
  if (op === 'fsp_watch' || op === 'fsp_open' || op === 'fsp_opendir' || op === 'fs_opendirSync') {
    f.symbol = true
    f.gen_rt = true
  }
  if (op === 'fs_mkdtempDisposableSync' || op === 'fsp_mkdtempDisposable') f.symbol = true
  if (op === 'fs_openAsBlob') f.date = true
  if (op === 'fs_createReadStream' || op === 'fs_createWriteStream') f.streams = true
  return true
}

function markCoreBuiltinOp(f: RuntimeFeatures, op: string): boolean {
  if (op === 'weakmap_new' || op === 'weakset_new' || op === 'weakref_new') f.weak = true
  else if (op === 'finalization_registry_new') {
    f.weak = true
    f.async_rt = true
  } else if (op === 'proxy_new' || op === 'proxy_revocable') f.proxy = true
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
    if (op === 'array_fromAsync') {
      f.gen_rt = true
      f.symbol = true
    }
    if (promiseCombOps.has(op)) f.promise_comb = true
    if (timersObjOps.has(op) || op.startsWith('tp_') || op === 'perf_timeOrigin')
      f.timers_obj = true
    if (op.startsWith('tp_')) f.events = true
    if (op === 'tp_setInterval') {
      f.symbol = true
      f.gen_rt = true
    }
    if (op.startsWith('perf_') && op !== 'perf_now' && op !== 'perf_timeOrigin') f.perf_extra = true
    if (op === 'perf_createHistogram' || op === 'perf_monitorEventLoopDelay') f.lang_ops = true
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
  } else if (markFsOsOp(f, op)) {
    return true
  } else if (op.startsWith('url_') || op.startsWith('urlparams_')) {
    f.url = true
    if (
      op === 'url_fileURLToPath' ||
      op === 'url_pathToFileURL' ||
      op === 'url_fileURLToPathBuffer'
    )
      f.node_path = true
    if (
      op === 'url_domainToASCII' ||
      op === 'url_domainToUnicode' ||
      op === 'url_format' ||
      op === 'url_urlToHttpOptions' ||
      op === 'url_parse_legacy'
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
    procEventOps.has(op)
  ) {
    f.events = true
    if (
      op === 'events_addAbortListener' ||
      op === 'events_on' ||
      op === 'events_errorMonitor' ||
      op === 'events_captureRejectionSymbol'
    )
      f.symbol = true
    if (op === 'events_on') f.gen_rt = true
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
  } else if (cryptoAsymOps.has(op)) {
    f.crypto_asym = true
    if (op.includes('Prime')) f.bigint = true
  } else f.crypto = true
  return true
}

function markUtilWebOp(f: RuntimeFeatures, op: string): void {
  if (
    !op.startsWith('util_') &&
    !op.startsWith('assert_') &&
    !op.startsWith('qs_') &&
    !op.startsWith('console_') &&
    !op.startsWith('tty_') &&
    !op.startsWith('punycode_') &&
    op !== 'global_encodeURI' &&
    op !== 'global_decodeURI' &&
    op !== 'global_encodeURIComponent' &&
    op !== 'global_decodeURIComponent' &&
    op !== 'global_atob' &&
    op !== 'global_btoa' &&
    op !== 'global_structuredClone'
  )
    return
  f.util_web = true
  if (op === 'console_obj_new') f.streams = true
  if (op === 'tty_read_stream_new' || op === 'tty_write_stream_new') f.events = true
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

function markNodeBuiltinOp(f: RuntimeFeatures, op: string): void {
  if (markCryptoOp(f, op)) return
  if (op.startsWith('zlib_') || op === 'web_cstream_new' || op === 'web_dstream_new') {
    if (op === 'zlib_constants') f.constants = true
    else {
      f.zlib = true
      if (op.includes('brotli') || op.includes('Brotli')) f.brotli = true
      if (op.startsWith('zlib_create') || op.startsWith('web_')) f.streams = true
      else if (!op.endsWith('Sync') && op !== 'zlib_crc32') f.async_rt = true
    }
  } else if (op.startsWith('sqlite_')) {
    f.sqlite = true
    f.binary = true
    f.symbol = true
    f.lang_ops = true
    f.bigint = true
    if (op === 'sqlite_backup') f.async_rt = true
  } else if (
    op === 'cp_fork' ||
    op === 'process_send' ||
    op === 'process_get_send' ||
    op === 'process_connected' ||
    op === 'process_disconnect'
  ) {
    f.cp_ipc = true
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
  } else if (op.startsWith('http2_')) {
    f.http2 = true
  } else if (op.startsWith('http_') || op.startsWith('https_')) {
    f.http_node = true
    if (op === 'https_createServer') {
      f.tls = true
      f.mbedtls = true
      f.lang_ops = true
    } else if (op === 'https_request' || op === 'https_get') {
      f.tls = true
    }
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
    op === 'process_binding' ||
    op === 'process_sourceMapsEnabled' ||
    op === 'process_setSourceMapsEnabled'
  ) {
    f.process_binding = true
    if (op === 'process_binding') {
      f.constants = true
      f.fs_core = true
      f.node_os = true
    }
  } else if (op === 'process_dlopen') {
    f.napi = true
  } else if (procMoreOps.has(op)) {
    f.proc_more = true
    if (op === 'process_loadEnvFile') f.fs_core = true
    if (
      op === 'process_object' ||
      (op.startsWith('process_stdin_') && op !== 'process_stdin_isTTY')
    ) {
      f.events = true
      f.binary = true
      f.async_rt = true
    }
  } else if (op.startsWith('intl_')) {
    f.intl = true
  } else if (op.startsWith('tls_')) {
    f.tls = true
    if (op === 'tls_createServer') {
      f.mbedtls = true
      f.lang_ops = true
    }
  } else if (op === 'ws_new') {
    f.ws = true
  } else if (op === 'mc_new' || op === 'bc_new' || op.startsWith('wt_')) {
    f.mc = true
    if (op === 'wt_worker_new') f.streams = true
    if (op === 'wt_SHARE_ENV') f.symbol = true
  } else if (op.startsWith('test_')) {
    f.test_rt = true
    if (op === 'test_rep_spec') f.streams = true
    if (op === 'test_snapshot_setDefaultSerializers' || op === 'test_snapshot_setResolvePath')
      f.fs_core = true
  } else if (op === 'constants_all' || op === 'dom_exception_new') {
    f.constants = true
  } else if (op.startsWith('mod_')) {
    f.mod_builtin = true
    if (op === 'mod_dynamic_import') f.async_rt = f.json = f.fs_core = f.url = true
  } else markUtilWebOp(f, op)
}

function markBuiltinOp(f: RuntimeFeatures, op: string): void {
  if (op.startsWith('process_')) f.proc_base = true
  if (op === 'call_computed') f.array_extra = true
  if (stackApiOps.has(op)) f.stack_api = true
  if (!markCoreBuiltinOp(f, op)) markNodeBuiltinOp(f, op)
}

function markMethodFeature(f: RuntimeFeatures, m: string): void {
  if (arrayExtraMethods.has(m)) f.array_extra = true
  if (m === 'stream' && (f.binary || f.http_web)) f.streams = true
  if (m === 'match' || m === 'matchAll' || m === 'search') f.regex = true
  if (m === 'toExponential' || m === 'toPrecision' || m === 'substr') f.number_fmt = true
  if (m === 'take' || m === 'drop' || m === 'toArray') {
    f.iter_helpers = true
    f.symbol = true
  }
  if (
    m === 'call' ||
    m === 'apply' ||
    m === 'bind' ||
    m === 'union' ||
    m === 'intersection' ||
    m === 'difference' ||
    m === 'symmetricDifference' ||
    m === 'isSubsetOf' ||
    m === 'isSupersetOf' ||
    m === 'isDisjointFrom'
  )
    f.obj_core = true
  if (
    m === 'normalize' ||
    m === 'localeCompare' ||
    m === 'toLocaleString' ||
    m === 'toLocaleDateString' ||
    m === 'toLocaleTimeString'
  )
    f.intl = true
  if (
    m.startsWith('readBig') ||
    m.startsWith('writeBig') ||
    m.startsWith('getBig') ||
    m.startsWith('setBig')
  )
    f.bigint = true
}

function markTaggedFeature(f: RuntimeFeatures, tagName: unknown): void {
  if (tagName === 'DisposableStack' || tagName === 'AsyncDisposableStack') f.disposable = true
  else if (tagName === 'MessageEvent' || tagName === 'CloseEvent') f.events = true
  else if (tagName === 'URLPattern') f.url = true
  else if (tagName === 'PerformanceObserver') f.perf_extra = true
  else if (tagName === 'DnsResolver') f.net = true
  else if (tagName === 'FsStats' || tagName === 'FsDirent') f.fs_core = true
  else if (
    tagName === 'HttpAgent' ||
    tagName === 'HttpsAgent' ||
    (typeof tagName === 'string' && tagName.startsWith('Http'))
  )
    f.http_node = true
  else if (tagName === 'TlsServer') f.tls = true
  else if (tagName === 'DatabaseSync' || tagName === 'StatementSync' || tagName === 'Session')
    f.sqlite = true
  else if (tagName === 'AsyncResource') f.als_diag = true
  else if (tagName === 'TtyReadStream' || tagName === 'TtyWriteStream') {
    f.util_web = true
    f.events = true
  } else if (tagName === 'NodeModule' || tagName === 'SourceMap') f.mod_builtin = true
  else if (tagName === 'Worker') f.mc = true
  else if (typeof tagName === 'string' && tagName.startsWith('Intl')) f.intl = true
  else f.streams = true
}

function runSecondPass(f: RuntimeFeatures, functions: Compiled[]): void {
  let hasIterSrc = f.gen_rt
  let hasIterHelper = false
  const checkSecond = (ir: IR) => {
    if (ir[0] === 'method' && typeof ir[1] === 'string') {
      const m = ir[1]
      if (m === 'stream' && (f.binary || f.http_web)) f.streams = true
      if (f.fs_core && m === 'stat' && ir.length >= 4) f.bigint = true
      if (
        f.fs_core &&
        (m === 'createReadStream' ||
          m === 'createWriteStream' ||
          m === 'readableWebStream' ||
          m === 'readLines')
      )
        f.streams = true
      if (m === 'keys' || m === 'values' || m === 'entries') hasIterSrc = true
      if (iterHelperMethods.has(m)) hasIterHelper = true
    }
    if (ir[0] === 'get' && f.http_web) {
      const key = ir[2]
      if (!Array.isArray(key) || key[0] !== 'str' || key[1] === 'body') f.streams = true
    }
    for (const item of ir) if (Array.isArray(item)) checkSecond(item)
  }
  for (const fn of functions) {
    for (const stmt of fn[2]) checkSecond(stmt)
    if (fn[3]) for (const st of fn[3]) for (const stmt of st[2]) checkSecond(stmt)
  }
  if (hasIterSrc && hasIterHelper) {
    f.iter_helpers = true
    f.symbol = true
  }
}

export function collectFeatures(functions: Compiled[]): RuntimeFeatures {
  const f = emptyFeatures()
  let hasGlobalThis = false
  function walk(ir: IR) {
    const op = ir[0]
    if (op === 'bigint') f.bigint = true
    else if (op === 'isErrorNamed') f.obj_core = true
    else if (op === 'isTagged') markTaggedFeature(f, ir[1])
    else if (op === 'tryDispose') {
      f.obj_core = true
      f.symbol = true
    } else if (op === 'classError' || op === 'classExprError') {
      f.obj_core = true
      f.lang_ops = true
      const baseIr = op === 'classError' ? ir[2] : ir[3]
      if (Array.isArray(baseIr) && baseIr[0] === 'str' && baseIr[1] === 'EventEmitter')
        f.events = true
      if (Array.isArray(baseIr) && baseIr[0] === 'str' && baseIr[1] === 'AsyncResource')
        f.als_diag = true
    } else if (genIrOps.has(op)) f.gen_rt = true
    else if (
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
      if (ir[1] === 'global_this_obj') hasGlobalThis = true
      if (ir[1] === 'forin_keys' || ir[1] === 'error_ctor_call') f.lang_ops = true
      else markBuiltinOp(f, ir[1])
      if (
        (ir[1] === 'process_on' || ir[1] === 'process_once' || ir[1] === 'process_addListener') &&
        Array.isArray(ir[2]) &&
        ir[2][0] === 'str' &&
        (ir[2][1] === 'message' || ir[2][1] === 'disconnect')
      )
        f.cp_ipc = true
      if (
        ir[1] === 'crypto_randomBytes' &&
        (ir.length >= 4 || (ir.length === 3 && Array.isArray(ir[2]) && ir[2][0] === 'spread'))
      )
        f.async_rt = true
      if (ir.length >= 4 && statBigIntOps.has(ir[1])) f.bigint = true
    } else if (op === 'method' && typeof ir[1] === 'string') {
      markMethodFeature(f, ir[1])
    }
    for (const item of ir) if (Array.isArray(item)) walk(item)
  }
  for (const fn of functions) {
    if (fn[3]) f.async_rt = true
    if (fn[4] === 'gen' || fn[4] === 'async_gen') f.gen_rt = true
    for (const stmt of fn[2]) walk(stmt)
    if (fn[3]) for (const st of fn[3]) for (const stmt of st[2]) walk(stmt)
  }
  runSecondPass(f, functions)
  closeFeatures(f)
  if (hasGlobalThis && f.async_rt) f.promise_comb = true
  return f
}
