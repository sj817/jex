import { spawnSync } from 'node:child_process'
import {
  cpSync,
  existsSync,
  mkdirSync,
  mkdtempSync,
  readdirSync,
  rmSync,
  statSync,
  writeFileSync,
} from 'node:fs'
import { join, resolve } from 'node:path'

type ExtraRuntime = { readonly label: string; readonly bin: string }
type BenchArgs = { readonly fast: boolean; readonly extras: readonly ExtraRuntime[] }
type BuildInfo = { readonly ms: number; readonly bytes: number; readonly modules: number }
type SampleStat = { readonly medianMs: number; readonly ok: boolean; readonly detail: string }
type ThroughputStat = {
  readonly ok: boolean
  readonly ms: number
  readonly mbPerSec: number
  readonly docsPerSec: number
  readonly checksum: string
}

const rootDir = resolve(import.meta.dirname, '..')
const cliPath = join(rootDir, 'jex.ts')
const win = process.platform === 'win32'

function parseArgs(argv: readonly string[]): BenchArgs {
  let fast = true
  const extras: ExtraRuntime[] = []
  for (let i = 0; i < argv.length; i++) {
    const arg = argv[i]
    if (arg === '--fast') {
      fast = true
    } else if (arg === '--no-fast') {
      fast = false
    } else if (arg === '--extra-rt' && i + 1 < argv.length) {
      const raw = argv[++i]
      const eq = raw.indexOf('=')
      if (eq > 0 && eq < raw.length - 1) {
        extras.push({ label: raw.slice(0, eq), bin: raw.slice(eq + 1) })
      }
    }
  }
  return { fast, extras }
}

function median(values: readonly number[]): number {
  const sorted = [...values].sort((a, b) => a - b)
  const mid = Math.floor(sorted.length / 2)
  return sorted.length % 2 === 1 ? sorted[mid] : (sorted[mid - 1] + sorted[mid]) / 2
}

function buildGfmSection(idx: number): string {
  return [
    `## Section ${idx}: Release Notes & Spec`,
    '',
    `Paragraph ${idx} with **bold**, *italic*, ~~strike~~, \`inline_${idx}\`, and [link](https://example.com/${idx}).`,
    '',
    '- [x] Completed task item one',
    '- [ ] Pending task item two',
    '',
    '| Column A | Column B | Column C |',
    '| :--- | :---: | ---: |',
    `| item-${idx}-1 | alpha | ${idx * 10} |`,
    `| item-${idx}-2 | beta | ${idx * 20} |`,
    '',
    '> Outer blockquote line',
    '> > Inner nested blockquote with `code`',
    '',
    '```ts',
    `export function compute${idx}(x: number): number { return x * 2 + ${idx} }`,
    '```',
    '',
  ].join('\n')
}

function buildSizedDoc(targetBytes: number): string {
  const parts: string[] = ['# Benchmark Document\n\n']
  let total = parts[0].length
  let idx = 1
  while (total < targetBytes) {
    const sec = buildGfmSection(idx++)
    parts.push(sec)
    total += sec.length
  }
  return parts.join('').slice(0, targetBytes)
}

function ensureMarkedSource(): string {
  const cached = join(rootDir, '.jex', 'cache', 'oss-bench', 'marked-18.4.5')
  if (existsSync(join(cached, 'src', 'marked.ts'))) {
    return cached
  }
  mkdirSync(join(rootDir, '.jex', 'cache', 'oss-bench'), { recursive: true })
  const r = spawnSync(
    'git',
    [
      'clone',
      '--depth',
      '1',
      '--branch',
      'v18.4.5',
      'https://github.com/markedjs/marked.git',
      cached,
    ],
    { encoding: 'utf8', stdio: 'pipe', timeout: 120000 },
  )

  if (r.status !== 0 || !existsSync(join(cached, 'src', 'marked.ts'))) {
    throw new Error(`failed to prepare marked@18.4.5 source: ${r.stderr || r.stdout}`)
  }
  return cached
}

