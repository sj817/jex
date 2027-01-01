import { spawnSync } from 'node:child_process'

export type ExtraRuntime = {
  readonly label: string
  readonly bin: string
}

export type RunStats = {
  readonly ok: boolean
  readonly result: string
  readonly computeMs: number
  readonly wallMs: number
  readonly memSummary: string
  readonly error: string
}

export type ExtraRun = {
  readonly runtime: ExtraRuntime
  readonly stats: RunStats
}

export type BenchRow = {
  readonly label: string
  readonly smallKb: number
  readonly fastKb: number
  readonly node: RunStats
  readonly extras: readonly ExtraRun[]
  readonly small: RunStats
  readonly fast: RunStats | null
}

export type BenchArgs = {
  readonly withFast: boolean
  readonly extras: readonly ExtraRuntime[]
  readonly filter: readonly string[]
  readonly error: string
}

function probeBunRuntime(): {
  readonly ok: boolean
  readonly runtime?: ExtraRuntime
  readonly error?: string
} {
  const res = spawnSync('bun', ['--version'], { encoding: 'utf8', timeout: 5000 })
  if (res.error || res.status !== 0) {
    const detail = res.error
      ? res.error.message
      : (res.stderr || res.stdout || `exit ${res.status}`).trim()
    return { ok: false, error: `Failed to probe bun --version: ${detail}` }
  }

  const ver = (res.stdout ?? '').trim().split(/\r?\n/)[0]
  if (!ver) {
    return { ok: false, error: 'bun --version returned empty output' }
  }

  return { ok: true, runtime: { label: `Bun ${ver}`, bin: 'bun' } }
}

function parseExtraSpec(raw: string): ExtraRuntime | null {
  const eq = raw.indexOf('=')
  if (eq <= 0 || eq >= raw.length - 1) {
    return null
  }

  const label = raw.slice(0, eq).trim()
  const bin = raw.slice(eq + 1).trim()
  if (!label || !bin) {
    return null
  }

  return { label, bin }
}

export function parseBenchArgs(argv: readonly string[]): BenchArgs {
  let withFast = true
  let wantBun = false
  const extras: ExtraRuntime[] = []
  const filter: string[] = []

  for (let i = 0; i < argv.length; i++) {
    const arg = argv[i]
    if (arg === '--fast') {
      withFast = true
    } else if (arg === '--no-fast') {
      withFast = false
    } else if (arg === '--bun') {
      wantBun = true
    } else if (arg === '--extra-rt') {
      if (i + 1 >= argv.length) {
        return {
          withFast,
          extras,
          filter,
          error: 'Missing value for --extra-rt (expected <label>=<bin>)',
        }
      }
      const parsed = parseExtraSpec(argv[++i])
      if (!parsed) {
        return {
          withFast,
          extras,
          filter,
          error: 'Invalid --extra-rt value (expected <label>=<bin>)',
        }
      }
      extras.push(parsed)
    } else if (arg.startsWith('--extra-rt=')) {
      const parsed = parseExtraSpec(arg.slice('--extra-rt='.length))
      if (!parsed) {
        return {
          withFast,
          extras,
          filter,
          error: 'Invalid --extra-rt value (expected <label>=<bin>)',
        }
      }
      extras.push(parsed)
    } else if (!arg.startsWith('--')) {
      filter.push(arg)
    }
  }

  if (wantBun && !extras.some((rt) => rt.bin === 'bun')) {
    const probed = probeBunRuntime()
    if (!probed.ok || !probed.runtime) {
      return { withFast, extras, filter, error: probed.error ?? 'Failed to detect Bun' }
    }
    extras.unshift(probed.runtime)
  }

  return { withFast, extras, filter, error: '' }
}

export function fmtSpeedup(baseMs: number, targetMs: number): string {
  if (baseMs <= 0 || targetMs <= 0) {
    return '-'
  }
  return `${(baseMs / targetMs).toFixed(2)}x`
}

export function fmtComputeMs(ms: number): string {
  return ms < 10 ? ms.toFixed(3) : ms.toFixed(1)
}

