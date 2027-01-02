import { spawn } from 'node:child_process'
import { existsSync } from 'node:fs'
import { availableParallelism } from 'node:os'
import { basename, join } from 'node:path'
import {
  computeObjectCacheKey,
  getObjectCachePath,
  getZigGlobalCacheDir,
  storeBinaryInCache,
  touchCacheEntry,
  writeFileIfChanged,
  type ZigOptMode,
} from './build-cache.ts'
import { type RegexShardUnit, splitCompactedRegexIntoShards } from './regex-obj-shards.ts'
import type { ResolvedTarget } from './targets.ts'

export const DEFAULT_REGEX_AOT_SPLIT_BYTES = 32768
export const MAX_REGEX_SHARD_CONCURRENCY = 8

export type SplitRegexAotResult = { mainZig: string; regexZig: string }

export type RegexObjBuildInput = {
  work: string
  cache: string
  localCache: string
  compactZigPath: string
  compactedRe: string
  target: ResolvedTarget
  zigVersion: string
  optMode: ZigOptMode
  mcpu?: string
  noCache: boolean
}

export type RegexObjBuildResult = { mainInput: string; reObj: string[]; binStatusSuffix: string }

type WrapperSig = [string, string, string, string, string]

const RE_SIG: Record<string, WrapperSig> = {
  _exec_ascii: [
    'p:[*]const u8,l:usize,f:usize,a:bool,cp:[*]isize,cl:usize,k:bool',
    'u8',
    'p[0..l],f,a,cp[0..cl],k',
    'i:[]const u8,f:usize,a:bool,c:[]isize,k:bool',
    'RegexAotResult',
  ],
  _exec: [
    'p:[*]const u8,l:usize,f:usize,a:bool,cp:[*]isize,cl:usize',
    'u8',
    'p[0..l],f,a,cp[0..cl]',
    'i:[]const u8,f:usize,a:bool,c:[]isize',
    'RegexAotResult',
  ],
  _test_ascii: [
    'p:[*]const u8,l:usize,f:usize,a:bool,k:bool',
    'u8',
    'p[0..l],f,a,k',
    'i:[]const u8,f:usize,a:bool,k:bool',
    'RegexAotResult',
  ],
  _test: [
    'p:[*]const u8,l:usize,f:usize,a:bool',
    'u8',
    'p[0..l],f,a',
    'i:[]const u8,f:usize,a:bool',
    'RegexAotResult',
  ],
  '': [
    'p:[*]const u8,l:usize,f:usize,a:bool,cp:[*]isize,cl:usize',
    'bool',
    'p[0..l],f,a,cp[0..cl]',
    'i:[]const u8,f:usize,a:bool,c:[]isize',
    'bool',
  ],
}

function runAsync(exe: string, args: string[], env?: NodeJS.ProcessEnv): Promise<void> {
  return new Promise((resolve, reject) => {
    const p = spawn(exe, args, { stdio: 'inherit', windowsHide: true, env })
    p.on('error', reject)
    p.on('close', (code, signal) => {
      if (code === 0) {
        resolve()
      } else {
        reject(Error(`${basename(exe)} failed (${signal || code})`))
      }
    })
  })
}

async function runWithConcurrency<T>(
  items: readonly T[],
  limit: number,
  fn: (item: T, index: number) => Promise<void>,
): Promise<void> {
  const workers = Math.max(1, Math.min(limit, items.length))
  let next = 0
  const runWorker = async () => {
    while (next < items.length) {
      const idx = next++
      await fn(items[idx], idx)
    }
  }
  await Promise.all(Array.from({ length: workers }, () => runWorker()))
}

