import { cryptoAsymOps, procMoreOps, type RuntimeFeatures, stackApiOps } from './feature-tables.ts'
import { markCoreBuiltinOp } from './features-core.ts'

function markCryptoOp(f: RuntimeFeatures, op: string): boolean {
  if (op.startsWith('subtle_')) {
    f.crypto_asym = true
    if (op === 'subtle_wrapKey' || op === 'subtle_unwrapKey') {
      f.json = true
    }

    return true
  }

  if (!op.startsWith('crypto_')) {
    return false
  }

  if (op === 'crypto_constants') {
    f.constants = true
  } else if (op === 'crypto_getRandomValues') {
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
    if (op.includes('Prime')) {
      f.bigint = true
    }
  } else {
    f.crypto = true
  }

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
  ) {
    return
  }

  f.util_web = true
  if (op === 'console_obj_new') {
    f.streams = true
  }

  if (op === 'tty_read_stream_new' || op === 'tty_write_stream_new') {
    f.events = true
  }

  if (
    op === 'global_structuredClone' ||
    op === 'util_aborted' ||
    op === 'util_transferableAbortSignal' ||
    op === 'util_transferableAbortController'
  ) {
    f.events = true
  }

  if (op.startsWith('qs_')) {
    f.url = true
  }

  if (op === 'assert_match' || op === 'assert_doesNotMatch') {
    f.regex = true
  }
}

function markNodeBuiltinOp(f: RuntimeFeatures, op: string): void {
  if (markCryptoOp(f, op)) {
    return
  }
  if (op.startsWith('zlib_') || op === 'web_cstream_new' || op === 'web_dstream_new') {
    if (op === 'zlib_constants') {
      f.constants = true
    } else {
      f.zlib = true
      if (op.includes('brotli') || op.includes('Brotli')) {
        f.brotli = true
      }

      if (op.startsWith('zlib_create') || op.startsWith('web_')) {
        f.streams = true
      } else if (!op.endsWith('Sync') && op !== 'zlib_crc32') {
        f.async_rt = true
      }
    }
  } else if (op.startsWith('sqlite_')) {
    f.sqlite = true
    f.binary = true
    f.symbol = true
    f.lang_ops = true
    f.bigint = true
    if (op === 'sqlite_backup') {
      f.async_rt = true
    }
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
    if (op === 'global_fetch') {
      f.fetch = true
    }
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
    if (op === 'dc_tracingChannel') {
      f.lang_ops = true
    }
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
  } else if (op.startsWith('ffi_')) {
    f.ffi = true
  } else if (procMoreOps.has(op)) {
    f.proc_more = true
    if (op === 'process_loadEnvFile') {
      f.fs_core = true
    }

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
    if (op === 'wt_worker_new') {
      f.streams = true
    }
    if (op === 'wt_SHARE_ENV') {
      f.symbol = true
    }
  } else if (op.startsWith('test_')) {
    f.test_rt = true
    if (op === 'test_rep_spec') {
      f.streams = true
    }

    if (op === 'test_snapshot_setDefaultSerializers' || op === 'test_snapshot_setResolvePath') {
      f.fs_core = true
    }
  } else if (op === 'constants_all' || op === 'dom_exception_new') {
    f.constants = true
  } else if (op.startsWith('mod_')) {
    f.mod_builtin = true
    if (op === 'mod_dynamic_import') {
      f.async_rt = f.json = f.fs_core = f.url = true
    }
    if (op === 'mod_createRequire' || op === 'mod_extensions' || op === 'mod_dynamic_import') {
      f.napi = true
    }
  } else {
    markUtilWebOp(f, op)
  }
}

export function markBuiltinOp(f: RuntimeFeatures, op: string): void {
  if (op.startsWith('process_')) {
    f.proc_base = true
  }
  if (op === 'call_computed') {
    f.array_extra = true
  }

  if (stackApiOps.has(op)) {
    f.stack_api = true
  }
  if (!markCoreBuiltinOp(f, op)) {
    markNodeBuiltinOp(f, op)
  }
}
