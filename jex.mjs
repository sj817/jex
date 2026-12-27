#!/usr/bin/env node
import { spawnSync } from 'node:child_process'
import { mkdirSync, readFileSync, writeFileSync, existsSync, mkdtempSync, rmSync, copyFileSync } from 'node:fs'
import { basename, dirname, extname, join, resolve } from 'node:path'
import { createHash } from 'node:crypto'
import { lower } from './src/frontend.mjs'

const root = import.meta.dirname
const suffix = process.platform === 'win32' ? '.exe' : ''
const version = JSON.parse(readFileSync(join(root, 'package.json'))).version
function run(exe, args) {
  const p = spawnSync(exe, args, { stdio: 'inherit', windowsHide: true })
  if (p.error) throw p.error
  if (p.status !== 0) throw Error(basename(exe) + ' failed (' + (p.signal || p.status) + ')')
}
function main([cmd, file, ...options]) {
  const noArc = options.includes('--no-arc')
  const stats = options.includes('--memory-stats')
  const [opt, out, ...extra] = options.filter(x => x !== '--no-arc' && x !== '--memory-stats')
  if (cmd === '--version') return console.log(version)
  if (!cmd || cmd === '--help') return console.log('jex build <file.ts|file.js> [-o output] [--no-arc] [--memory-stats]\njex check <file> [--no-arc]\njex emit-zig <file> -o output.zig [--no-arc] [--memory-stats]')
  if (!['check','build','emit-zig'].includes(cmd) || !file || extra.length || (cmd === 'check' && stats) ||
      (opt !== undefined && (opt !== '-o' || !out || cmd === 'check'))) throw Error('invalid arguments, see --help')
  if (!/\.[cm]?[jt]s$/i.test(file)) throw Error('expected a JS or TS file')
  const ir = lower(file, readFileSync(file, 'utf8'), { noArc })
  if (cmd === 'check') return console.log('Jex subset check passed')
  const emit = cmd === 'emit-zig'
  const dst = resolve(out ?? join('dist', basename(file, extname(file)) + (emit ? '.zig' : suffix)))
  if ((emit && !dst.endsWith('.zig')) || (!emit && suffix && !dst.toLowerCase().endsWith(suffix)) ||
      /\.[cm]?[jt]s$/i.test(dst)) throw Error('invalid output extension')
  const cache = join(root, '.jex')
  mkdirSync(cache, { recursive: true })
  const work = mkdtempSync(join(cache, 'build-'))
  try {
    const src = join(root, 'src/codegen.zig')
    const hash = createHash('sha256').update(readFileSync(src)).update(readFileSync(join(root,'src/runtime.zig'))).digest('hex')
    const compiler = join(cache, 'gen-' + hash.slice(0,16) + suffix)
    const build = (input, output) => run('zig', ['build-exe',input,'-O','ReleaseSmall','-femit-bin=' + output])
    if (!existsSync(compiler)) build(src, compiler)
    const input = join(work, 'ir.json'), zig = join(work, 'app.zig')
    writeFileSync(input, JSON.stringify(ir))
    run(compiler, [input, zig, noArc ? 'no-arc' : 'arc', stats ? 'stats' : 'quiet'])
    mkdirSync(dirname(dst), { recursive: true })
    if (emit) copyFileSync(zig, dst)
    else {
      const native = join(work, 'app' + suffix)
      build(zig, native)
      copyFileSync(native, dst)
    }
    console.log('Jex ' + version + ' → ' + dst)
  } finally { rmSync(work, { recursive: true, force: true }) }
}
try { main(process.argv.slice(2)) }
catch (error) { console.error('jex: ' + error.message); process.exitCode = 1 }