export function splitRegexAotUnit(
  rawZig: string,
  minBytes = DEFAULT_REGEX_AOT_SPLIT_BYTES,
): SplitRegexAotResult | null {
  const [beginTag, endTag] = ['// @jex-re-aot:begin', '// @jex-re-aot:end']
  const bi = rawZig.indexOf(beginTag)
  const ei = bi >= 0 ? rawZig.indexOf(endTag, bi) : -1
  if (bi < 0 || ei < 0) {
    return null
  }
  const block = rawZig.slice(bi + beginTag.length, ei).trim()
  const li = block.length > minBytes ? block.indexOf('pub fn jex_re_aot_lookup(') : -1
  if (li < 0) {
    return null
  }

  const nl = String.fromCharCode(10)
  const bs = String.fromCharCode(92)
  const le = block.indexOf(`${nl}}${nl}`, li)
  const rawL = le >= 0 ? block.slice(li, le + 2) : block.slice(li)
  const rx = (pattern: string, flags = 'g') => new RegExp(pattern, flags)
  const [d, sp, wb] = [`${bs}d`, `${bs}s`, `${bs}b`]

  const ncaps = [
    ...block.matchAll(
      rx(`pub const jex_re_aot_(${d}+)_ncaps${sp}*:${sp}*usize${sp}*=${sp}*(${d}+)${sp}*;`),
    ),
  ]
  const fns = new Set(
    [
      ...block.matchAll(rx(`pub fn (jex_re_aot_${d}+(?:_(?:exec|test)(?:_ascii)?)?)${sp}*${bs}(`)),
    ].map((m) => m[1]),
  )

  const ids = new Set([...rawL.matchAll(rx(`&jex_re_aot_(${d}+)_fast`))].map((m) => m[1]))
  const cLookup = rawL
    .replace(
      rx(
        `pub fn jex_re_aot_lookup${sp}*${bs}([^)]*${bs})${sp}*${bs}?JexReAotFastFn${sp}*${bs}{`,
        '',
      ),
      `export fn jex_re_aot_c_lookup(pp:[*]const u8,pl:usize,fp:[*]const u8,fl:usize) usize {${nl}const pat=pp[0..pl];${nl}const flags=fp[0..fl];`,
    )
    .replace(rx(`&jex_re_aot_(${d}+)_fast`), (_, id) => ` ${Number(id) + 1}`)
    .replace(rx(`${wb}null${wb}`), '0')

  const reOut = [
    'const std = @import("std");',
    block,
    cLookup,
    'export fn jex_re_aot_c_dispatch(id:usize,p:[*]const u8,l:usize,f:usize,a:bool,cp:[*]isize,cl:usize) u8 { return @intFromEnum(jex_re_aot_dispatch(id,p[0..l],f,a,cp[0..cl])); }',
  ]
  const st = [
    'pub const RegexAotResult = enum(u8) { matched = 0, missed = 1, fallback_utf8 = 2 };',
    'pub const JexReAotFastFn = *const fn ([]const u8, usize, bool, *[32]isize) i32;',
    'extern fn jex_re_aot_c_dispatch(id:usize,p:[*]const u8,l:usize,f:usize,a:bool,cp:[*]isize,cl:usize) u8;',
    'pub fn jex_re_aot_dispatch(id:usize,i:[]const u8,f:usize,a:bool,c:[]isize) RegexAotResult { return @enumFromInt(jex_re_aot_c_dispatch(id,i.ptr,i.len,f,a,c.ptr,c.len)); }',
    'extern fn jex_re_aot_c_lookup(pp:[*]const u8,pl:usize,fp:[*]const u8,fl:usize) usize;',
  ]

  for (const m of ncaps) {
    st.push(`pub const jex_re_aot_${m[1]}_ncaps: usize = ${m[2]};`)
  }
  for (const name of fns) {
    const suf = ['_exec_ascii', '_exec', '_test_ascii', '_test'].find((k) => name.endsWith(k)) ?? ''
    const [ca, cr, cc, za, zr] = RE_SIG[suf]
    const cn = name.replace('jex_re_aot_', 'jex_re_aot_c_')
    const zc = cc.replace('p[0..l]', 'i.ptr,i.len').replace('cp[0..cl]', 'c.ptr,c.len')
    reOut.push(
      `export fn ${cn}(${ca}) ${cr} { return ${cr === 'u8' ? `@intFromEnum(${name}(${cc}))` : `${name}(${cc})`}; }`,
    )
    st.push(`extern fn ${cn}(${ca}) ${cr};`)
    st.push(
      `pub fn ${name}(${za}) ${zr} { return ${zr === 'RegexAotResult' ? `@enumFromInt(${cn}(${zc}))` : `${cn}(${zc})`}; }`,
    )
  }

  for (const id of ids) {
    if (!fns.has(`jex_re_aot_${id}_exec`)) {
      reOut.push(
        `export fn jex_re_aot_c_${id}_exec(p:[*]const u8,l:usize,f:usize,a:bool,cp:[*]isize,cl:usize) u8 { return @intFromEnum(jex_re_aot_${id}_exec(p[0..l],f,a,cp[0..cl])); }`,
      )
      st.push(
        `extern fn jex_re_aot_c_${id}_exec(p:[*]const u8,l:usize,f:usize,a:bool,cp:[*]isize,cl:usize) u8;`,
      )
    }
    st.push(
      `fn jex_re_aot_${id}_fast(i:[]const u8,f:usize,a:bool,c:*[32]isize) i32 { return switch (jex_re_aot_c_${id}_exec(i.ptr,i.len,f,a,c,32)) { 0=>@intCast(c[0]), 1=>-1, else=>-2 }; }`,
    )
  }

  const arms = [...ids].map((id) => `${Number(id) + 1}=>&jex_re_aot_${id}_fast,`).join(' ')
  st.push(
    `pub fn jex_re_aot_lookup(p:[]const u8,fl:[]const u8) ?JexReAotFastFn { return switch (jex_re_aot_c_lookup(p.ptr,p.len,fl.ptr,fl.len)) { ${arms} else=>null }; }`,
  )

  return {
    mainZig: rawZig.slice(0, bi) + st.join(nl) + nl + rawZig.slice(ei + endTag.length),
    regexZig: reOut.join(nl) + nl,
  }
}

