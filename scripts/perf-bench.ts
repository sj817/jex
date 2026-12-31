import { spawnSync } from 'node:child_process'
import { mkdirSync, mkdtempSync, rmSync, statSync, writeFileSync } from 'node:fs'
import { join, resolve } from 'node:path'

type Workload = {
  readonly id: string
  readonly label: string
  readonly source: string
}

type RunStats = {
  readonly ok: boolean
  readonly result: string
  readonly computeMs: number
  readonly wallMs: number
  readonly memSummary: string
  readonly error: string
}

type BenchRow = {
  readonly label: string
  readonly smallKb: number
  readonly fastKb: number
  readonly node: RunStats
  readonly small: RunStats
  readonly fast: RunStats | null
}

const RUNS = 3
const rootDir = resolve(import.meta.dirname, '..')
const cliPath = join(rootDir, 'jex.ts')
const win = process.platform === 'win32'

const WORKLOADS: readonly Workload[] = [
  {
    id: 'cold_boot',
    label: 'cold_boot (noop)',
    source: `const ms = performance.now()
console.log('RESULT', 1)
console.log('BENCH_MS', ms.toFixed(3))
`,
  },
  {
    id: 'fib',
    label: 'fib(38)',
    source: `function fib(n: number): number {
  if (n < 2) return n
  return fib(n - 1) + fib(n - 2)
}
const t0 = performance.now()
const out = fib(38)
const ms = performance.now() - t0
console.log('RESULT', out)
console.log('BENCH_MS', ms.toFixed(3))
`,
  },
  {
    id: 'sum_loop',
    label: 'sum_loop (50M)',
    source: `function sumLoop(limit: number): number {
  let acc = 0
  for (let i = 0; i < limit; i++) {
    acc += i * 0.5 - (i % 7)
  }
  return acc
}
const t0 = performance.now()
const out = sumLoop(50_000_000)
const ms = performance.now() - t0
console.log('RESULT', out)
console.log('BENCH_MS', ms.toFixed(3))
`,
  },
  {
    id: 'mandelbrot',
    label: 'mandelbrot (400x400)',
    source: `function mandelbrot(size: number, maxIter: number): number {
  let count = 0
  for (let py = 0; py < size; py++) {
    const ci = (py / size) * 2.5 - 1.25
    for (let px = 0; px < size; px++) {
      const cr = (px / size) * 3.0 - 2.0
      let zr = 0
      let zi = 0
      let iter = 0
      while (iter < maxIter) {
        const zr2 = zr * zr
        const zi2 = zi * zi
        if (zr2 + zi2 > 4.0) break
        zi = 2.0 * zr * zi + ci
        zr = zr2 - zi2 + cr
        iter++
      }
      if (iter === maxIter) count++
    }
  }
  return count
}
const t0 = performance.now()
const out = mandelbrot(400, 100)
const ms = performance.now() - t0
console.log('RESULT', out)
console.log('BENCH_MS', ms.toFixed(3))
`,
  },
  {
    id: 'bitwise',
    label: 'bitwise (30M)',
    source: `function xorshiftImul(rounds: number): number {
  let x = 2463534242
  let acc = 0
  for (let i = 0; i < rounds; i++) {
    x ^= x << 13
    x ^= x >>> 17
    x ^= x << 5
    acc = (acc + Math.imul(x, 0x9e3779b1)) >>> 0
  }
  return acc >>> 0
}
const t0 = performance.now()
const out = xorshiftImul(30_000_000)
const ms = performance.now() - t0
console.log('RESULT', out)
console.log('BENCH_MS', ms.toFixed(3))
`,
  },
  {
    id: 'char_scan',
    label: 'char_scan (40M)',
    source: `function scanAndHash(s: string, reps: number): number {
  let h = 2166136261 >>> 0
  let hits = 0
  for (let r = 0; r < reps; r++) {
    for (let i = 0; i < s.length; i++) {
      const c = s.charCodeAt(i)
      if (c === 47 || c === 63 || c === 38) hits++
      else if (c >= 48 && c <= 57) h = Math.imul(h ^ c, 16777619) >>> 0
    }
  }
  return (h + hits) >>> 0
}
const text = '/api/v1/users/42/posts/1024?limit=20&offset=80'.repeat(100)
const t0 = performance.now()
const out = scanAndHash(text, 8700)
const ms = performance.now() - t0
console.log('RESULT', out)
console.log('BENCH_MS', ms.toFixed(3))
`,
  },
  {
    id: 'arr_ops',
    label: 'arr_ops (20M)',
    source: `function arrBench(n: number, rounds: number): number {
  const a: number[] = []
  for (let i = 0; i < n; i++) a.push(i & 255)
  let acc = 0
  for (let r = 0; r < rounds; r++) {
    for (let i = 0; i < a.length; i++) {
      const v = +a[i]
      a[i] = (v + 1) & 255
      acc += v
    }
  }
  return acc
}
const t0 = performance.now()
const out = arrBench(4096, 5000)
const ms = performance.now() - t0
console.log('RESULT', out)
console.log('BENCH_MS', ms.toFixed(3))
`,
  },
  {
    id: 'vec_sra',
    label: 'vec_sra (20M)',
    source: `function vec2(x: number, y: number) {
  return { x, y }
}
function addVec(a: { x: number; y: number }, b: { x: number; y: number }) {
  return { x: a.x + b.x, y: a.y + b.y }
}
function lenSq(v: { x: number; y: number }): number {
  return v.x * v.x + v.y * v.y
}
function runVec(n: number): number {
  let acc = vec2(0, 0)
  for (let i = 0; i < n; i++) {
    acc = addVec(acc, vec2((i & 7) - 3.5, ((i >> 1) & 7) - 3.5))
  }
  return lenSq(acc)
}
const t0 = performance.now()
const out = runVec(20_000_000)
const ms = performance.now() - t0
console.log('RESULT', out)
console.log('BENCH_MS', ms.toFixed(3))
`,
  },
]

