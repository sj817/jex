#!/usr/bin/env node
import { spawnSync } from 'node:child_process'
import { createHash } from 'node:crypto'
import {
  copyFileSync,
  existsSync,
  lstatSync,
  mkdirSync,
  readdirSync,
  readFileSync,
  renameSync,
  statSync,
  unlinkSync,
  writeFileSync,
} from 'node:fs'
import { basename, dirname, extname, join, resolve } from 'node:path'
import * as bc from './src/compiler/backend/build-cache.ts'
import * as cffi from './src/compiler/backend/c-ffi-build.ts'
import * as co from './src/compiler/backend/cli-opts.ts'
import { cleanRunCache, handleRunCommand } from './src/compiler/backend/cli-run.ts'
import { prepareFnObjBuild } from './src/compiler/backend/fn-obj-build.ts'
import { ensureNativeDeps } from './src/compiler/backend/native-deps.ts'
import { prepareRegexObjBuild, splitRegexAotUnit } from './src/compiler/backend/regex-obj-build.ts'
import { prepareRtObjBuild } from './src/compiler/backend/rt-obj-build.ts'
import { type ResolvedTarget, resolveTarget } from './src/compiler/backend/targets.ts'
import { compactGeneratedZig } from './src/compiler/backend/zig-compact.ts'
import { lower } from './src/compiler/frontend/frontend.ts'

const root = import.meta.dirname
const hostSuffix = process.platform === 'win32' ? '.exe' : ''
const version: string = JSON.parse(readFileSync(join(root, 'package.json'), 'utf8')).version
const state = join(root, '.jex')
const cache = join(state, 'cache')
const binCache = join(cache, 'bin')
const tmp = join(state, 'tmp')

function clean() {
  let files = 0
  let bytes = 0
  for (const d of [state, cache, binCache, tmp]) {
    if (existsSync(d) && lstatSync(d).isSymbolicLink()) {
      throw Error(`refusing linked directory: ${d}`)
    }
  }

  if (existsSync(tmp) && readdirSync(tmp).length) {
    throw Error('check active builds or leftover files in .jex/tmp before cleaning')
  }

  const genRe = /^gen-[0-9a-f]{16}(?:.exe|.pdb)?$/
  const binRe = /^[0-9a-f]{64}(?:.exe|.compiler_rt.dll)?$/
  for (const [d, re] of [
    [cache, genRe],
    [state, genRe],
    [binCache, binRe],
  ] as const) {
    if (!existsSync(d)) {
      continue
    }
    for (const item of readdirSync(d, { withFileTypes: true })) {
      if (!item.isFile() || !re.test(item.name)) {
        continue
      }
      const target = join(d, item.name)
      bytes += statSync(target).size
      unlinkSync(target)
      files++
    }
  }

  const rc = cleanRunCache(cache)
  console.log(`Jex clean: ${files + rc.files} cache files, ${bytes + rc.bytes} bytes`)
}

function collectZigFiles(dir: string, out: string[] = []): string[] {
  for (const item of readdirSync(dir, { withFileTypes: true })) {
    const full = join(dir, item.name)
    if (item.isDirectory()) {
      collectZigFiles(full, out)
    } else if (item.isFile() && item.name.endsWith('.zig')) {
      out.push(full)
    }
  }

  return out.sort()
}

function run(exe: string, args: string[], env?: NodeJS.ProcessEnv) {
  const p = spawnSync(exe, args, { stdio: 'inherit', windowsHide: true, env })
  if (p.error) {
    throw p.error
  }

  if (p.status !== 0) {
    throw Error(`${basename(exe)} failed (${p.signal || p.status})`)
  }
}

function zigBuildExe(
  input: string,
  output: string,
  target: ResolvedTarget,
  optMode: bc.ZigOptMode = 'ReleaseSmall',
  extraLibs: string[] = [],
  linkFlags: string[] = [],
  zigLocalCache?: string,
  strip: boolean = optMode !== 'Debug',
  selfHosted = false,
  mcpu?: string,
) {
  const args = [
    'build-exe',
    input,
    ...(target.isNative ? [] : ['-target', target.triple]),
    '-O',
    optMode,
    strip ? '-fstrip' : '-fno-strip',
    ...(selfHosted ? ['-fno-llvm', '-fno-lld'] : []),
    ...(mcpu ? [`-mcpu=${mcpu}`] : []),
    `-femit-bin=${output}`,
    ...extraLibs,
    ...linkFlags,
  ]

  if ((extraLibs.length || target.os !== 'windows') && !linkFlags.includes('-lc')) {
    args.push('-lc')
  }

  const env = zigLocalCache
    ? {
        ...process.env,
        ZIG_LOCAL_CACHE_DIR: zigLocalCache,
        ZIG_GLOBAL_CACHE_DIR: bc.getZigGlobalCacheDir(cache),
      }
    : undefined
  run('zig', args, env)
}

