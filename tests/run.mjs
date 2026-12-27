import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { mkdtempSync, rmSync, writeFileSync, readFileSync, readdirSync, mkdirSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join, resolve } from 'node:path'
import { lower } from '../src/frontend.mjs'

const tmp = mkdtempSync(join(tmpdir(), 'jex test '))
const win = process.platform === 'win32'
const cli = resolve(import.meta.dirname, '../jex.mjs')
function run(exe, args, opts = {}) {
  const p = spawnSync(exe, args, { encoding: 'utf8', windowsHide: true, timeout: 240000, ...opts })
  if (p.error) throw p.error
  assert.equal(p.status, 0, p.stderr)
  return p.stdout
}

try {
  let cases = 0
  function compare(file, ...inputs) {
    file = resolve(file)
    const dir = join(tmp, 'isolated ' + cases)
    mkdirSync(dir)
    const exe = join(dir, win ? 'test.exe' : 'test')
    run(process.execPath, [cli, 'build', file, '-o', exe])
    assert.equal(readdirSync(dir).length, 1)
    if (win) {
      const bytes = readFileSync(exe)
      assert.equal(bytes.toString('ascii', 0, 2), 'MZ')
      const pe = bytes.readUInt32LE(60)
      assert.equal(bytes.readUInt32LE(pe), 0x4550)
      assert.doesNotMatch(bytes.toString('latin1'), /(?:node|v8|libnode)\.dll/i)
    }
    for (const args of inputs) {
      const expected = run(process.execPath, [file, ...args])
      const actual = run(exe, args, { cwd: dir, env: win ? {SystemRoot: process.env.SystemRoot, PATH:''} : {PATH:''} })
      assert.equal(actual, expected)
      console.log('PASS', ++cases, JSON.stringify(actual.trim()))
    }
  }
  compare('examples/fib.ts', [])
  compare('examples/hello.js', [], ['世界'], ['Native 42'])
  const test = join(tmp, 'values.ts')
  writeFileSync(test, `
    type Mixed = number | string
    function twice(value: any): any { return value + value }
    let x: any = 3
    console.log(twice(x), -7 % 3, 1 / 0, 0 / 0, 1e-7, 1e20, 1e22, -0)
    x = "Zig"
    console.log(twice(x), !null, x !== 3, undefined, null)
    let i = 3
    while (i > 0) { console.log(i); i-- }
    { const x: Mixed = 42; console.log(x === 42 ? "ok" : "no") }
    console.log(x, false, 1.25, "a" + 2)
  `)
  compare(test, [])
  // Read counters from stderr so native stdout still has to match Node exactly.
  const memoryFile = resolve('examples/memory.ts')
  const runs = [['short'], ['long'], ['short', '世界'], ['short', '']]
  const baseline = runs.map(args => run(process.execPath, [memoryFile, ...args]))
  for (const mode of ['arc', 'no-arc']) {
    const exe = join(tmp, mode + (win ? '.exe' : ''))
    const flags = mode === 'arc' ? [] : ['--no-arc']
    run(process.execPath, [cli, 'build', memoryFile, ...flags, '--memory-stats', '-o', exe])
    for (const [idx, args] of runs.entries()) {
      const p = spawnSync(exe, args, { encoding: 'utf8', windowsHide: true, timeout: 60000 })
      assert.equal(p.status, 0, p.error?.message ?? p.stderr)
      assert.equal(p.stdout, baseline[idx])
      const stats = /^JEX_MEMORY mode=(\S+) allocated=(\d+) freed=(\d+) live_bytes=(\d+) peak_bytes=(\d+)$/.exec(p.stderr.trim())
      assert.ok(stats, p.stderr)
      assert.equal(stats[1], mode)
      assert.equal(stats[2], stats[3])
      assert.equal(stats[4], '0')
      assert.ok(Number(stats[2]) >= (idx === 1 ? 100000 : 1000))
      assert.ok(Number(stats[5]) > 0 && Number(stats[5]) < 512, p.stderr)
      console.log('PASS', ++cases, args, p.stderr.trim())
    }
  }
  for (const code of ['eval("1")','new Function("return 1")','import("fs")','const x = {}','const a = 1; a++','let x = x','const a =','function f(){ return missing }','async function f() {}']) {
    assert.throws(() => lower('invalid.ts', code), /invalid\.ts:\d+:\d+/)
  }
  console.log('PASS 9 rejected inputs')
} finally {
  rmSync(tmp, { recursive:true, force:true })
}