function median(values: readonly number[]): number {
  const sorted = [...values].sort((a, b) => a - b)
  const mid = Math.floor(sorted.length / 2)
  return sorted.length % 2 === 1 ? sorted[mid] : (sorted[mid - 1] + sorted[mid]) / 2
}

function firstLine(raw: string): string {
  const line = raw
    .split(/\r?\n/)
    .map((s) => s.trim())
    .find((s) => s.length > 0)
  return line ? line.slice(0, 100) : 'unknown error'
}

function failStats(error: string, memSummary = '-'): RunStats {
  return { ok: false, result: '', computeMs: 0, wallMs: 0, memSummary, error }
}

function parseBenchOutput(stdout: string): { result: string; computeMs: number } | null {
  const norm = stdout.replace(/\r\n/g, '\n')
  const res = /^RESULT (.+)$/m.exec(norm)
  const ms = /^BENCH_MS ([0-9.]+)$/m.exec(norm)
  if (!res || !ms) {
    return null
  }
  return { result: res[1].trim(), computeMs: Number(ms[1]) }
}

function parseMemStats(stderr: string): { ok: boolean; summary: string } {
  const memOk = stderr.includes('live_bytes=0 ')
  const col = /JEX_COLLECTIONS created=(\d+) destroyed=(\d+) peak_live=(\d+)/.exec(stderr)
  const colOk = !col || col[1] === col[2]
  const summary = col ? `${memOk ? '0B' : 'LEAK'}(${col[1]}/${col[2]})` : memOk ? '0B' : 'LEAK'
  return { ok: memOk && colOk, summary }
}

function measureRuns(
  cmd: string,
  args: readonly string[],
  cwd: string,
  expectedResult: string | null,
  checkMem: boolean,
): RunStats {
  const computeTimes: number[] = []
  const wallTimes: number[] = []
  let firstResult = ''
  let memSummary = '-'

  for (let i = 0; i < RUNS; i++) {
    const t0 = performance.now()
    const r = spawnSync(cmd, [...args], { cwd, encoding: 'utf8', timeout: 120000 })
    const wall = performance.now() - t0
    if (r.status !== 0) {
      return failStats(firstLine(r.stderr || r.stdout || `exit ${r.status}`))
    }

    const parsed = parseBenchOutput(r.stdout ?? '')
    if (!parsed || Number.isNaN(parsed.computeMs)) {
      return failStats('malformed benchmark output')
    }
    if (i === 0) {
      firstResult = parsed.result
    } else if (parsed.result !== firstResult) {
      return failStats('non-deterministic output')
    }
    if (expectedResult !== null && parsed.result !== expectedResult) {
      return failStats(`parity mismatch (${parsed.result} != ${expectedResult})`)
    }

    if (checkMem) {
      const mem = parseMemStats(r.stderr ?? '')
      memSummary = mem.summary
      if (!mem.ok) {
        return failStats(`memory leak ${mem.summary}`, mem.summary)
      }
    }
    computeTimes.push(parsed.computeMs)
    wallTimes.push(wall)
  }

  return {
    ok: true,
    result: firstResult,
    computeMs: median(computeTimes),
    wallMs: median(wallTimes),
    memSummary,
    error: '',
  }
}

type BuildResult = {
  readonly ok: boolean
  readonly kb: number
  readonly error: string
}

function buildBinary(entry: string, exe: string, fast: boolean): BuildResult {
  const args = [cliPath, 'build', entry, '--memory-stats', '-o', exe]
  if (fast) {
    args.splice(3, 0, '--fast')
  }
  const r = spawnSync(process.execPath, args, { cwd: rootDir, encoding: 'utf8', timeout: 300000 })
  if (r.status !== 0) {
    return { ok: false, kb: 0, error: firstLine(r.stderr || r.stdout) }
  }
  return { ok: true, kb: Math.round(statSync(exe).size / 1024), error: '' }
}