function ensureGeneratorCompiler(work: string): { compiler: string; hit: boolean } {
  const envGen = process.env.JEX_GEN_PATH
  if (envGen && existsSync(envGen)) {
    return { compiler: envGen, hit: true }
  }
  const prebuiltGen = join(root, 'bin', `jex-gen${hostSuffix}`)
  if (existsSync(prebuiltGen)) {
    return { compiler: prebuiltGen, hit: true }
  }
  const srcDir = join(root, 'src')
  const src = join(srcDir, 'compiler', 'backend', 'codegen.zig')
  const hasher = createHash('sha256').update(process.platform + process.arch)
  for (const filePath of collectZigFiles(srcDir)) {
    hasher.update(readFileSync(filePath))
  }

  const hash = hasher.digest('hex')
  const compiler = join(cache, `gen-${hash.slice(0, 16)}${hostSuffix}`)
  const hit = existsSync(compiler)

  if (!hit) {
    const staged = join(work, `gen${hostSuffix}`)
    const rtEmbed = join(srcDir, 'runtime', 'rt-embed.zig')
    run(
      'zig',
      [
        'build-exe',
        '--dep',
        'rt_embed',
        `-Mroot=${src}`,
        `-Mrt_embed=${rtEmbed}`,
        '-O',
        'ReleaseSmall',
        '-fstrip',
        `-femit-bin=${staged}`,
      ],
      {
        ...process.env,
        ZIG_LOCAL_CACHE_DIR: bc.getZigLocalCacheDir(cache),
        ZIG_GLOBAL_CACHE_DIR: bc.getZigGlobalCacheDir(cache),
      },
    )
    try {
      renameSync(staged, compiler)
    } catch {
      if (!existsSync(compiler)) {
        copyFileSync(staged, compiler)
      }
    }
  }

  if (!hit) {
    bc.pruneGeneratorCache(cache)
  }
  return { compiler, hit }
}

const HELP = [
  'jex build <file.ts|file.js> [-o output] [--target <triple>] [--fast | --dev] [--no-arc] [--strict-acyclic] [--no-builtin-compat] [--memory-stats] [--no-cache] [--embed <dir>[:<mount>]] [--include-c <file.c>] [--fn-shards | --no-fn-shards]',
  'jex check <file> [--no-arc] [--strict-acyclic] [--no-builtin-compat]',
  'jex emit-zig <file> -o output.zig [--no-arc] [--strict-acyclic] [--no-builtin-compat] [--memory-stats]',
  'jex run <file.ts|file.js> [...opts] [--] [...args]',
  'jex clean',
].join(String.fromCharCode(10))

