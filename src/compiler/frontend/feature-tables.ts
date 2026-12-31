export type RuntimeFeatures = {
  lang_ops: boolean
  array_extra: boolean
  weak: boolean
  obj_extra: boolean
  obj_core: boolean
  number_fmt: boolean
  iter_helpers: boolean
  disposable: boolean
  bigint: boolean
  symbol: boolean
  v8: boolean
  json: boolean
  date: boolean
  regex: boolean
  async_rt: boolean
  gen_rt: boolean
  promise_comb: boolean
  timers_obj: boolean
  perf_extra: boolean
  binary: boolean
  fs_os: boolean
  node_path: boolean
  node_os: boolean
  fs_core: boolean
  fs_async: boolean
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
  proc_base: boolean
  proc_more: boolean
  intl: boolean
  sqlite: boolean
  brotli: boolean
  mbedtls: boolean
  http2: boolean
  proxy: boolean
  cp_ipc: boolean
  process_binding: boolean
  napi: boolean
  stack_api: boolean
}

export function emptyFeatures(): RuntimeFeatures {
  return {
    lang_ops: false,
    array_extra: false,
    weak: false,
    obj_extra: false,
    obj_core: false,
    number_fmt: false,
    iter_helpers: false,
    disposable: false,
    bigint: false,
    symbol: false,
    v8: false,
    json: false,
    date: false,
    regex: false,
    async_rt: false,
    gen_rt: false,
    promise_comb: false,
    timers_obj: false,
    perf_extra: false,
    binary: false,
    fs_os: false,
    node_path: false,
    node_os: false,
    fs_core: false,
    fs_async: false,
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
    proc_base: false,
    proc_more: false,
    intl: false,
    sqlite: false,
    brotli: false,
    mbedtls: false,
    http2: false,
    proxy: false,
    cp_ipc: false,
    process_binding: false,
    napi: false,
    stack_api: false,
  }
}

function closeNodeFeatures(f: RuntimeFeatures): void {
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
    f.gen_rt = true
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
    f.gen_rt = true
  }
  if (f.child_proc) {
    f.binary = true
    f.async_rt = true
  }
  if (f.brotli) f.zlib = true
  if (f.zlib) f.binary = true
  if (f.sqlite) {
    f.binary = true
    f.symbol = true
    f.lang_ops = true
    f.bigint = true
  }
  if (f.http2) {
    f.async_rt = true
    f.binary = true
    f.lang_ops = true
    f.mbedtls = true
  }
}

export function closeFeatures(f: RuntimeFeatures): RuntimeFeatures {
  closeNodeFeatures(f)
  if (f.proxy) {
    f.obj_core = true
    f.lang_ops = true
  }
  if (f.napi) {
    f.binary = true
    f.lang_ops = true
  }
  if (f.mod_builtin) {
    f.json = true
    f.fs_core = true
    f.node_os = true
    f.url = true
  }
  if (f.cp_ipc) {
    f.lang_ops = true
    f.json = true
    f.events = true
    f.async_rt = true
  }
  if (f.crypto_asym) {
    f.crypto = true
    f.async_rt = true
    f.mbedtls = true
  }
  if (f.crypto) f.binary = true
  if (f.events) f.async_rt = true
  if (f.util_web) {
    f.async_rt = true
    f.timers_obj = true
    f.binary = true
    f.json = true
  }
  if (f.intl) f.symbol = true
  if (f.v8) f.binary = true
  if (f.url) f.binary = true
  if (f.perf_extra) {
    f.timers_obj = true
    f.async_rt = true
  }
  if (f.fs_async) {
    f.fs_core = true
    f.async_rt = true
    f.timers_obj = true
  }
  if (f.fs_core) {
    f.node_path = true
    f.binary = true
  }
  if (f.node_path || f.node_os || f.fs_core || f.fs_async) f.fs_os = true
  if (f.gen_rt || f.promise_comb || f.timers_obj || f.perf_extra) f.async_rt = true
  if (f.disposable) {
    f.obj_core = true
    f.symbol = true
    f.lang_ops = true
  }
  if (f.iter_helpers) f.symbol = true
  if (f.obj_core) {
    f.array_extra = true
    f.number_fmt = true
  }
  if (f.obj_core || f.number_fmt || f.iter_helpers || f.disposable) f.obj_extra = true
  return f
}

