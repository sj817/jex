import assert from 'node:assert/strict'
import { mkdirSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { cli, type RunnerHooks, runOk, spawnAsync, win } from '../runner/runner.ts'

async function verifySraZeroCollections(tmp: string, pass: (label: string) => void) {
  const dir = join(tmp, 'sra-zero-col-64')
  mkdirSync(dir, { recursive: true })

  const src = join(dir, 'pure-sra.ts')
  const exe = join(dir, `pure-sra${win ? '.exe' : ''}`)
  writeFileSync(
    src,
    `function vec2(x: number, y: number) {
  return { x, y }
}
function addVec(a: { x: number; y: number }, b: { x: number; y: number }) {
  return { x: a.x + b.x, y: a.y + b.y }
}
function lenSq(v: { x: number; y: number }): number {
  return v.x * v.x + v.y * v.y
}
function run(): string {
  let acc = vec2(0, 0)
  for (let i = 0; i < 1000; i++) {
    acc = addVec(acc, vec2((i & 7) - 3.5, ((i >> 1) & 7) - 3.5))
  }
  const box = { min: vec2(1, 2), max: vec2(8, 12) }
  let a = 3
  let b = 7
  ;[a, b] = [b, a + 1]
  return \`\${lenSq(acc)}|\${(box.max.x - box.min.x) * (box.max.y - box.min.y)}|\${a},\${b}\`
}
console.log(run())
`,
  )
  await runOk(process.execPath, [cli, 'build', src, '--memory-stats', '-o', exe])

  const [expected, actual] = await Promise.all([
    runOk(process.execPath, [src]),
    spawnAsync(exe, [], { timeout: 60000 }),
  ])
  assert.equal(actual.status, 0, actual.stderr)
  assert.equal(actual.stdout, expected)
  assert.match(actual.stderr, /live_bytes=0 /)
  assert.doesNotMatch(actual.stderr, /JEX_COLLECTIONS/)
  pass('pure vec2 + addVec + nested SRA zero-collection allocation verified')
}

async function verifySoaParticleDecomp(tmp: string, pass: (label: string) => void) {
  const dir = join(tmp, 'soa-particle-64')
  mkdirSync(dir, { recursive: true })
  const src = join(dir, 'soa-particles.ts')

  const exe = join(dir, `soa-particles${win ? '.exe' : ''}`)
  writeFileSync(
    src,
    `function runParticles(): string {
  const pts: { x: number; y: number; mass: number }[] = []
  for (let i = 0; i < 200; i++) {
    pts.push({ x: i + 1, y: i * 2 + 1, mass: (i % 5) + 1 })
  }
  let sum = 0
  for (let i = 0; i < pts.length; i++) {
    const p = pts[i]
    p.x = p.x * 1.25
    p.y = p.y + p.mass
    sum += p.x + p.y
  }
  return \`\${pts.length}|\${sum}\`
}
console.log(runParticles())
`,
  )
  await runOk(process.execPath, [cli, 'build', src, '--memory-stats', '-o', exe])
  const [expected, actual] = await Promise.all([
    runOk(process.execPath, [src]),
    spawnAsync(exe, [], { timeout: 60000 }),
  ])
  assert.equal(actual.status, 0, actual.stderr)
  assert.equal(actual.stdout, expected)
  assert.match(actual.stderr, /live_bytes=0 /)

  const col = /JEX_COLLECTIONS created=(\d+) destroyed=(\d+) /.exec(actual.stderr)
  assert.ok(col && col[1] === col[2] && Number(col[1]) <= 3, actual.stderr)
  pass('SoA particle array decomposition constant-collection & zero-leak verified')
}

async function verifyExampleMemoryZeroLeak(tmp: string, pass: (label: string) => void) {
  const dir = join(tmp, 'sra-soa-defineic-mem-64')
  mkdirSync(dir, { recursive: true })
  const exe = join(dir, `example-64${win ? '.exe' : ''}`)
  await runOk(process.execPath, [
    cli,
    'build',
    'examples/c-sra-soa-defineic-64.ts',
    '--memory-stats',
    '-o',
    exe,
  ])

  const [expected, actual] = await Promise.all([
    runOk(process.execPath, ['examples/c-sra-soa-defineic-64.ts']),
    spawnAsync(exe, [], { timeout: 60000 }),
  ])
  assert.equal(actual.status, 0, actual.stderr)
  assert.equal(actual.stdout, expected)
  assert.match(actual.stderr, /live_bytes=0 /)
  const col = /JEX_COLLECTIONS created=(\d+) destroyed=(\d+) /.exec(actual.stderr)
  assert.ok(col && col[1] === col[2], actual.stderr)
  pass('examples/c-sra-soa-defineic-64.ts zero-leak memory & collections parity')
}

export function stage34CSraSoaDefineIc64Tests({
  tmp,
  add,
  pass,
  compare,
  checkCollections,
  rejectCall,
}: RunnerHooks) {
  compare('examples/c-sra-soa-defineic-64.ts', [])
  checkCollections('tests/fixtures/c-sra-soa-64.ts', ['--strict-acyclic'], [[]], async (binary) => {
    await rejectCall(binary, 'self-cycle', /cyclic reference/)
    await rejectCall(binary, 'indirect-cycle', /cyclic reference/)
  })
  for (const flags of [[], ['--no-arc']]) {
    checkCollections('tests/fixtures/c-sra-soa-64-noarc.ts', flags, [[]])
  }
  add(() => verifySraZeroCollections(tmp, pass))
  add(() => verifySoaParticleDecomp(tmp, pass))
  add(() => verifyExampleMemoryZeroLeak(tmp, pass))
}
