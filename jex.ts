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
  rmSync,
  statSync,
  unlinkSync,
  writeFileSync,
} from 'node:fs'
import { basename, dirname, extname, join, resolve } from 'node:path'
import {
  acquireStageSlot,
  computeBinaryCacheKey,
  getBinaryCachePath,
  getZigGlobalCacheDir,
  getZigLocalCacheDir,
  getZigVersion,
  materializeBinary,
  pruneBinaryCache,
  storeBinaryInCache,
  touchCacheEntry,
  writeFileIfChanged,
  type ZigOptMode,
} from './src/compiler/backend/build-cache.ts'
import { ensureNativeDeps } from './src/compiler/backend/native-deps.ts'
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

  for (const d of [cache, state]) {
    if (!existsSync(d)) {
      continue
    }
    for (const item of readdirSync(d, { withFileTypes: true })) {
      if (!item.isFile() || !/^gen-[0-9a-f]{16}(?:.exe|.pdb)?$/.test(item.name)) {
        continue
      }
      const target = join(d, item.name)
      bytes += statSync(target).size
      unlinkSync(target)
      files++
    }
  }

  if (existsSync(binCache)) {
    for (const item of readdirSync(binCache, { withFileTypes: true })) {
      if (!item.isFile() || !/^[0-9a-f]{64}(?:.exe)?$/.test(item.name)) {
        continue
      }
      const target = join(binCache, item.name)
      bytes += statSync(target).size
      unlinkSync(target)
      files++
    }
  }

  console.log(`Jex clean: ${files} cache files, ${bytes} bytes`)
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
  optMode: ZigOptMode = 'ReleaseSmall',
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
        ZIG_GLOBAL_CACHE_DIR: getZigGlobalCacheDir(cache),
      }
    : undefined
  run('zig', args, env)
}

function ensureGeneratorCompiler(work: string): { compiler: string; hit: boolean } {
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
        ZIG_LOCAL_CACHE_DIR: getZigLocalCacheDir(cache),
        ZIG_GLOBAL_CACHE_DIR: getZigGlobalCacheDir(cache),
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

  return { compiler, hit }
}

const HELP = [
  'jex build <file.ts|file.js> [-o output] [--target <triple>] [--fast | --dev] [--no-arc] [--strict-acyclic] [--no-builtin-compat] [--memory-stats] [--no-cache]',
  'jex check <file> [--no-arc] [--strict-acyclic] [--no-builtin-compat]',
  'jex emit-zig <file> -o output.zig [--no-arc] [--strict-acyclic] [--no-builtin-compat] [--memory-stats]',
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
}): Promise<string> {
  const { work, zig, native, dst, target, features, dev, fast, stats, noCache } = opts
  const depLink = await ensureNativeDeps(cache, tmp, features, target)
  let optMode: ZigOptMode = 'ReleaseSmall'
  if (dev) {
    optMode = 'Debug'
  } else if (fast) {
    optMode = 'ReleaseFast'
  }
  const strip = !dev
  const selfHosted =
    target.isNative && dev && depLink.libs.length === 0 && depLink.linkFlags.length === 0
  const mcpu = target.isNative && optMode === 'ReleaseFast' ? 'native' : undefined
  const compacted = compactGeneratedZig(readFileSync(zig, 'utf8'))

  const cacheKey = computeBinaryCacheKey({
    target: target.triple,
    zigVersion: getZigVersion(),
    optMode,
    strip,
    selfHosted,
    mcpu,
    memoryStats: stats,
    extraLibs: depLink.libs,
    linkFlags: depLink.linkFlags,
    zigSource: compacted,
  })

  const cachedBin = getBinaryCachePath(cache, cacheKey, target.suffix)
  const needCrt = selfHosted && target.os === 'windows'
  const crtName = 'compiler_rt.dll'
  const nativeCrt = join(work, crtName)
  const cachedCrt = join(binCache, `${cacheKey}.${crtName}`)
  const dstCrt = join(dirname(dst), crtName)
  const crtReady = !needCrt || existsSync(cachedCrt)

  if (!noCache && existsSync(cachedBin) && crtReady) {
    touchCacheEntry(cachedBin)
    materializeBinary(cachedBin, dst)
    if (needCrt && existsSync(cachedCrt)) {
      touchCacheEntry(cachedCrt)
      materializeBinary(cachedCrt, dstCrt)
    }
    return ', binary cache hit'
  }

  const compactZigPath = join(work, 'app-compact.zig')
  writeFileIfChanged(compactZigPath, compacted)
  zigBuildExe(
    compactZigPath,
    native,
    target,
    optMode,
    depLink.libs,
    depLink.linkFlags,
    getZigLocalCacheDir(cache),
    strip,
    selfHosted,
    mcpu,
  )

  if (!noCache) {
    storeBinaryInCache(native, cachedBin)
    materializeBinary(existsSync(cachedBin) ? cachedBin : native, dst)
    if (needCrt && existsSync(nativeCrt)) {
      storeBinaryInCache(nativeCrt, cachedCrt)
      materializeBinary(existsSync(cachedCrt) ? cachedCrt : nativeCrt, dstCrt)
    }
    pruneBinaryCache(cache, target.suffix)
    return ', binary cache miss'
  }

  copyFileSync(native, dst)
  if (needCrt && existsSync(nativeCrt)) {
    copyFileSync(nativeCrt, dstCrt)
  }
  return ', binary cache bypass'
}

