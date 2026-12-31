import {
  baseObjectOps,
  procEventOps,
  promiseCombOps,
  type RuntimeFeatures,
  timersObjOps,
} from './feature-tables.ts'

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
    if (op === 'adstack_new') {
      f.async_rt = true
    }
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
    if (op.startsWith('dispose_')) {
      f.symbol = true
    }
    if (
      op.startsWith('reflect_') ||
      op === 'global_this_obj' ||
      op === 'object_defineProperty' ||
      op === 'object_defineProperties' ||
      op === 'object_create'
    ) {
      f.lang_ops = true
    }
    if (op === 'reflect_ownKeys') {
      f.symbol = true
    }
    if (op === 'proto_regexp') {
      f.regex = true
    }
    if (op === 'proto_date') {
      f.date = true
    }
    if (op === 'proto_weakmap' || op === 'proto_weakset') {
      f.weak = true
    }
    if (op === 'dispose_async') {
      f.async_rt = true
    }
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
    if (op === 'os_userInfo') {
      f.binary = true
    }
    return true
  }

  if (!op.startsWith('fs_') && !op.startsWith('fsp_') && op !== 'process_chdir') {
    return false
  }

  f.fs_core = true

  if (op.startsWith('fs_cb_') || op === 'fs_watch' || op === 'fsp_watch') {
    f.fs_async = true
  }

  if (
    op.startsWith('fsp_') ||
    op === 'fs_watchFile' ||
    op === 'fs_unwatchFile' ||
    op === 'fs_openAsBlob'
  ) {
    f.async_rt = true
  }

  if (op === 'fs_watchFile' || op === 'fs_unwatchFile') {
    f.timers_obj = true
  }

  if (op === 'fs_watch' || op === 'fsp_watch') {
    f.events = true
    f.gen_rt = true
  }

  if (op === 'fsp_watch' || op === 'fsp_open' || op === 'fsp_opendir' || op === 'fs_opendirSync') {
    f.symbol = true
    f.gen_rt = true
  }

  if (op === 'fs_mkdtempDisposableSync' || op === 'fsp_mkdtempDisposable') {
    f.symbol = true
  }

  if (op === 'fs_openAsBlob') {
    f.date = true
  }

  if (op === 'fs_createReadStream' || op === 'fs_createWriteStream') {
    f.streams = true
  }

  return true
}

export function markCoreBuiltinOp(f: RuntimeFeatures, op: string): boolean {
  if (op === 'weakmap_new' || op === 'weakset_new' || op === 'weakref_new') {
    f.weak = true
  } else if (op === 'finalization_registry_new') {
    f.weak = true
    f.async_rt = true
  } else if (op === 'proxy_new' || op === 'proxy_revocable') {
    f.proxy = true
  } else if (markObjExtraOp(f, op)) {
    return true
  } else if (op === 'global_BigInt' || op.startsWith('bigint_') || op === 'process_hrtime_bigint') {
    f.bigint = true
  } else if (
    op === 'global_Symbol' ||
    op.startsWith('symbol_') ||
    op === 'object_getOwnPropertySymbols'
  ) {
    f.symbol = true
  } else if (op.startsWith('v8_')) {
    f.v8 = true
  } else if (op.startsWith('json_')) {
    f.json = true
  } else if (op.startsWith('date_')) {
    f.date = true
  } else if (op.startsWith('regex_') && op !== 'regex_escape') {
    f.regex = true
  } else if (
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
    if (promiseCombOps.has(op)) {
      f.promise_comb = true
    }
    if (timersObjOps.has(op) || op.startsWith('tp_') || op === 'perf_timeOrigin') {
      f.timers_obj = true
    }
    if (op.startsWith('tp_')) {
      f.events = true
    }
    if (op === 'tp_setInterval') {
      f.symbol = true
      f.gen_rt = true
    }
    if (op.startsWith('perf_') && op !== 'perf_now' && op !== 'perf_timeOrigin') {
      f.perf_extra = true
    }
    if (op === 'perf_createHistogram' || op === 'perf_monitorEventLoopDelay') {
      f.lang_ops = true
    }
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
    if (op.startsWith('ta_bigint64_') || op.startsWith('ta_biguint64_')) {
      f.bigint = true
    }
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
    ) {
      f.node_path = true
    }
    if (
      op === 'url_domainToASCII' ||
      op === 'url_domainToUnicode' ||
      op === 'url_format' ||
      op === 'url_urlToHttpOptions' ||
      op === 'url_parse_legacy'
    ) {
      f.util_web = true
    }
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
    ) {
      f.symbol = true
    }
    if (op === 'events_on') {
      f.gen_rt = true
    }
  } else {
    return false
  }
  return true
}