async function buildNativeOutput(opts: {
  work: string
  zig: string
  native: string
  dst: string
  target: ResolvedTarget
  features: Parameters<typeof ensureNativeDeps>[2]
  dev: boolean
  fast: boolean
  stats: boolean
  noCache: boolean
  noArc: boolean
  fnShards: boolean
  embedSpecs: string[]
  includeCSources: string[]
}): Promise<string> {
  const { work, zig, native, dst, target, features, dev, fast, stats } = opts
  const { noCache, fnShards, embedSpecs, includeCSources } = opts
  const depLink = await ensureNativeDeps(cache, tmp, features, target)
  const cFfi = cffi.compileCIncludeObjects({ cacheDir: cache, target, sources: includeCSources })
  const embedManifest = co.buildEmbedManifest(embedSpecs)
  const extraDepLibs = [...depLink.libs, ...cFfi.objects]
  const extraLinkFlags =
    includeCSources.length > 0 && target.os !== 'windows'
      ? [...depLink.linkFlags, '-rdynamic']
      : depLink.linkFlags
  let optMode: bc.ZigOptMode = fast ? 'ReleaseFast' : 'ReleaseSmall'
  if (dev) {
    optMode = 'Debug'
  }
  const strip = !dev
  const selfHosted =
    target.isNative && dev && extraDepLibs.length === 0 && extraLinkFlags.length === 0
  const mcpu = target.isNative && optMode === 'ReleaseFast' ? 'native' : undefined
  const rawZig = co.injectEmbedEntries(readFileSync(zig, 'utf8'), embedManifest)
  const splitRe = !selfHosted ? splitRegexAotUnit(rawZig) : null
  const compacted =
    compactGeneratedZig(splitRe ? splitRe.mainZig : rawZig) +
    cffi.renderStaticCSymTable(cFfi.symbols)
  const compactedRe = splitRe ? compactGeneratedZig(splitRe.regexZig) : undefined
  const zigVer = bc.getZigVersion()
  const baseZigSrc = compactedRe ? `${compacted}\0re:\0${compactedRe}` : compacted
  const zigCacheSrc = [baseZigSrc, embedManifest?.contentHash ?? '', cFfi.contentHash].join('\0')
  const cacheKey = bc.computeBinaryCacheKey({
    target: target.triple,
    zigVersion: zigVer,
    optMode,
    strip,
    selfHosted,
    mcpu,
    memoryStats: stats,
    extraLibs: extraDepLibs,
    linkFlags: extraLinkFlags,
    zigSource: zigCacheSrc,
  })

  const cachedBin = bc.getBinaryCachePath(cache, cacheKey, target.suffix)
  const needCrt = selfHosted && target.os === 'windows'
  const crtName = 'compiler_rt.dll'
  const nativeCrt = join(work, crtName)
  const cachedCrt = join(binCache, `${cacheKey}.${crtName}`)
  const dstCrt = join(dirname(dst), crtName)
  const crtReady = !needCrt || existsSync(cachedCrt)

  if (!noCache && existsSync(cachedBin) && crtReady) {
    bc.touchCacheEntry(cachedBin)
    bc.materializeBinary(cachedBin, dst)
    if (needCrt && existsSync(cachedCrt)) {
      bc.touchCacheEntry(cachedCrt)
      bc.materializeBinary(cachedCrt, dstCrt)
    }
    return ', binary cache hit'
  }

  const compactZigPath = join(work, 'app-compact.zig')
  const localCache = bc.getZigLocalCacheDir(cache)
  bc.writeFileIfChanged(compactZigPath, compacted)

  const reBuild = compactedRe
    ? await prepareRegexObjBuild({
        work,
        cache,
        localCache,
        compactZigPath,
        compactedRe,
        target,
        zigVersion: zigVer,
        optMode,
        mcpu,
        noCache,
      })
    : { mainInput: compactZigPath, reObj: [] as string[], binStatusSuffix: '' }
  const { mainInput, binStatusSuffix } = reBuild
  const shardedReObjs = (reBuild as { objPaths?: string[] }).objPaths
  const reObjs = shardedReObjs && shardedReObjs.length > 0 ? shardedReObjs : reBuild.reObj
  const fnBuild =
    fnShards && !selfHosted
      ? await prepareFnObjBuild({
          work,
          cache,
          localCache,
          zigPath: mainInput,
          rawZig: compacted,
          target,
          zigVersion: zigVer,
          optMode,
          mcpu,
          noCache,
        })
      : { mainInput, fnObjs: [] as string[], binStatusSuffix: '' }
  const rtIn = {
    rootDir: root,
    work,
    cache,
    localCache,
    rawZig: compacted,
    target,
    zigVersion: zigVer,
    optMode,
    mcpu,
    useArc: !opts.noArc,
    reportMemory: stats,
    features: features ?? {},
    noCache,
  }
  const rtBuild =
    fnShards && !selfHosted && fnBuild.fnObjs.length > 0 ? await prepareRtObjBuild(rtIn) : null
  const rtObjs = rtBuild ? [rtBuild.rtObj] : []
  const allStatusSuffix = `${binStatusSuffix}${rtBuild?.statusSuffix ?? ''}${fnBuild.binStatusSuffix}`
  zigBuildExe(
    fnBuild.mainInput,
    native,
    target,
    optMode,
    [...reObjs, ...rtObjs, ...fnBuild.fnObjs, ...extraDepLibs],
    extraLinkFlags,
    localCache,
    strip,
    selfHosted,
    mcpu,
  )
  if (!noCache) {
    bc.storeBinaryInCache(native, cachedBin)
    bc.materializeBinary(existsSync(cachedBin) ? cachedBin : native, dst)
    if (needCrt && existsSync(nativeCrt)) {
      bc.storeBinaryInCache(nativeCrt, cachedCrt)
      bc.materializeBinary(existsSync(cachedCrt) ? cachedCrt : nativeCrt, dstCrt)
    }
    bc.pruneBinaryCache(cache, target.suffix)
    return `, binary cache miss${allStatusSuffix}`
  }
  copyFileSync(native, dst)
  if (needCrt && existsSync(nativeCrt)) {
    copyFileSync(nativeCrt, dstCrt)
  }
  return `, binary cache bypass${allStatusSuffix}`
}