async function main([cmd, file, ...options]: string[]) {
  const start = performance.now()
  if (cmd === 'clean' && file === undefined) {
    return clean()
  }
  const noArc = options.includes('--no-arc')
  const strictAcyclic = options.includes('--strict-acyclic')
  const stats = options.includes('--memory-stats')
  const fast = options.includes('--fast')
  const dev = options.includes('--dev')
  const noCache = options.includes('--no-cache')
  const builtinCompat = !options.includes('--no-builtin-compat')
  const flags = new Set([
    '--no-arc',
    '--strict-acyclic',
    '--memory-stats',
    '--fast',
    '--dev',
    '--no-cache',
    '--no-builtin-compat',
  ])
  let targetSpec: string | undefined
  const rest: string[] = []
  for (let i = 0; i < options.length; i++) {
    const x = options[i]
    if (flags.has(x)) {
      continue
    }
    if (x === '--target' || x.startsWith('--target=')) {
      const val = x === '--target' ? options[++i] : x.slice('--target='.length)
      if (!val || (x === '--target' && val.startsWith('-'))) {
        throw Error('missing value for --target')
      }
      if (targetSpec !== undefined) {
        throw Error('duplicate --target flag')
      }
      targetSpec = val
      continue
    }
    rest.push(x)
  }
  const target = resolveTarget(targetSpec)
  if (cmd === 'run' && !target.isNative) {
    throw Error(
      `cannot run non-native target ${target.triple}; use jex build --target ${target.raw}`,
    )
  }
  const [opt, out, ...extra] = rest
  if (cmd === '--version') {
    return console.log(version)
  }
  if (!cmd || cmd === '--help') {
    return console.log(HELP)
  }
  if (fast && dev) {
    throw Error('cannot combine --fast and --dev')
  }
  if (
    !['check', 'build', 'emit-zig'].includes(cmd) ||
    !file ||
    extra.length ||
    (cmd === 'check' && stats) ||
    (cmd !== 'build' && (fast || dev || noCache || targetSpec !== undefined)) ||
    (opt !== undefined && (opt !== '-o' || !out || cmd === 'check'))
  ) {
    throw Error('invalid arguments, see --help')
  }
  const isShebangEntry = (p: string): boolean => {
    if (extname(p) !== '' || !existsSync(p)) {
      return false
    }
    const st = statSync(p)
    if (!st.isFile()) {
      return false
    }
    return readFileSync(p, 'utf8').startsWith('#!')
  }
  if (!/.[cm]?[jt]s$/i.test(file) && !isShebangEntry(file)) {
    throw Error('expected a JS or TS file')
  }

  const ir = lower(file, undefined, { noArc, builtinCompat, strictAcyclic })
  const summary = `${ir.modules} modules, ${ir.removed} unused functions removed`
  if (cmd === 'check') {
    return console.log(`Jex subset check passed: ${summary}`)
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
  const slot = acquireStageSlot(cache)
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
      })
    }
    console.log(`Jex ${version} → ${dst}`)
    console.log(
      `${summary}, generator cache ${hit ? 'hit' : 'miss'}${binStatus}, ${statSync(dst).size} bytes, ${(performance.now() - start).toFixed(1)} ms`,
    )
  } finally {
    for (const p of [input, native, join(work, 'compiler_rt.dll')]) {
      try {
        if (existsSync(p)) {
          rmSync(p, { force: true })
        }
      } catch {
        // Best-effort cleanup of ephemeral stage outputs.
      }
    }
    slot.release()
  }
}

try {
  await main(process.argv.slice(2))
} catch (error) {
  console.error('jex:', error instanceof Error ? error.message : String(error))
  process.exitCode = 1
}
