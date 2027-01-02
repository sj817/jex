import { spawn } from 'node:child_process'
import { createHash } from 'node:crypto'
import { existsSync, readFileSync } from 'node:fs'
import { constants as osConstants, setPriority } from 'node:os'
import { basename, join } from 'node:path'
import {
  computeObjectCacheKey,
  getRtObjectCachePath,
  getZigGlobalCacheDir,
  storeBinaryInCache,
  touchCacheEntry,
  writeFileIfChanged,
  type ZigOptMode,
} from './build-cache.ts'
import type { ResolvedTarget } from './targets.ts'

export type RtObjBuildInput = {
  rootDir: string
  work: string
  cache: string
  localCache: string
  rawZig: string
  target: ResolvedTarget
  zigVersion: string
  optMode: ZigOptMode
  mcpu?: string
  useArc: boolean
  reportMemory: boolean
  features: Record<string, boolean>
  noCache: boolean
}

export type RtObjBuildResult = {
  rtObj: string
  rtHash: string
  cacheHit: boolean
  statusSuffix: string
}

const NL = String.fromCharCode(10)

function runAsync(exe: string, args: string[], env?: NodeJS.ProcessEnv): Promise<void> {
  return new Promise((resolve, reject) => {
    const p = spawn(exe, args, { stdio: 'inherit', windowsHide: true, env })
    if (process.platform === 'win32' && p.pid !== undefined) {
      try {
        setPriority(p.pid, osConstants.priority.PRIORITY_BELOW_NORMAL)
      } catch {
        // Ignore priority adjustment failures.
      }
    }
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

export function extractRuntimeSection(rawZig: string): string | null {
  const markers = ['\nconst fn_meta:', '\nconst use_arc =', '\nconst use_arc=', '\nvar globals:']
  let cut = -1
  for (const m of markers) {
    const i = rawZig.indexOf(m)
    if (i >= 0 && (cut < 0 || i < cut)) {
      cut = i
    }
  }
  if (cut <= 0) {
    return null
  }
  return rawZig.slice(0, cut).trimEnd()
}

function computeFeatureSig(features: Record<string, boolean>): string {
  const keys = Object.keys(features).sort()
  return keys.map((k) => `${k}=${features[k] ? 1 : 0}`).join(',')
}

export async function prepareRtObjBuild(input: RtObjBuildInput): Promise<RtObjBuildResult | null> {
  const {
    rootDir,
    work,
    cache,
    localCache,
    rawZig,
    target,
    zigVersion,
    optMode,
    mcpu,
    useArc,
    reportMemory,
    features,
    noCache,
  } = input
  const rtPrefix = extractRuntimeSection(rawZig)
  if (!rtPrefix) {
    return null
  }

  const cAbiPath = join(rootDir, 'src', 'runtime', 'rt-c-abi.zig')
  const cAbiRaw = readFileSync(cAbiPath, 'utf8')
  const zlsB = cAbiRaw.indexOf('// @jex-zls:begin')
  const zlsE = zlsB >= 0 ? cAbiRaw.indexOf('// @jex-zls:end', zlsB) : -1
  const cAbiSrc =
    zlsB >= 0 && zlsE >= 0
      ? cAbiRaw.slice(0, zlsB) + cAbiRaw.slice(zlsE + '// @jex-zls:end'.length)
      : cAbiRaw
  const featSig = computeFeatureSig(features)
  const rtEntrySrc = [
    'pub const jex_rt_standalone = true;',
    `const use_arc = ${useArc ? 'true' : 'false'};`,
    `const report_memory = ${reportMemory ? 'true' : 'false'};`,
    rtPrefix.replace('pub fn main(', 'fn _jex_rt_unused_main('),
    cAbiSrc,
    '',
  ].join(NL)

  const rtHash = createHash('sha256').update(featSig).update('\0').update(cAbiSrc).digest('hex')
  const objKey = computeObjectCacheKey({
    target: target.triple,
    zigVersion,
    optMode,
    mcpu,
    kind: 'rt',
    abiHash: rtHash,
    zigSource: rtEntrySrc,
  })
  const ext = target.os === 'windows' ? '.obj' : '.o'
  const cachedObj = getRtObjectCachePath(cache, objKey, ext)

  if (!noCache && existsSync(cachedObj)) {
    touchCacheEntry(cachedObj)
    return {
      rtObj: cachedObj,
      rtHash,
      cacheHit: true,
      statusSuffix: ' (rt obj hit)',
    }
  }

  const entryPath = join(work, 'rt_entry.zig')
  const outObj = join(work, `jex_rt${ext}`)
  writeFileIfChanged(entryPath, rtEntrySrc)

  const objFlags = [...(target.isNative ? [] : ['-target', target.triple]), '-O', optMode]
  if (mcpu) {
    objFlags.push(`-mcpu=${mcpu}`)
  }
  const objEnv = {
    ...process.env,
    ZIG_LOCAL_CACHE_DIR: localCache,
    ZIG_GLOBAL_CACHE_DIR: getZigGlobalCacheDir(cache),
  }

  await runAsync('zig', ['build-obj', entryPath, ...objFlags, `-femit-bin=${outObj}`], objEnv)
  if (!noCache) {
    storeBinaryInCache(outObj, cachedObj)
  }
  return {
    rtObj: outObj,
    rtHash,
    cacheHit: false,
    statusSuffix: ' (rt obj built)',
  }
}