function prepareSandbox(srcDir: string, workDir: string): number {
  for (const sub of ['src', 'bin', 'man']) {
    if (existsSync(join(srcDir, sub))) {
      cpSync(join(srcDir, sub), join(workDir, sub), { recursive: true })
    }
  }
  cpSync(join(srcDir, 'package.json'), join(workDir, 'package.json'))
  mkdirSync(join(workDir, 'lib'), { recursive: true })
  writeFileSync(join(workDir, 'lib', 'marked.esm.js'), "export * from '../src/marked.ts'\n", 'utf8')
  const srcCount = readdirSync(join(workDir, 'src')).filter((f) => f.endsWith('.ts')).length
  const binCount = readdirSync(join(workDir, 'bin')).filter((f) => f.endsWith('.js')).length
  return srcCount + binCount + 1
}

function buildJex(
  entry: string,
  outExe: string,
  extraFlags: readonly string[],
  modules: number,
  noCompat = false,
): BuildInfo {
  const t0 = performance.now()
  const r = spawnSync(
    process.execPath,
    [
      cliPath,
      'build',
      entry,
      ...(noCompat ? ['--no-builtin-compat'] : []),
      ...extraFlags,
      '-o',
      outExe,
    ],
    { cwd: rootDir, encoding: 'utf8', timeout: 300000 },
  )

  const ms = performance.now() - t0
  if (r.status !== 0) {
    throw new Error(`Jex build failed (${entry}): ${r.stderr || r.stdout}`)
  }
  return { ms, bytes: statSync(outExe).size, modules }
}

function measureWall(
  cmd: string,
  args: readonly string[],
  cwd: string,
  warmup: number,
  samples: number,
): SampleStat {
  for (let i = 0; i < warmup; i++) {
    const r = spawnSync(cmd, [...args], { cwd, encoding: 'utf8', timeout: 60000 })
    if (r.status !== 0) {
      return { medianMs: 0, ok: false, detail: `exit ${r.status}` }
    }
  }
  const times: number[] = []
  for (let i = 0; i < samples; i++) {
    const t0 = performance.now()
    const r = spawnSync(cmd, [...args], { cwd, encoding: 'utf8', timeout: 60000 })
    const dt = performance.now() - t0
    if (r.status !== 0) {
      return { medianMs: 0, ok: false, detail: `exit ${r.status}` }
    }
    times.push(dt)
  }
  return { medianMs: median(times), ok: true, detail: 'ok' }
}

function verifyParityAndLeaks(
  workDir: string,
  nodeEntry: string,
  verifyExe: string,
  doc128kPath: string,
): string {
  const nodeOut = spawnSync(process.execPath, [nodeEntry, '-i', doc128kPath], {
    cwd: workDir,
    encoding: 'utf8',
    timeout: 60000,
    maxBuffer: 16 * 1024 * 1024,
  })
  const jexOut = spawnSync(verifyExe, ['-i', doc128kPath], {
    cwd: workDir,
    encoding: 'utf8',
    timeout: 60000,
    maxBuffer: 16 * 1024 * 1024,
  })
  if (nodeOut.status !== 0 || jexOut.status !== 0) {
    throw new Error(`parity run failed: node=${nodeOut.status} jex=${jexOut.status}`)
  }
  if (jexOut.stdout !== nodeOut.stdout) {
    throw new Error(
      `128KB HTML mismatch: jex=${jexOut.stdout.length} node=${nodeOut.stdout.length}`,
    )
  }

  const memOk = /live_bytes=0 /.test(jexOut.stderr)
  const col = /JEX_COLLECTIONS created=(\d+) destroyed=(\d+) /.exec(jexOut.stderr)
  const colOk = col !== null && col[1] === col[2]
  if (!memOk || !colOk) {
    throw new Error(`memory/collection leak detected:\n${jexOut.stderr}`)
  }
  return `0B (${col[1]}/${col[2]})`
}

