#!/usr/bin/env node
import { spawnSync } from 'node:child_process'
import { createHash } from 'node:crypto'
import {
  copyFileSync,
  existsSync,
  lstatSync,
  mkdirSync,
  mkdtempSync,
  readdirSync,
  readFileSync,
  renameSync,
  rmSync,
  statSync,
  unlinkSync,
  writeFileSync,
} from 'node:fs'
import { basename, dirname, extname, join, resolve } from 'node:path'
import { lower } from './src/frontend.ts'
import { ensureNativeDeps } from './src/native-deps.ts'

const root = import.meta.dirname
const suffix = process.platform === 'win32' ? '.exe' : ''
const version: string = JSON.parse(readFileSync(join(root, 'package.json'), 'utf8')).version
const state = join(root, '.jex')
const cache = join(state, 'cache')
const tmp = join(state, 'tmp')

function clean() {
  let files = 0
  let bytes = 0
  for (const dir of [state, cache, tmp]) {
    if (existsSync(dir) && lstatSync(dir).isSymbolicLink())
      throw Error(`refusing linked directory: ${dir}`)
  }
  if (existsSync(tmp) && readdirSync(tmp).length)
    throw Error('check active builds or leftover files in .jex/tmp before cleaning')
  for (const dir of [cache, state]) {
    if (!existsSync(dir)) continue
    for (const item of readdirSync(dir, { withFileTypes: true })) {
      if (!item.isFile() || !/^gen-[0-9a-f]{16}(?:\.exe|\.pdb)?$/.test(item.name)) continue
      const target = join(dir, item.name)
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
    if (item.isDirectory()) collectZigFiles(full, out)
    else if (item.isFile() && item.name.endsWith('.zig')) out.push(full)
  }
  return out.sort()
}
function run(exe: string, args: string[]) {
  const p = spawnSync(exe, args, { stdio: 'inherit', windowsHide: true })
  if (p.error) throw p.error
  if (p.status !== 0) throw Error(`${basename(exe)} failed (${p.signal || p.status})`)
}
async function main([cmd, file, ...options]: string[]) {
  const start = performance.now()
  if (cmd === 'clean' && file === undefined) return clean()
  const noArc = options.includes('--no-arc')
  const stats = options.includes('--memory-stats')
  const fast = options.includes('--fast')
  const builtinCompat = !options.includes('--no-builtin-compat')
  const [opt, out, ...extra] = options.filter(
    (x) =>
      x !== '--no-arc' && x !== '--memory-stats' && x !== '--fast' && x !== '--no-builtin-compat',
  )
  if (cmd === '--version') return console.log(version)
  if (!cmd || cmd === '--help')
    return console.log(
      'jex build <file.ts|file.js> [-o output] [--fast] [--no-arc] [--no-builtin-compat] [--memory-stats]\njex check <file> [--no-arc] [--no-builtin-compat]\njex emit-zig <file> -o output.zig [--no-arc] [--no-builtin-compat] [--memory-stats]\njex clean',
    )
  if (
    !['check', 'build', 'emit-zig'].includes(cmd) ||
    !file ||
    extra.length ||
    (cmd === 'check' && stats) ||
    (cmd !== 'build' && fast) ||
    (opt !== undefined && (opt !== '-o' || !out || cmd === 'check'))
  )
    throw Error('invalid arguments, see --help')
  if (!/\.[cm]?[jt]s$/i.test(file)) throw Error('expected a JS or TS file')
  const ir = lower(file, undefined, { noArc, builtinCompat })
  const summary = `${ir.modules} modules, ${ir.removed} unused functions removed`
  if (cmd === 'check') return console.log(`Jex subset check passed: ${summary}`)
  const emit = cmd === 'emit-zig'
  const dst = resolve(out ?? join('dist', basename(file, extname(file)) + (emit ? '.zig' : suffix)))
  if (
    (emit && !dst.endsWith('.zig')) ||
    (!emit && suffix && !dst.toLowerCase().endsWith(suffix)) ||
    /\.[cm]?[jt]s$/i.test(dst)
  )
    throw Error('invalid output extension')
  mkdirSync(cache, { recursive: true })
  mkdirSync(tmp, { recursive: true })
  const work = mkdtempSync(join(tmp, 'build-'))
  try {
    const srcDir = join(root, 'src')
    const src = join(srcDir, 'codegen.zig')
    const hasher = createHash('sha256').update(process.platform + process.arch)
    for (const filePath of collectZigFiles(srcDir)) {
      hasher.update(readFileSync(filePath))
    }
    const hash = hasher.digest('hex')
    const compiler = join(cache, `gen-${hash.slice(0, 16)}${suffix}`)
    const build = (
      input: string,
      output: string,
      optMode: 'ReleaseSmall' | 'ReleaseFast' = 'ReleaseSmall',
      extraLibs: string[] = [],
      linkFlags: string[] = [],
    ) => {
      const args = [
        'build-exe',
        input,
        '-O',
        optMode,
        '-fstrip',
        `-femit-bin=${output}`,
        ...extraLibs,
        ...linkFlags,
      ]
      if (extraLibs.length) args.push('-lc')
      run('zig', args)
    }
    const hit = existsSync(compiler)
    if (!hit) {
      const staged = join(work, `gen${suffix}`)
      build(src, staged)
      try {
        renameSync(staged, compiler)
      } catch {
        if (!existsSync(compiler)) copyFileSync(staged, compiler)
      }
    }
    const input = join(work, 'ir.json'),
      zig = join(work, 'app.zig')
    writeFileSync(input, JSON.stringify(ir))
    run(compiler, [input, zig, noArc ? 'no-arc' : 'arc', stats ? 'stats' : 'quiet'])
    mkdirSync(dirname(dst), { recursive: true })
    if (emit) copyFileSync(zig, dst)
    else {
      const depLink = await ensureNativeDeps(cache, tmp, ir.features)
      const native = join(work, `app${suffix}`)
      build(zig, native, fast ? 'ReleaseFast' : 'ReleaseSmall', depLink.libs, depLink.linkFlags)
      copyFileSync(native, dst)
    }
    console.log(`Jex ${version} → ${dst}`)
    console.log(
      `${summary}, generator cache ${hit ? 'hit' : 'miss'}, ${statSync(dst).size} bytes, ${(performance.now() - start).toFixed(1)} ms`,
    )
  } finally {
    rmSync(work, { recursive: true, force: true })
  }
}
try {
  await main(process.argv.slice(2))
} catch (error) {
  console.error('jex:', error instanceof Error ? error.message : String(error))
  process.exitCode = 1
}
