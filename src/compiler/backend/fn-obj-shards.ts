import {
  buildFnAbiHeader,
  buildShardMainBridge,
  computeFnAbiHash,
  type DirectShardSig,
  type NumShardSig,
  rewriteDirectShardDecl,
  rewriteNumShardDecl,
  rewriteShardFnDecl,
} from './fn-abi-emit.ts'
import {
  collectExternalFnRefs,
  emitCrossShardExterns,
  hasShardBlocker,
  parseShardableDirect,
  rewriteShardBody,
} from './fn-shard-rewrite.ts'

export const DEFAULT_FN_SHARD_MIN_BYTES = 4096
export const DEFAULT_FN_SHARD_TARGET_BYTES = 393216
export const DEFAULT_FN_SHARD_MAX_COUNT = 16

export const FN_SEC_BEGIN = '// @jex-fn-sec:begin'
export const FN_SEC_END = '// @jex-fn-sec:end'

export type FnShardUnit = {
  name: string
  source: string
  fnIds: string[]
}

export type SplitFnSectionResult = {
  mainZig: string
  abiHeader: string
  abiHash: string
  shards: FnShardUnit[]
  pinnedCount: number
  shardedCount: number
}

const NL = String.fromCharCode(10)
const BS = String.fromCharCode(92)

function skipQuoted(src: string, start: number): number {
  const quote = src[start]
  let i = start + 1
  while (i < src.length) {
    if (src[i] === BS) {
      i += 2
      continue
    }
    if (src[i] === quote) {
      return i + 1
    }
    i++
  }
  return i
}

function skipComment(src: string, start: number): number {
  const nl = src.indexOf(NL, start)
  return nl >= 0 ? nl + 1 : src.length
}

function splitTopLevelDecls(src: string): string[] {
  const decls: string[] = []
  let start = 0
  let depth = 0
  let i = 0
  while (i < src.length) {
    const ch = src[i]
    if (ch === '/' && src[i + 1] === '/') {
      i = skipComment(src, i)
      continue
    }
    if (ch === '"' || ch === "'") {
      i = skipQuoted(src, i)
      continue
    }
    if (ch === '{') {
      depth++
      i++
      continue
    }
    if (ch === '}') {
      depth = Math.max(0, depth - 1)
      i++
      if (depth === 0) {
        let j = i
        while (j < src.length && (src[j] === ' ' || src[j] === '\t')) {
          j++
        }
        if (src[j] === ';') {
          i = j + 1
        }
        const chunk = src.slice(start, i).trim()
        if (chunk.length > 0) {
          decls.push(chunk)
        }
        start = i
      }
      continue
    }
    if (ch === ';' && depth === 0) {
      const chunk = src.slice(start, i + 1).trim()
      if (chunk.length > 0) {
        decls.push(chunk)
      }
      start = i + 1
    }
    i++
  }
  const tail = src.slice(start).trim()
  if (tail.length > 0) {
    decls.push(tail)
  }
  return decls
}

function locateFnSection(
  rawZig: string,
): { start: number; end: number; hasMarkers: boolean } | null {
  const bi = rawZig.indexOf(FN_SEC_BEGIN)
  if (bi >= 0) {
    const ei = rawZig.indexOf(FN_SEC_END, bi + FN_SEC_BEGIN.length)
    if (ei >= 0) {
      return { start: bi, end: ei + FN_SEC_END.length, hasMarkers: true }
    }
  }
  const rx = new RegExp(
    `${NL}fn${BS}s+(?:jex_fn_|jex_native_|jex_bool_|jex_direct_|jex_raw_|jex_init_chunk_|entry${BS}s*${BS}()`,
  )
  const m = rx.exec(rawZig)
  if (!m) {
    return null
  }
  return { start: m.index + 1, end: rawZig.length, hasMarkers: false }
}

function parseFnName(decl: string): string | null {
  const rx = new RegExp(`^(?:pub${BS}s+)?fn${BS}s+([A-Za-z0-9_]+)${BS}s*${BS}(`)
  const m = rx.exec(decl)
  return m ? m[1] : null
}

function isPinnedName(name: string): boolean {
  return (
    name === 'entry' ||
    name.startsWith('jex_native_') ||
    name.startsWith('jex_bool_') ||
    name.startsWith('jex_raw_') ||
    name.startsWith('jex_init_chunk_')
  )
}

function isShardableFn(decl: string, name: string | null): boolean {
  if (!name?.startsWith('jex_fn_') || isPinnedName(name)) {
    return false
  }
  const sigRx = new RegExp(
    `^fn${BS}s+${name}${BS}s*${BS}(${BS}s*frame${BS}s*:${BS}s*(?:abi${BS}.)?Frame${BS}s*${BS})${BS}s*(?:abi${BS}.)?V${BS}s*${BS}{`,
  )
  if (!sigRx.test(decl)) {
    return false
  }
  const body = decl.slice(decl.indexOf('{') + 1)
  return !hasShardBlocker(body)
}