function writeBatchDriver(workDir: string, docPath: string, docsCount: number): string {
  const driver = join(workDir, 'bench-batch.ts')
  const escapedPath = docPath.split(String.fromCharCode(92)).join('/')
  const code = [
    "import { readFileSync } from 'node:fs'",
    "import { marked } from './lib/marked.esm.js'",
    `const doc = readFileSync('${escapedPath}', 'utf8')`,
    `const count = ${docsCount}`,
    'let totalLen = 0',
    'const t0 = performance.now()',
    'for (let i = 0; i < count; i++) {',
    '  const html = marked.parse(doc, { gfm: true }) as string',
    '  totalLen += html.length',
    '}',
    'const ms = performance.now() - t0',
    "console.log('BATCH_MS', ms.toFixed(3))",
    "console.log('BATCH_LEN', totalLen)",
    '',
  ].join('\n')
  writeFileSync(driver, code, 'utf8')
  return driver
}

function runBatch(
  cmd: string,
  args: readonly string[],
  cwd: string,
  totalBytes: number,
  docsCount: number,
): ThroughputStat {
  const r = spawnSync(cmd, [...args], { cwd, encoding: 'utf8', timeout: 120000 })
  if (r.status !== 0) {
    return { ok: false, ms: 0, mbPerSec: 0, docsPerSec: 0, checksum: 'FAIL' }
  }
  const msMatch = /^BATCH_MS ([0-9.]+)$/m.exec(r.stdout)
  const lenMatch = /^BATCH_LEN (\d+)$/m.exec(r.stdout)
  if (!msMatch || !lenMatch) {
    return { ok: false, ms: 0, mbPerSec: 0, docsPerSec: 0, checksum: 'FAIL' }
  }
  const ms = Number(msMatch[1])
  const sec = ms / 1000
  const mbPerSec = sec > 0 ? totalBytes / (1024 * 1024) / sec : 0
  const docsPerSec = sec > 0 ? docsCount / sec : 0
  return { ok: true, ms, mbPerSec, docsPerSec, checksum: lenMatch[1] }
}

type RuntimeEntry = {
  readonly label: string
  readonly cmd: string
  readonly cliPrefix: readonly string[]
  readonly batchPrefix: readonly string[]
  readonly isNative: boolean
}

function fmtBytes(bytes: number): string {
  const kb = bytes / 1024
  return kb >= 1024 ? `${(kb / 1024).toFixed(2)} MB` : `${Math.round(kb)} KB`
}

function fmtMbSec(bytes: number, ms: number): string {
  if (ms <= 0) {
    return '-'
  }
  return `${(bytes / (1024 * 1024) / (ms / 1000)).toFixed(2)} MB/s`
}

