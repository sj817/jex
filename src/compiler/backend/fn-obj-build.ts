import { spawn } from 'node:child_process'
import { existsSync } from 'node:fs'
import { availableParallelism, constants as osConstants, setPriority } from 'node:os'
import { basename, join } from 'node:path'
import {
  computeObjectCacheKey,
  getFnObjectCachePath,
  getZigGlobalCacheDir,
  storeBinaryInCache,
  touchCacheEntry,
  writeFileIfChanged,
  type ZigOptMode,
} from './build-cache.ts'
import { type FnShardUnit, splitFnSectionIntoShards } from './fn-obj-shards.ts'
import type { ResolvedTarget } from './targets.ts'

export const MAX_FN_SHARD_CONCURRENCY = 3

export type FnObjBuildInput = {
  work: string
  cache: string
  localCache: string
  zigPath: string
  rawZig: string
  target: ResolvedTarget
  zigVersion: string
  optMode: ZigOptMode
  mcpu?: string
  noCache: boolean
  minBytes?: number
  targetBytes?: number
  maxShards?: number
}

export type FnObjBuildResult = {
  mainInput: string
  fnObjs: string[]
  binStatusSuffix: string
  shardCount: number
  shardedCount: number
  pinnedCount: number
}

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

async function runWithConcurrency<T>(
  items: readonly T[],
  limit: number,
  fn: (item: T, index: number) => Promise<void>,
): Promise<void> {
  const workers = Math.max(1, Math.min(limit, items.length))
  let next = 0
  const worker = async () => {
    while (next < items.length) {
      const idx = next++
      await fn(items[idx], idx)
    }
  }
  await Promise.all(Array.from({ length: workers }, () => worker()))
}

async function compileFnUnits(
  units: FnShardUnit[],
  abiHash: string,
  input: FnObjBuildInput,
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
  const pending: { index: number; unit: FnShardUnit; cachedObj: string }[] = []
  let hits = 0

  for (let i = 0; i < units.length; i++) {
    const unit = units[i]
    const objKey = computeObjectCacheKey({
      target: target.triple,
      zigVersion,
      optMode,
      mcpu,
      kind: 'fn',
      abiHash,
      zigSource: unit.source,
    })
    const cachedObj = getFnObjectCachePath(cache, objKey, ext)
    if (!noCache && existsSync(cachedObj)) {
      touchCacheEntry(cachedObj)
      objPaths[i] = cachedObj
      hits++
    } else {
      pending.push({ index: i, unit, cachedObj })
    }
  }

  const concurrency = Math.min(availableParallelism(), MAX_FN_SHARD_CONCURRENCY)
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

export async function prepareFnObjBuild(input: FnObjBuildInput): Promise<FnObjBuildResult> {
  const { work, zigPath, rawZig, target, minBytes, targetBytes, maxShards } = input
  const split = splitFnSectionIntoShards(rawZig, { minBytes, targetBytes, maxShards })
  if (!split) {
    return {
      mainInput: zigPath,
      fnObjs: [],
      binStatusSuffix: '',
      shardCount: 0,
      shardedCount: 0,
      pinnedCount: 0,
    }
  }

  const ext = target.os === 'windows' ? '.obj' : '.o'
  const abiPath = join(work, 'fn_rt_abi.zig')
  const mainZigPath = join(work, 'app-fn-main.zig')
  writeFileIfChanged(abiPath, split.abiHeader)
  writeFileIfChanged(mainZigPath, split.mainZig)

  const { objPaths, hits, built } = await compileFnUnits(split.shards, split.abiHash, input, ext)
  return {
    mainInput: mainZigPath,
    fnObjs: objPaths,
    binStatusSuffix: ` (fn shards: ${hits} hit, ${built} built)`,
    shardCount: split.shards.length,
    shardedCount: split.shardedCount,
    pinnedCount: split.pinnedCount,
  }
}