async function main(
  [cmd, file, ...options]: string[],
  silent = false,
): Promise<string[] | undefined> {
  const start = performance.now()
  if (cmd === 'clean' && file === undefined) {
    clean()
    return
  }
  if (cmd === 'run' && !silent) {
    process.exitCode = await handleRunCommand({
      rawArgs: file === undefined ? [] : [file, ...options],
      cacheDir: cache,
      hostSuffix,
      buildForRun: async (entryAbs, outBin, jexOpts) =>
        (await main(['build', entryAbs, '-o', outBin, ...jexOpts], true)) ?? [],
    })
    return
  }
  const cli = co.parseCliOptions(options)
  const { noArc, strictAcyclic, stats, fast, dev, noCache, fnShards, fnShardsFlag } = cli
  const { builtinCompat, targetSpec, embedSpecs, includeCSources, rest } = cli
  const target = resolveTarget(targetSpec)
  const [opt, out, ...extra] = rest
  if (cmd === '--version') {
    console.log(version)
    return
  }
  if (!cmd || cmd === '--help') {
    console.log(HELP)
    return
  }
  if (fast && dev) {
    throw Error('cannot combine --fast and --dev')
  }
  if (
    !['check', 'build', 'emit-zig'].includes(cmd) ||
    !file ||
    extra.length ||
    (cmd === 'check' && stats) ||
    (cmd !== 'build' &&
      (fast ||
        dev ||
        noCache ||
        fnShardsFlag ||
        embedSpecs.length > 0 ||
        includeCSources.length > 0 ||
        targetSpec !== undefined)) ||
    (opt !== undefined && (opt !== '-o' || !out || cmd === 'check'))
  ) {
    throw Error('invalid arguments, see --help')
  }

  if (!/.[cm]?[jt]s$/i.test(file) && !co.isShebangEntry(file)) {
    throw Error('expected a JS or TS file')
  }

  const ir = lower(file, undefined, { noArc, builtinCompat, strictAcyclic })
  const summary = `${ir.modules} modules, ${ir.removed} unused functions removed`
  if (cmd === 'check') {
    console.log(`Jex subset check passed: ${summary}`)
    return
  }

  const emit = cmd === 'emit-zig'
  const dst = resolve(
    out ?? join('dist', basename(file, extname(file)) + (emit ? '.zig' : target.suffix)),
  )
  if (
    (emit && !dst.endsWith('.zig')) ||
    (!emit && target.suffix && !dst.toLowerCase().endsWith(target.suffix)) ||
    /.[cm]?[jt]s$/i.test(dst)
  ) {
    throw Error('invalid output extension')
  }

  mkdirSync(cache, { recursive: true })
  mkdirSync(tmp, { recursive: true })
  const slot = bc.acquireStageSlot(cache)
  const work = slot.dir
  const input = join(work, 'ir.json')
  const zig = join(work, 'app.zig')
  const native = join(work, `app${target.suffix}`)
  try {
    const { compiler, hit } = ensureGeneratorCompiler(work)
    writeFileSync(input, JSON.stringify(ir))
    run(compiler, [input, zig, noArc ? 'no-arc' : 'arc', stats ? 'stats' : 'quiet'])
    mkdirSync(dirname(dst), { recursive: true })

    let binStatus = ''
    if (emit) {
      copyFileSync(zig, dst)
    } else {
      binStatus = await buildNativeOutput({
        work,
        zig,
        native,
        dst,
        target,
        features: ir.features,
        dev,
        fast,
        stats,
        noCache,
        noArc,
        fnShards,
        embedSpecs,
        includeCSources,
      })
    }

    if (!silent) {
      console.log(`Jex ${version} → ${dst}`)
      console.log(
        `${summary}, generator cache ${hit ? 'hit' : 'miss'}${binStatus}, ${statSync(dst).size} bytes, ${(performance.now() - start).toFixed(1)} ms`,
      )
    }
    return ir.moduleFiles
  } finally {
    co.cleanupStageFiles([input, native, join(work, 'compiler_rt.dll')])
    slot.release()
  }
}

try {
  await main(process.argv.slice(2))
} catch (error) {
  console.error('jex:', error instanceof Error ? error.message : String(error))
  process.exitCode = 1
}