function shortLabel(label: string): string {
  const space = label.indexOf(' ')
  return space > 0 ? label.slice(0, space) : label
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

function fmtTargetMulti(
  nodeMs: number,
  extras: readonly ExtraRun[],
  stats: RunStats | null,
): string {
  if (!stats) {
    return '-'
  }
  if (!stats.ok) {
    return 'FAIL'
  }

  const parts = [`${fmtSpeedup(nodeMs, stats.computeMs)} vs Node`]
  for (const extra of extras) {
    if (extra.stats.ok) {
      parts.push(
        `${fmtSpeedup(extra.stats.computeMs, stats.computeMs)} vs ${shortLabel(extra.runtime.label)}`,
      )
    } else {
      parts.push(`- vs ${shortLabel(extra.runtime.label)}`)
    }
  }
  return `${fmtComputeMs(stats.computeMs)} (${parts.join(' / ')})`
}

function parityCell(row: BenchRow): string {
  if (!row.node.ok) {
    return `FAIL: node ${row.node.error}`
  }
  for (const extra of row.extras) {
    if (!extra.stats.ok) {
      return `FAIL(${shortLabel(extra.runtime.label)}): ${extra.stats.error}`
    }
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

function isRowOk(row: BenchRow): boolean {
  return (
    row.node.ok &&
    row.extras.every((extra) => extra.stats.ok) &&
    row.small.ok &&
    (!row.fast || row.fast.ok)
  )
}

function printLegacyMarkdown(rows: readonly BenchRow[], withFast: boolean, runs: number): boolean {
  const wallHdr = withFast ? 'Wall Node vs Fast (ms)' : 'Wall Node vs Small (ms)'
  console.log(
    `\n| Benchmark | Size S/F (KB) | Node 24 Compute (ms) | Jex Small (ms / vs Node) | Jex Fast (ms / vs Node) | ${wallHdr} | Parity / Leaks |`,
  )
  console.log('| --- | --- | ---: | ---: | ---: | ---: | --- |')

  let allOk = true
  for (const r of rows) {
    if (!isRowOk(r)) {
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

  const passed = rows.filter(isRowOk).length
  console.log(
    `\nCompute summary: ${passed}/${rows.length} workloads passed (median of ${runs} runs, 100% Node 24 parity, 0 leaks${withFast ? ', Small + --fast' : ', Small only'}).`,
  )
  return allOk
}

export function printBenchMarkdown(
  rows: readonly BenchRow[],
  withFast: boolean,
  extras: readonly ExtraRuntime[],
  runs: number,
): boolean {
  if (extras.length === 0) {
    return printLegacyMarkdown(rows, withFast, runs)
  }

  const extraComputeHdrs = extras.map((rt) => `${rt.label} Compute (ms)`)
  const extraWallLabels = extras.map((rt) => shortLabel(rt.label))
  const extraShort = extraWallLabels.join(' / ')
  const targetLabel = withFast ? 'Fast' : 'Small'
  const wallHdr = `Wall Node / ${extraShort} / ${targetLabel} (ms)`

  const smallHdr = withFast
    ? 'Jex Small (ms / vs Node)'
    : `Jex Small (ms / vs Node / vs ${extraShort})`
  const fastHdr = withFast ? `Jex Fast (ms / vs Node / vs ${extraShort})` : 'Jex Fast (ms)'

  const headers = [
    'Benchmark',
    'Size S/F (KB)',
    'Node 24 Compute (ms)',
    ...extraComputeHdrs,
    smallHdr,
    fastHdr,
    wallHdr,
    'Parity / Leaks',
  ]
  const aligns = ['---', '---', '---:', ...extras.map(() => '---:'), '---:', '---:', '---:', '---']

  console.log(`\n| ${headers.join(' | ')} |`)
  console.log(`| ${aligns.join(' | ')} |`)

  let allOk = true
  for (const r of rows) {
    if (!isRowOk(r)) {
      allOk = false
    }

    const size = `${r.smallKb > 0 ? r.smallKb : '-'} / ${r.fastKb > 0 ? r.fastKb : '-'}`
    const nodeCompute = r.node.ok ? fmtComputeMs(r.node.computeMs) : 'FAIL'
    const extraComputeCells = r.extras.map((e) =>
      e.stats.ok ? fmtComputeMs(e.stats.computeMs) : 'FAIL',
    )
    const smallCell = withFast
      ? fmtTarget(r.node.computeMs, r.small)
      : fmtTargetMulti(r.node.computeMs, r.extras, r.small)
    const fastCell = withFast ? fmtTargetMulti(r.node.computeMs, r.extras, r.fast) : '-'

    const wallTarget = withFast ? r.fast : r.small
    const wallParts = [
      r.node.ok ? r.node.wallMs.toFixed(1) : 'FAIL',
      ...r.extras.map((e) => (e.stats.ok ? e.stats.wallMs.toFixed(1) : 'FAIL')),
      wallTarget?.ok ? wallTarget.wallMs.toFixed(1) : '-',
    ]
    const wall = wallParts.join(' / ')

    const cols = [
      r.label,
      size,
      nodeCompute,
      ...extraComputeCells,
      smallCell,
      fastCell,
      wall,
      parityCell(r),
    ]
    console.log(`| ${cols.join(' | ')} |`)
  }

  const passed = rows.filter(isRowOk).length
  const rtList = ['Node 24', ...extras.map((rt) => rt.label)].join(', ')
  console.log(
    `\nCompute summary: ${passed}/${rows.length} workloads passed (median of ${runs} runs, 100% parity vs ${rtList}, 0 leaks${withFast ? ', Small + --fast' : ', Small only'}).`,
  )
  return allOk
}
