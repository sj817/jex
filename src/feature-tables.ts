export type RuntimeFeatures = {
  lang_ops: boolean
  array_extra: boolean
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
}

export function emptyFeatures(): RuntimeFeatures {
  return {
    lang_ops: false,
    array_extra: false,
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
  }
}

export function closeFeatures(f: RuntimeFeatures): RuntimeFeatures {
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
  if (f.proxy) {
    f.obj_extra = true
    f.lang_ops = true
  }
  if (f.napi) {
    f.binary = true
    f.lang_ops = true
  }
  if (f.mod_builtin) {
    f.json = true
    f.fs_os = true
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
    f.binary = true
    f.json = true
  }
  if (f.intl) f.symbol = true
  if (f.v8) f.binary = true
  if (f.url) f.binary = true
  if (f.fs_os) f.binary = true
  if (f.obj_extra) f.array_extra = true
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
