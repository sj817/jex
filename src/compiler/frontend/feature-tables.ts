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
  ffi: boolean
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
    ffi: false,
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

  if (f.fetch) {
    f.http_web = true
  }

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

  if (f.brotli) {
    f.zlib = true
  }
  if (f.zlib) {
    f.binary = true
  }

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

  if (f.crypto) {
    f.binary = true
  }
  if (f.events) {
    f.async_rt = true
  }

  if (f.util_web) {
    f.async_rt = true
    f.timers_obj = true
    f.binary = true
    f.json = true
  }

  if (f.intl) {
    f.symbol = true
  }
  if (f.v8) {
    f.binary = true
  }
  if (f.url) {
    f.binary = true
  }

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

  if (f.node_path || f.node_os || f.fs_core || f.fs_async) {
    f.fs_os = true
  }

  if (f.gen_rt || f.promise_comb || f.timers_obj || f.perf_extra) {
    f.async_rt = true
  }

  if (f.disposable) {
    f.obj_core = true
    f.symbol = true
    f.lang_ops = true
  }

  if (f.iter_helpers) {
    f.symbol = true
  }

  if (f.obj_core) {
    f.array_extra = true
    f.number_fmt = true
  }

  if (f.obj_core || f.number_fmt || f.iter_helpers || f.disposable) {
    f.obj_extra = true
  }

  return f
}

export {
  arrayExtraMethods,
  baseObjectOps,
  cryptoAsymOps,
  genIrOps,
  iterHelperMethods,
  procEventOps,
  procMoreOps,
  promiseCombOps,
  stackApiOps,
  statBigIntOps,
  timersObjOps,
} from './feature-ops.ts'