const SCALAR_TYPES = new Set(['f64', 'i32', 'i64', 'u32', 'u64', 'bool'])
const NUM_CALL_RE = new RegExp(
  `${BS}b(?:jex_|V|Frame|Flow|CallStack|Builtins|RtHelpers|Callable|GeneratorOps|AsyncFrame|PropIC|MethodIC|DefineIC|globals|prop_ics|method_ics|lit_shapes|define_ics|globalSlot|fail|plus|num|str|boolean)`,
)

function parseShardableNum(decl: string, name: string | null): NumShardSig | null {
  if (!name?.startsWith('jex_num_')) {
    return null
  }
  const rx = new RegExp(
    `^fn${BS}s+${name}${BS}s*${BS}(([^)]*)${BS})${BS}s*(align${BS}s*${BS}(${BS}d+${BS}))?${BS}s*([A-Za-z0-9_]+)${BS}s*${BS}{`,
  )
  const m = rx.exec(decl)
  if (!m) {
    return null
  }
  const paramsRaw = m[1].trim()
  const alignAttr = m[2] ?? ''
  const retType = m[3]
  if (!SCALAR_TYPES.has(retType)) {
    return null
  }
  const paramNames: string[] = []
  if (paramsRaw.length > 0) {
    for (const part of paramsRaw.split(',')) {
      const seg = part.trim().split(':')
      if (seg.length !== 2) {
        return null
      }
      const pn = seg[0].trim()
      const pt = seg[1].trim()
      if (!/^[A-Za-z_][A-Za-z0-9_]*$/.test(pn) || !SCALAR_TYPES.has(pt)) {
        return null
      }
      paramNames.push(pn)
    }
  }
  if (decl.includes('@import(') || decl.includes('comptime ')) {
    return null
  }
  const body = decl.slice(decl.indexOf('{') + 1)
  if (NUM_CALL_RE.test(body)) {
    return null
  }
  return { name, params: paramsRaw, paramNames, retType, alignAttr }
}

type ShardCandidate = {
  name: string
  decl: string
  numSig: NumShardSig | null
  directSig: DirectShardSig | null
}

function parseDirectSigAny(decl: string, name: string): DirectShardSig | null {
  const m = new RegExp(
    `^fn${BS}s+(jex_direct_${BS}d+)${BS}s*${BS}(([^)]*)${BS})${BS}s*V${BS}s*${BS}{`,
  ).exec(decl)
  if (!m) {
    return null
  }
  const raw = m[2].trim()
  const paramNames: string[] = []
  const paramTypes: string[] = []
  if (raw.length > 0) {
    for (const part of raw.split(',')) {
      const seg = part.trim().split(':')
      if (seg.length !== 2) {
        return null
      }
      paramNames.push(seg[0].trim())
      paramTypes.push(seg[1].trim() === 'V' ? 'u64' : seg[1].trim())
    }
  }
  return { name, paramNames, paramTypes, retType: 'u64' }
}

function emitRewrittenDecl(
  item: ShardCandidate,
  shardedSet: ReadonlySet<string>,
): {
  text: string
  needsAbi: boolean
} {
  if (item.numSig) {
    return { text: rewriteNumShardDecl(item.decl, item.numSig), needsAbi: false }
  }

  const brace = item.decl.indexOf('{')
  const declHead = brace >= 0 ? item.decl.slice(0, brace + 1) : item.decl
  const declBody = brace >= 0 ? item.decl.slice(brace + 1) : ''
  const headerRewritten = item.directSig
    ? rewriteDirectShardDecl(declHead, item.directSig)
    : rewriteShardFnDecl(declHead, item.name)

  const bodyRewritten = rewriteShardBody(declBody).replace(
    new RegExp(`${BS}b(jex_(?:fn|direct)_${BS}d+)${BS}(`, 'g'),
    (_full, id: string) => {
      if (id === item.name) {
        return `jex_shard_${id}(`
      }
      return shardedSet.has(id) ? `jex_shard_${id}(` : `jex_main_${id}(`
    },
  )
  return { text: headerRewritten + bodyRewritten, needsAbi: true }
}