async function compileRegexUnits(
  units: RegexShardUnit[],
  input: RegexObjBuildInput,
  ext: string,
): Promise<{ objPaths: string[]; hits: number; built: number }> {
  const { work, cache, localCache, target, zigVersion, optMode, mcpu, noCache } = input
  const objFlags = [...(target.isNative ? [] : ['-target', target.triple]), '-O', optMode]
  if (mcpu) {
    objFlags.push(`-mcpu=${mcpu}`)
  }
  const objEnv = {
    ...process.env,
    ZIG_LOCAL_CACHE_DIR: localCache,
    ZIG_GLOBAL_CACHE_DIR: getZigGlobalCacheDir(cache),
  }
  const objPaths = new Array<string>(units.length)
  const pending: { index: number; unit: RegexShardUnit; cachedObj: string }[] = []
  let hits = 0

  for (let i = 0; i < units.length; i++) {
    const unit = units[i]
    const objKey = computeObjectCacheKey({
      target: target.triple,
      zigVersion,
      optMode,
      mcpu,
      zigSource: unit.source,
    })
    const cachedObj = getObjectCachePath(cache, objKey, ext)
    if (!noCache && existsSync(cachedObj)) {
      touchCacheEntry(cachedObj)
      objPaths[i] = cachedObj
      hits++
    } else {
      pending.push({ index: i, unit, cachedObj })
    }
  }

  const concurrency = Math.min(availableParallelism(), MAX_REGEX_SHARD_CONCURRENCY)
  await runWithConcurrency(pending, concurrency, async ({ index, unit, cachedObj }) => {
    const srcPath = join(work, `${unit.name}.zig`)
    const objPath = join(work, `${unit.name}${ext}`)
    writeFileIfChanged(srcPath, unit.source)
    await runAsync('zig', ['build-obj', srcPath, ...objFlags, `-femit-bin=${objPath}`], objEnv)
    if (!noCache) {
      storeBinaryInCache(objPath, cachedObj)
    }
    objPaths[index] = objPath
  })

  return { objPaths, hits, built: pending.length }
}

export async function prepareRegexObjBuild(
  input: RegexObjBuildInput,
): Promise<RegexObjBuildResult> {
  const { compactZigPath, compactedRe, target } = input
  const ext = target.os === 'windows' ? '.obj' : '.o'
  const shards = splitCompactedRegexIntoShards(compactedRe)
  const units: RegexShardUnit[] = shards ?? [{ name: 'regex_aot', source: compactedRe }]
  const { objPaths, hits, built } = await compileRegexUnits(units, input, ext)

  if (units.length === 1) {
    const suffix = hits === 1 ? ' (re obj hit)' : ' (re obj built)'
    return { mainInput: compactZigPath, reObj: objPaths, binStatusSuffix: suffix }
  }
  return {
    mainInput: compactZigPath,
    reObj: objPaths,
    binStatusSuffix: ` (re shards: ${hits} hit, ${built} built)`,
  }
}