export const procMoreOps = new Set([
  'process_exitCode',
  'process_set_exitCode',
  'process_cpuUsage',
  'process_resourceUsage',
  'process_stdin_isTTY',
  'process_stdout_isTTY',
  'process_stderr_isTTY',
  'process_argv0',
  'process_execArgv',
  'process_ppid',
  'process_release',
  'process_features',
  'process_availableMemory',
  'process_constrainedMemory',
  'process_memoryUsage_rss',
  'process_emitWarning',
  'process_env_delete',
  'process_env_has',
  'process_loadEnvFile',
  'process_kill',
  'process_umask',
  'process_abort',
  'process_getActiveResourcesInfo',
  'process_setUncaughtExceptionCaptureCallback',
  'process_hasUncaughtExceptionCaptureCallback',
  'process_allowedNodeEnvironmentFlags',
  'process_object',
  'process_stdout_columns',
  'process_stdout_rows',
  'process_stdout_hasColors',
  'process_stderr_columns',
  'process_stderr_rows',
  'process_stderr_hasColors',
  'process_defaultApp',
  'process_set_title',
  'process_stdio_event_noop',
  'process_stdin_setEncoding',
  'process_stdin_on',
  'process_stdin_once',
  'process_stdin_off',
  'process_stdin_removeAllListeners',
  'process_stdin_resume',
  'process_stdin_pause',
  'process_stdin_destroy',
])

export const procEventOps = new Set([
  'process_on',
  'process_addListener',
  'process_once',
  'process_prependListener',
  'process_prependOnceListener',
  'process_off',
  'process_removeListener',
  'process_removeAllListeners',
  'process_emit',
  'process_listenerCount',
  'process_listeners',
  'process_eventNames',
])

export const cryptoAsymOps = new Set([
  'crypto_generateKeyPairSync',
  'crypto_generateKeySync',
  'crypto_generateKeyPair',
  'crypto_generateKey',
  'crypto_createSecretKey',
  'crypto_createPublicKey',
  'crypto_createPrivateKey',
  'crypto_createSign',
  'crypto_createVerify',
  'crypto_randomFillSync',
  'crypto_getCurves',
  'crypto_sign',
  'crypto_verify',
  'crypto_publicEncrypt',
  'crypto_privateDecrypt',
  'crypto_privateEncrypt',
  'crypto_publicDecrypt',
  'crypto_diffieHellman',
  'crypto_createECDH',
  'crypto_ecdh_convertKey',
  'crypto_createDiffieHellman',
  'crypto_getDiffieHellman',
  'crypto_generatePrimeSync',
  'crypto_checkPrimeSync',
  'crypto_generatePrime',
  'crypto_checkPrime',
  'crypto_keyObject_from',
  'crypto_x509_new',
  'crypto_encapsulate',
  'crypto_decapsulate',
  'crypto_parsePKCS12',
])

export const baseObjectOps = new Set([
  'object_keys',
  'object_values',
  'object_entries',
  'object_fromEntries',
  'object_assign',
  'object_hasOwn',
  'object_is',
  'object_getOwnPropertySymbols',
])

export const arrayExtraMethods = new Set([
  'concat',
  'flat',
  'flatMap',
  'reduceRight',
  'findLast',
  'findLastIndex',
  'lastIndexOf',
  'reverse',
  'toReversed',
  'sort',
  'toSorted',
  'shift',
  'unshift',
  'splice',
  'toSpliced',
  'fill',
  'copyWithin',
  'with',
])

export const statBigIntOps = new Set([
  'fs_statSync',
  'fs_lstatSync',
  'fs_fstatSync',
  'fsp_stat',
  'fsp_lstat',
  'fs_cb_stat',
  'fs_cb_lstat',
  'fs_cb_fstat',
])

export const iterHelperMethods = new Set([
  'map',
  'filter',
  'flatMap',
  'reduce',
  'forEach',
  'some',
  'every',
  'find',
])

export const genIrOps = new Set([
  'genYield',
  'genResume',
  'genResumeRaw',
  'genDelInit',
  'genDelStep',
  'asyncForAwaitInit',
  'asyncForAwaitNext',
  'asyncForAwaitStep',
  'asyncIterNext',
])

export const promiseCombOps = new Set([
  'promise_all',
  'promise_allSettled',
  'promise_race',
  'promise_any',
  'promise_withResolvers',
  'promise_try',
])

export const timersObjOps = new Set([
  'global_setTimeout',
  'global_clearTimeout',
  'global_setInterval',
  'global_clearInterval',
  'global_setImmediate',
  'global_clearImmediate',
])

export const stackApiOps = new Set([
  'error_captureStackTrace',
  'error_get_stackTraceLimit',
  'error_set_stackTraceLimit',
  'error_get_prepareStackTrace',
  'error_set_prepareStackTrace',
])