export function splitFnSectionIntoShards(
  rawZig: string,
  options?: { minBytes?: number; targetBytes?: number; maxShards?: number },
): SplitFnSectionResult | null {
  const minBytes = options?.minBytes ?? DEFAULT_FN_SHARD_MIN_BYTES
  const targetBytes = options?.targetBytes ?? DEFAULT_FN_SHARD_TARGET_BYTES
  const maxShards = options?.maxShards ?? DEFAULT_FN_SHARD_MAX_COUNT
  const span = locateFnSection(rawZig)
  if (!span) {
    return null
  }
  const innerStart = span.hasMarkers ? span.start + FN_SEC_BEGIN.length : span.start
  const innerEnd = span.hasMarkers ? span.end - FN_SEC_END.length : span.end
  const body = rawZig.slice(innerStart, innerEnd).trim()
  if (body.length < minBytes) {
    return null
  }

  const decls = splitTopLevelDecls(body)
  const pinned: string[] = []
  const candidates: ShardCandidate[] = []
  const directMap = new Map<string, DirectShardSig>()

  for (const decl of decls) {
    const name = parseFnName(decl)
    const numSig = parseShardableNum(decl, name)
    if (numSig && name) {
      candidates.push({ name, decl, numSig, directSig: null })
      continue
    }
    const directSig = parseShardableDirect(decl, name)
    if (directSig && name) {
      directMap.set(name, directSig)
      candidates.push({ name, decl, numSig: null, directSig })
      continue
    }
    if (name?.startsWith('jex_direct_')) {
      const ps = parseDirectSigAny(decl, name)
      if (ps) {
        directMap.set(name, ps)
      }
    }
    if (isShardableFn(decl, name) && name) {
      candidates.push({ name, decl, numSig: null, directSig: null })
    } else {
      pinned.push(decl)
    }
  }
  if (candidates.length < 2) {
    return null
  }

  const shardedSet = new Set(candidates.map((c) => c.name))
  const totalCandBytes = candidates.reduce((acc, c) => acc + c.decl.length + 1, 0)
  const adaptiveTarget =
    totalCandBytes < targetBytes && candidates.length >= 4
      ? Math.max(1024, Math.ceil(totalCandBytes / Math.min(4, maxShards)))
      : targetBytes
  const effectiveTarget = Math.max(adaptiveTarget, Math.ceil(totalCandBytes / maxShards))
  const shards: FnShardUnit[] = []
  const abiHeader = buildFnAbiHeader()
  const abiHash = computeFnAbiHash(abiHeader)
  const pinnedFnRefs = new Set<string>()
  const pinnedDirectRefs = new Map<string, DirectShardSig>()
  let curDecls: string[] = []
  let curIds: string[] = []
  let curBytes = 0
  let curNeedsAbi = false

  const flush = () => {
    if (curDecls.length === 0) {
      return
    }
    const joined = curDecls.join(NL)
    const ownSet = new Set(curIds)
    const extRefs = collectExternalFnRefs(joined, ownSet)
    for (const ref of extRefs) {
      if (!shardedSet.has(ref)) {
        if (ref.startsWith('jex_fn_')) {
          pinnedFnRefs.add(ref)
        } else {
          const ds = directMap.get(ref)
          if (ds) {
            pinnedDirectRefs.set(ref, ds)
          }
        }
      }
    }
    const header = curNeedsAbi
      ? `const abi = @import("fn_rt_abi.zig");${NL}const V = abi.V;${NL}const Frame = abi.Frame;${NL}`
      : ''
    const externs = curNeedsAbi ? emitCrossShardExterns(extRefs, shardedSet, directMap) : ''
    const source = `${header}${externs}${joined}${NL}`
    shards.push({ name: `fn_shard_${shards.length}`, source, fnIds: curIds })
    curDecls = []
    curIds = []
    curBytes = 0
    curNeedsAbi = false
  }

  for (const item of candidates) {
    const nextSize = item.decl.length + 1
    if (
      curDecls.length > 0 &&
      curBytes + nextSize > effectiveTarget &&
      shards.length + 1 < maxShards
    ) {
      flush()
    }
    const { text, needsAbi } = emitRewrittenDecl(item, shardedSet)
    curDecls.push(text)
    if (needsAbi) {
      curNeedsAbi = true
    }
    curIds.push(item.name)
    curBytes += nextSize
  }
  flush()
  if (shards.length < 2) {
    return null
  }

  const allShardIds = candidates.filter((c) => !c.numSig && !c.directSig).map((c) => c.name)
  const allDirectSigs = candidates.flatMap((c) => (c.directSig ? [c.directSig] : []))
  const allNumSigs = candidates.flatMap((c) => (c.numSig ? [c.numSig] : []))
  const bridge = buildShardMainBridge({
    shardFnIds: allShardIds,
    directShards: allDirectSigs,
    numShards: allNumSigs,
    pinnedFnIds: [...pinnedFnRefs].sort(),
    pinnedDirectSigs: [...pinnedDirectRefs.values()],
    hasDefineIc: rawZig.includes('var define_ics:'),
    hasFnMeta: rawZig.includes('const fn_meta'),
    hasLazyGlobal: rawZig.includes('fn initLazyGlobal('),
  })

  const mainBody = `${pinned.join(NL)}${NL}${bridge}${NL}`
  const mainZig = `${rawZig.slice(0, span.start)}${mainBody}${rawZig.slice(span.end)}`
  return {
    mainZig,
    abiHeader,
    abiHash,
    shards,
    pinnedCount: pinned.length,
    shardedCount: candidates.length,
  }
}