function runSuite(workDir: string, args: BenchArgs, moduleCount: number): void {
  const doc4k = join(workDir, 'doc-4k.md')
  const doc32k = join(workDir, 'doc-32k.md')
  const doc128k = join(workDir, 'doc-128k.md')
  const bytes4k = 4 * 1024
  const bytes32k = 32 * 1024
  const bytes128k = 128 * 1024
  const docsCount = 200
  writeFileSync(doc4k, buildSizedDoc(bytes4k), 'utf8')
  writeFileSync(doc32k, buildSizedDoc(bytes32k), 'utf8')
  writeFileSync(doc128k, buildSizedDoc(bytes128k), 'utf8')

  const rawEntryCli = join(workDir, 'bin', 'marked.js')
  const npmEntryCli = join(
    rootDir,
    '.jex',
    'cache',
    'npm-bench',
    'node_modules',
    'marked',
    'bin',
    'marked.js',
  )
  const entryCli = existsSync(npmEntryCli) ? npmEntryCli : rawEntryCli
  const rawExe = join(workDir, `marked-raw16${win ? '.exe' : ''}`)
  const verifyExe = join(workDir, `marked-verify${win ? '.exe' : ''}`)
  const prodExe = join(workDir, `marked${win ? '.exe' : ''}`)
  const batchDriver = writeBatchDriver(workDir, doc32k, docsCount)
  const batchExe = join(workDir, `marked-batch${win ? '.exe' : ''}`)

  const prodFlags = args.fast ? ['--fast'] : []
  const rawBuild = buildJex(rawEntryCli, rawExe, prodFlags, moduleCount, true)
  buildJex(entryCli, verifyExe, ['--memory-stats'], moduleCount, false)
  const memSummary = verifyParityAndLeaks(workDir, entryCli, verifyExe, doc128k)

  const cliBuild = buildJex(entryCli, prodExe, prodFlags, 4, false)
  buildJex(batchDriver, batchExe, prodFlags, 4, false)

  const runtimes: RuntimeEntry[] = [
    {
      label: 'Node 24',
      cmd: process.execPath,
      cliPrefix: [entryCli],
      batchPrefix: [batchDriver],
      isNative: false,
    },
    ...args.extras.map((ext) => ({
      label: ext.label,
      cmd: ext.bin,
      cliPrefix: [entryCli],
      batchPrefix: [batchDriver],
      isNative: false,
    })),
    {
      label: args.fast ? 'Jex Native (--fast)' : 'Jex Native',
      cmd: prodExe,
      cliPrefix: [],
      batchPrefix: [],
      isNative: true,
    },
  ]

  console.log('\n### marked@18.4.5 Multi-Module CLI Build Summary')
  console.log(
    `- Raw 16-module TS (--no-builtin-compat): ${rawBuild.modules} modules, ${(rawBuild.ms / 1000).toFixed(2)}s, ${fmtBytes(rawBuild.bytes)}`,
  )
  console.log(
    `- Default CLI (acyclic bridge): ${(cliBuild.ms / 1000).toFixed(2)}s, ${fmtBytes(cliBuild.bytes)}`,
  )
  console.log(`- 128 KB GFM parity & leaks: PASS (${memSummary})\n`)

  console.log(
    '| Runtime | `--version` (ms) | `4 KB` CLI (ms) | `128 KB` CLI (ms / MB/s) | Batch `200×32KB` (ms / MB/s / docs/s) |',
  )
  console.log('| --- | ---: | ---: | ---: | ---: |')

  const totalBatchBytes = docsCount * bytes32k
  let baselineChecksum = ''
  for (const rt of runtimes) {
    const vStat = measureWall(rt.cmd, [...rt.cliPrefix, '--version'], workDir, 2, 15)
    const s4 = measureWall(rt.cmd, [...rt.cliPrefix, '-i', doc4k], workDir, 2, 15)
    const s128 = measureWall(rt.cmd, [...rt.cliPrefix, '-i', doc128k], workDir, 2, 11)
    const batchCmd = rt.isNative ? batchExe : rt.cmd
    const batchArgs = rt.isNative ? [] : rt.batchPrefix
    const batch = runBatch(batchCmd, batchArgs, workDir, totalBatchBytes, docsCount)
    if (rt.label === 'Node 24' && batch.ok) {
      baselineChecksum = batch.checksum
    }
    const vCell = vStat.ok ? vStat.medianMs.toFixed(1) : 'FAIL'
    const c4 = s4.ok ? s4.medianMs.toFixed(1) : 'FAIL'
    const c128 = s128.ok
      ? `${s128.medianMs.toFixed(1)} (${fmtMbSec(bytes128k, s128.medianMs)})`
      : 'FAIL'
    const matchMark =
      baselineChecksum && batch.ok && batch.checksum !== baselineChecksum ? ' MISMATCH' : ''
    const bCell = batch.ok
      ? `${batch.ms.toFixed(1)} (${batch.mbPerSec.toFixed(2)} MB/s, ${batch.docsPerSec.toFixed(0)} docs/s)${matchMark}`
      : 'FAIL'
    console.log(`| ${rt.label} | ${vCell} | ${c4} | ${c128} | ${bCell} |`)
  }
}

function main(): void {
  const args = parseArgs(process.argv.slice(2))
  const srcDir = ensureMarkedSource()
  const tmpRoot = join(rootDir, '.jex', 'tmp')
  mkdirSync(tmpRoot, { recursive: true })
  const workDir = mkdtempSync(join(tmpRoot, 'oss-bench-cli-'))
  try {
    const moduleCount = prepareSandbox(srcDir, workDir)
    runSuite(workDir, args, moduleCount)
  } finally {
    rmSync(workDir, { recursive: true, force: true })
  }
}

main()
