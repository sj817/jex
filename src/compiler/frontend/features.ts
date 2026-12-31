import type { Compiled, IR } from '../midend/ir.ts'
import {
  arrayExtraMethods,
  closeFeatures,
  emptyFeatures,
  genIrOps,
  iterHelperMethods,
  type RuntimeFeatures,
  statBigIntOps,
} from './feature-tables.ts'
import { markBuiltinOp } from './features-node.ts'

export type { RuntimeFeatures }

function markMethodFeature(f: RuntimeFeatures, m: string): void {
  if (arrayExtraMethods.has(m)) {
    f.array_extra = true
  }

  if (m === 'stream' && (f.binary || f.http_web)) {
    f.streams = true
  }

  if (m === 'match' || m === 'matchAll' || m === 'search') {
    f.regex = true
  }

  if (m === 'toExponential' || m === 'toPrecision' || m === 'substr') {
    f.number_fmt = true
  }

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
  ) {
    f.obj_core = true
  }

  if (
    m === 'normalize' ||
    m === 'localeCompare' ||
    m === 'toLocaleString' ||
    m === 'toLocaleDateString' ||
    m === 'toLocaleTimeString'
  ) {
    f.intl = true
  }

  if (
    m.startsWith('readBig') ||
    m.startsWith('writeBig') ||
    m.startsWith('getBig') ||
    m.startsWith('setBig')
  ) {
    f.bigint = true
  }
}

function markTaggedFeature(f: RuntimeFeatures, tagName: unknown): void {
  if (tagName === 'DisposableStack' || tagName === 'AsyncDisposableStack') {
    f.disposable = true
  } else if (tagName === 'MessageEvent' || tagName === 'CloseEvent') {
    f.events = true
  } else if (tagName === 'URLPattern') {
    f.url = true
  } else if (tagName === 'PerformanceObserver') {
    f.perf_extra = true
  } else if (tagName === 'DnsResolver') {
    f.net = true
  } else if (tagName === 'FsStats' || tagName === 'FsDirent') {
    f.fs_core = true
  } else if (
    tagName === 'HttpAgent' ||
    tagName === 'HttpsAgent' ||
    (typeof tagName === 'string' && tagName.startsWith('Http'))
  ) {
    f.http_node = true
  } else if (tagName === 'TlsServer') {
    f.tls = true
  } else if (tagName === 'DatabaseSync' || tagName === 'StatementSync' || tagName === 'Session') {
    f.sqlite = true
  } else if (tagName === 'AsyncResource') {
    f.als_diag = true
  } else if (tagName === 'TtyReadStream' || tagName === 'TtyWriteStream') {
    f.util_web = true
    f.events = true
  } else if (tagName === 'NodeModule' || tagName === 'SourceMap') {
    f.mod_builtin = true
  } else if (tagName === 'Worker') {
    f.mc = true
  } else if (typeof tagName === 'string' && tagName.startsWith('Intl')) {
    f.intl = true
  } else {
    f.streams = true
  }
}

function runSecondPass(f: RuntimeFeatures, functions: Compiled[]): void {
  let hasIterSrc = f.gen_rt
  let hasIterHelper = false
  const checkSecond = (ir: IR) => {
    if (ir[0] === 'method' && typeof ir[1] === 'string') {
      const m = ir[1]
      if (m === 'stream' && (f.binary || f.http_web)) {
        f.streams = true
      }
      if (f.fs_core && m === 'stat' && ir.length >= 4) {
        f.bigint = true
      }
      if (
        f.fs_core &&
        (m === 'createReadStream' ||
          m === 'createWriteStream' ||
          m === 'readableWebStream' ||
          m === 'readLines')
      ) {
        f.streams = true
      }
      if (m === 'keys' || m === 'values' || m === 'entries') {
        hasIterSrc = true
      }
      if (iterHelperMethods.has(m)) {
        hasIterHelper = true
      }
    }

    if (ir[0] === 'get' && f.http_web) {
      const key = ir[2]
      if (!Array.isArray(key) || key[0] !== 'str' || key[1] === 'body') {
        f.streams = true
      }
    }

    for (const item of ir) {
      if (Array.isArray(item)) {
        checkSecond(item)
      }
    }
  }

  for (const fn of functions) {
    for (const stmt of fn[2]) {
      checkSecond(stmt)
    }
    if (fn[3]) {
      for (const st of fn[3]) {
        for (const stmt of st[2]) {
          checkSecond(stmt)
        }
      }
    }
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

    if (op === 'bigint') {
      f.bigint = true
    } else if (op === 'isErrorNamed') {
      f.obj_core = true
    } else if (op === 'isTagged') {
      markTaggedFeature(f, ir[1])
    } else if (op === 'tryDispose') {
      f.obj_core = true
      f.symbol = true
    } else if (op === 'classError' || op === 'classExprError') {
      f.obj_core = true
      f.lang_ops = true
      const baseIr = op === 'classError' ? ir[2] : ir[3]
      if (Array.isArray(baseIr) && baseIr[0] === 'str' && baseIr[1] === 'EventEmitter') {
        f.events = true
      }
      if (Array.isArray(baseIr) && baseIr[0] === 'str' && baseIr[1] === 'AsyncResource') {
        f.als_diag = true
      }
    } else if (genIrOps.has(op)) {
      f.gen_rt = true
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
    ) {
      f.lang_ops = true
    } else if (op === 'str' && typeof ir[1] === 'string' && ir[1].startsWith('\x00')) {
      f.lang_ops = true
    } else if (op === 'builtin' && typeof ir[1] === 'string') {
      if (ir[1] === 'global_this_obj') {
        hasGlobalThis = true
      }
      if (ir[1] === 'forin_keys' || ir[1] === 'error_ctor_call') {
        f.lang_ops = true
      } else {
        markBuiltinOp(f, ir[1])
      }
      if (
        (ir[1] === 'process_on' || ir[1] === 'process_once' || ir[1] === 'process_addListener') &&
        Array.isArray(ir[2]) &&
        ir[2][0] === 'str' &&
        (ir[2][1] === 'message' || ir[2][1] === 'disconnect')
      ) {
        f.cp_ipc = true
      }
      if (
        ir[1] === 'crypto_randomBytes' &&
        (ir.length >= 4 || (ir.length === 3 && Array.isArray(ir[2]) && ir[2][0] === 'spread'))
      ) {
        f.async_rt = true
      }
      if (ir.length >= 4 && statBigIntOps.has(ir[1])) {
        f.bigint = true
      }
    } else if (op === 'method' && typeof ir[1] === 'string') {
      markMethodFeature(f, ir[1])
    }

    for (const item of ir) {
      if (Array.isArray(item)) {
        walk(item)
      }
    }
  }

  for (const fn of functions) {
    if (fn[3]) {
      f.async_rt = true
    }
    if (fn[4] === 'gen' || fn[4] === 'async_gen') {
      f.gen_rt = true
    }
    for (const stmt of fn[2]) {
      walk(stmt)
    }
    if (fn[3]) {
      for (const st of fn[3]) {
        for (const stmt of st[2]) {
          walk(stmt)
        }
      }
    }
  }

  runSecondPass(f, functions)
  closeFeatures(f)

  if (hasGlobalThis && f.async_rt) {
    f.promise_comb = true
  }

  return f
}