function runWorkload(w: Workload, workDir: string, withFast: boolean): BenchRow {
  const entry = join(workDir, `${w.id}.ts`)
  writeFileSync(entry, w.source)
  const node = measureRuns(process.execPath, [entry], workDir, null, false)
  if (!node.ok) {
    return {
      label: w.label,
      smallKb: 0,
      fastKb: 0,
      node,
      small: failStats('skipped (node failed)'),
      fast: withFast ? failStats('skipped (node failed)') : null,
    }
  }

  const smallExe = join(workDir, `${w.id}-small${win ? '.exe' : ''}`)
  const smallBuild = buildBinary(entry, smallExe, false)
  const small = smallBuild.ok
    ? measureRuns(smallExe, [], workDir, node.result, true)
    : failStats(`build: ${smallBuild.error}`)

  let fastKb = 0
  let fast: RunStats | null = null
  if (withFast) {
    const fastExe = join(workDir, `${w.id}-fast${win ? '.exe' : ''}`)
    const fastBuild = buildBinary(entry, fastExe, true)
    fastKb = fastBuild.kb
    fast = fastBuild.ok
      ? measureRuns(fastExe, [], workDir, node.result, true)
      : failStats(`build: ${fastBuild.error}`)
  }

  return { label: w.label, smallKb: smallBuild.kb, fastKb, node, small, fast }
}

function fmtSpeedup(nodeMs: number, targetMs: number): string {
  if (nodeMs <= 0 || targetMs <= 0) {
    return '-'
  }
  return `${(nodeMs / targetMs).toFixed(2)}x`
}

function fmtComputeMs(ms: number): string {
  return ms < 10 ? ms.toFixed(3) : ms.toFixed(1)
}

function fmtTarget(nodeMs: number, stats: RunStats | null): string {
  if (!stats) {
    return '-'
  }
  if (!stats.ok) {
    return 'FAIL'
  }
  return `${fmtComputeMs(stats.computeMs)} (${fmtSpeedup(nodeMs, stats.computeMs)})`
}

function parityCell(row: BenchRow): string {
  if (!row.node.ok) {
    return `FAIL: node ${row.node.error}`
  }
  if (!row.small.ok) {
    return `FAIL(S): ${row.small.error}`
  }
  if (row.fast && !row.fast.ok) {
    return `FAIL(F): ${row.fast.error}`
  }
  const mem = row.fast ? row.fast.memSummary : row.small.memSummary
  return `PASS (${mem})`
}

function printMarkdown(rows: readonly BenchRow[], withFast: boolean): boolean {
  const wallHdr = withFast ? 'Wall Node vs Fast (ms)' : 'Wall Node vs Small (ms)'
  console.log(
    `\n| Benchmark | Size S/F (KB) | Node 24 Compute (ms) | Jex Small (ms / vs Node) | Jex Fast (ms / vs Node) | ${wallHdr} | Parity / Leaks |`,
  )
  console.log('| --- | --- | ---: | ---: | ---: | ---: | --- |')

  let allOk = true
  for (const r of rows) {
    const rowOk = r.node.ok && r.small.ok && (!r.fast || r.fast.ok)
    if (!rowOk) {
      allOk = false
    }
    const size = `${r.smallKb > 0 ? r.smallKb : '-'} / ${r.fastKb > 0 ? r.fastKb : '-'}`
    const nodeCompute = r.node.ok ? fmtComputeMs(r.node.computeMs) : 'FAIL'
    const wallTarget = withFast ? r.fast : r.small
    const wall =
      r.node.ok && wallTarget?.ok
        ? `${r.node.wallMs.toFixed(1)} vs ${wallTarget.wallMs.toFixed(1)}`
        : '-'
    console.log(
      `| ${r.label} | ${size} | ${nodeCompute} | ${fmtTarget(r.node.computeMs, r.small)} | ${fmtTarget(r.node.computeMs, r.fast)} | ${wall} | ${parityCell(r)} |`,
    )
  }

  const passed = rows.filter((r) => r.node.ok && r.small.ok && (!r.fast || r.fast.ok)).length
  console.log(
    `\nCompute summary: ${passed}/${rows.length} workloads passed (median of ${RUNS} runs, 100% Node 24 parity, 0 leaks${withFast ? ', Small + --fast' : ', Small only'}).`,
  )
  return allOk
}

function main() {
  const args = process.argv.slice(2)
  const withFast = !args.includes('--no-fast')
  const filter = args.filter((a) => !a.startsWith('--'))
  const knownIds = new Set(WORKLOADS.map((w) => w.id))
  const unknown = filter.filter((id) => !knownIds.has(id))
  if (unknown.length > 0) {
    console.error(
      `Unknown workload(s): ${unknown.join(', ')}. Available: ${WORKLOADS.map((w) => w.id).join(', ')}`,
    )
    process.exitCode = 1
    return
  }

  const selected = filter.length ? WORKLOADS.filter((w) => filter.includes(w.id)) : WORKLOADS
  const tmpRoot = join(rootDir, '.jex', 'tmp')
  mkdirSync(tmpRoot, { recursive: true })
  const workDir = mkdtempSync(join(tmpRoot, 'perf-bench-'))
  try {
    const rows = selected.map((w) => runWorkload(w, workDir, withFast))
    const allOk = printMarkdown(rows, withFast)
    if (!allOk) {
      process.exitCode = 1
    }
  } finally {
    rmSync(workDir, { recursive: true, force: true })
  }
}

main()
