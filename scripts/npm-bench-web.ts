import { type ChildProcess, spawn, spawnSync } from 'node:child_process'
import { existsSync, mkdirSync, statSync, writeFileSync } from 'node:fs'
import { join, relative, resolve } from 'node:path'
import { fileURLToPath } from 'node:url'
import {
  DEFAULT_CONC_CONNS,
  DEFAULT_CONC_PER_CONN,
  DEFAULT_SEQ_REQS,
  runKeepAliveBench,
} from './http-keepalive-load.ts'

import { buildWebSpecs, type WebAppSpec } from './npm-bench-web-specs.ts'

type MemoryCheck = { readonly memOk: boolean; readonly colOk: boolean; readonly summary: string }

const ZERO_METRICS = {
  buildMs: 0,
  exeKb: 0,
  nodeBootMs: 0,
  jexBootMs: 0,
  nodeColdMs: 0,
  jexColdMs: 0,
  nodeRps: 0,
  jexRps: 0,
  nodeConcRps: 0,
  jexConcRps: 0,
  memory: '-',
}

type WebBenchRow = typeof ZERO_METRICS & {
  readonly label: string
  readonly mode: string
  readonly status: 'PASS' | 'SKIPPED' | 'BUILD_OK_RUNTIME_LIMIT' | 'COMPILE_LIMIT'
  readonly detail: string
}

type BenchCtx = {
  rootDir: string
  cliPath: string
  webDir: string
  fast: boolean
}

const win = process.platform === 'win32'
const COLD_RUNS = 3

function makeRow(
  spec: WebAppSpec,
  status: WebBenchRow['status'],
  detail: string,
  extra: Partial<WebBenchRow> = {},
): WebBenchRow {
  return { label: spec.label, mode: spec.mode, status, ...ZERO_METRICS, detail, ...extra }
}

function median(nums: readonly number[]): number {
  const s = [...nums].sort((a, b) => a - b)
  const m = Math.floor(s.length / 2)
  return s.length % 2 === 1 ? s[m] : (s[m - 1] + s[m]) / 2
}

function summarizeErr(raw: string): string {
  const line = raw
    .split(/\r?\n/)
    .map((l) => l.trim())
    .find((l) => l.length > 0)
  return line ? line.slice(0, 120) : 'unknown error'
}

function runTimed(cmd: string, args: readonly string[], cwd: string, timeout = 900000) {
  const t0 = performance.now()
  const r = spawnSync(cmd, [...args], { cwd, encoding: 'utf8', timeout })
  return {
    status: r.status ?? -1,
    stdout: r.stdout ?? '',
    stderr: r.stderr ?? '',
    ms: performance.now() - t0,
  }
}

function parseMem(stderr: string): MemoryCheck {
  const memOk = stderr.includes('live_bytes=0 ')
  const col = /JEX_COLLECTIONS created=(\d+) destroyed=(\d+) peak_live=(\d+)/.exec(stderr)
  const colOk = !col || col[1] === col[2]
  const memLabel = memOk ? '0B' : 'LEAK'
  const summary = col ? `${memLabel} (${col[1]}/${col[2]})` : memLabel
  return { memOk, colOk, summary }
}

function measureCold(
  cmd: string,
  args: readonly string[],
  cwd: string,
  expectedStdout: string | null,
  checkMem: boolean,
) {
  const times: number[] = []
  let stdout = ''
  let mem: MemoryCheck = { memOk: true, colOk: true, summary: '-' }
  for (let i = 0; i < COLD_RUNS; i++) {
    const r = runTimed(cmd, args, cwd, 60000)
    if (r.status !== 0) {
      return { ok: false, medianMs: 0, stdout: '', mem, error: summarizeErr(r.stderr || r.stdout) }
    }
    if (expectedStdout !== null && r.stdout !== expectedStdout) {
      return { ok: false, medianMs: 0, stdout: r.stdout, mem, error: 'stdout mismatch vs Node 24' }
    }
    if (i === 0) {
      stdout = r.stdout
    }
    if (checkMem) {
      mem = parseMem(r.stderr)
      if (!mem.memOk || !mem.colOk) {
        return { ok: false, medianMs: 0, stdout, mem, error: `memory leak (${mem.summary})` }
      }
    }
    times.push(r.ms)
  }
  return { ok: true, medianMs: median(times), stdout, mem, error: '' }
}

function waitReady(
  child: ChildProcess,
  getErr: () => string,
): Promise<{ port: number; bootMs: number } | string> {
  return new Promise<{ port: number; bootMs: number }>((resolveReady, reject) => {
    let outBuf = ''
    const timer = setTimeout(() => reject(new Error('server start timeout')), 15000)
    child.stdout?.setEncoding('utf8')
    child.stdout?.on('data', (chunk: string) => {
      outBuf += chunk
      const m = /READY (\d+)(?: ([0-9.]+))?/.exec(outBuf)
      if (m) {
        clearTimeout(timer)
        resolveReady({ port: Number(m[1]), bootMs: m[2] ? Number(m[2]) : 0 })
      }
    })
    child.once('exit', (code) => {
      clearTimeout(timer)
      reject(new Error(`server exited early (${code}): ${summarizeErr(getErr())}`))
    })
  }).catch((err: unknown) => {
    child.kill()
    return err instanceof Error ? err.message : String(err)
  })
}

function waitChildExit(child: ChildProcess): Promise<void> {
  return new Promise<void>((done) => {
    const timer = setTimeout(() => {
      child.kill()
      done()
    }, 3000)
    child.once('exit', () => {
      clearTimeout(timer)
      done()
    })
  })
}

async function measureThroughput(
  cmd: string,
  args: readonly string[],
  cwd: string,
  benchPath: string,
) {
  const child = spawn(cmd, [...args, '--serve'], { cwd, stdio: ['ignore', 'pipe', 'pipe'] })
  let errBuf = ''
  child.stderr.setEncoding('utf8')
  child.stderr.on('data', (chunk: string) => {
    errBuf += chunk
  })
  const ready = await waitReady(child, () => errBuf)
  if (typeof ready === 'string') {
    return { ok: false, bootMs: 0, rps: 0, concRps: 0, error: ready }
  }
  const { port, bootMs } = ready

  const base = `http://127.0.0.1:${port}`
  try {
    const { rps, concRps } = await runKeepAliveBench(port, benchPath)
    return { ok: true, bootMs, rps, concRps, error: '' }
  } catch (err: unknown) {
    return {
      ok: false,
      bootMs,
      rps: 0,
      concRps: 0,
      error: err instanceof Error ? err.message : String(err),
    }
  } finally {
    await fetch(`${base}/__shutdown`, { method: 'POST', headers: { connection: 'close' } }).catch(
      () => {},
    )
    await waitChildExit(child)
  }
}

async function runWebApp(spec: WebAppSpec, ctx: BenchCtx): Promise<WebBenchRow> {
  const appCacheDir = spec.cacheDir ?? ctx.webDir
  const relCache = relative(ctx.rootDir, appCacheDir).replaceAll('\\', '/')
  if (spec.pkg && !existsSync(join(appCacheDir, 'node_modules', spec.pkg))) {
    return makeRow(spec, 'SKIPPED', `missing ${spec.pkg} in ${relCache}/`)
  }

  const workDir = join(appCacheDir, 'bench')
  mkdirSync(join(workDir, 'public'), { recursive: true })
  writeFileSync(join(workDir, 'public', 'hello.txt'), 'hello-from-express-static\n')

  const entry = spec.entryPath ?? join(workDir, `${spec.id}-bench.ts`)
  if (spec.source) {
    writeFileSync(entry, spec.source)
  }
  const runCwd = spec.entryPath ? ctx.rootDir : workDir

  const nodeCold = measureCold(process.execPath, [entry], runCwd, null, false)
  if (!nodeCold.ok) {
    return makeRow(spec, 'COMPILE_LIMIT', `Node baseline failed: ${nodeCold.error}`)
  }

  const exe = join(workDir, `${spec.id}-bench${ctx.fast ? '-fast' : ''}${win ? '.exe' : ''}`)
  const buildArgs = [ctx.cliPath, 'build', entry, '--memory-stats', '-o', exe]
  if (spec.noBuiltinCompat) {
    buildArgs.splice(3, 0, '--no-builtin-compat')
  }
  if (ctx.fast) {
    buildArgs.splice(3, 0, '--fast')
  }
  const buildRes = runTimed(process.execPath, buildArgs, ctx.rootDir)
  if (buildRes.status !== 0) {
    return makeRow(spec, 'COMPILE_LIMIT', summarizeErr(buildRes.stderr || buildRes.stdout), {
      buildMs: buildRes.ms,
      nodeColdMs: nodeCold.medianMs,
    })
  }

  const exeKb = Math.round(statSync(exe).size / 1024)
  const jexCold = measureCold(exe, [], runCwd, nodeCold.stdout, true)
  if (!jexCold.ok) {
    return makeRow(spec, 'BUILD_OK_RUNTIME_LIMIT', jexCold.error, {
      buildMs: buildRes.ms,
      exeKb,
      nodeColdMs: nodeCold.medianMs,
      memory: jexCold.mem.summary,
    })
  }

  const nodeTp = await measureThroughput(process.execPath, [entry], runCwd, spec.benchPath)
  const jexTp = await measureThroughput(exe, [], runCwd, spec.benchPath)
  const tpOk = nodeTp.ok && jexTp.ok
  return makeRow(
    spec,
    tpOk ? 'PASS' : 'BUILD_OK_RUNTIME_LIMIT',
    tpOk ? '100% Node 24 parity, 0 leaks' : `throughput failed: ${jexTp.error || nodeTp.error}`,
    {
      buildMs: buildRes.ms,
      exeKb,
      nodeBootMs: nodeTp.bootMs,
      jexBootMs: jexTp.bootMs,
      nodeColdMs: nodeCold.medianMs,
      jexColdMs: jexCold.medianMs,
      nodeRps: nodeTp.rps,
      jexRps: jexTp.rps,
      nodeConcRps: nodeTp.concRps,
      jexConcRps: jexTp.concRps,
      memory: jexCold.mem.summary,
    },
  )
}

function printWebMarkdown(rows: readonly WebBenchRow[], fast: boolean) {
  const hdr =
    '| App | Mode | Status | Build (ms) | Binary (KB) | Boot (Node/Jex ms) | Node Cold (ms) | Jex Cold (ms) | Seq req/s (Node/Jex) | Conc req/s (Node/Jex) | Memory | Notes |'
  console.log(`\n${hdr}`)
  console.log('| --- | --- | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | --- | --- |')
  const fmt = (n: number, d = 1) => (n > 0 ? n.toFixed(d) : '-')
  for (const r of rows) {
    const size = r.exeKb > 0 ? String(r.exeKb) : '-'
    const boot =
      r.nodeBootMs > 0 || r.jexBootMs > 0 ? `${fmt(r.nodeBootMs, 2)} / ${fmt(r.jexBootMs, 2)}` : '-'
    const seq = `${fmt(r.nodeRps, 0)} / ${fmt(r.jexRps, 0)}`
    const conc = `${fmt(r.nodeConcRps, 0)} / ${fmt(r.jexConcRps, 0)}`
    console.log(
      `| ${r.label} | ${r.mode} | **${r.status}** | ${fmt(r.buildMs, 0)} | ${size} | ${boot} | ${fmt(r.nodeColdMs)} | ${fmt(r.jexColdMs)} | ${seq} | ${conc} | ${r.memory} | ${r.detail} |`,
    )
  }
  const pass = rows.filter((r) => r.status === 'PASS').length
  const profile = fast ? 'ReleaseFast (--fast)' : 'ReleaseSmall'
  console.log(
    `\nWeb summary (${profile}): ${pass}/${rows.length} HTTP apps passed Node 24 parity, 0-leak ARC, cold start (median of ${COLD_RUNS}), ${DEFAULT_SEQ_REQS}-req keep-alive seq & ${DEFAULT_CONC_CONNS}x${DEFAULT_CONC_PER_CONN} persistent keep-alive conc throughput.`,
  )
}

export async function runWebBench(rootDir: string, cliPath: string, args: readonly string[]) {
  const webDir = join(rootDir, '.jex', 'cache', 'npm-web')
  const fast = args.includes('--fast')
  const filter = args.filter((a) => !a.startsWith('--'))
  const specs = buildWebSpecs(rootDir)
  const selected = filter.length ? specs.filter((s) => filter.includes(s.id)) : specs

  for (const spec of selected) {
    if (!spec.pkg) {
      continue
    }
    const cacheDir = spec.cacheDir ?? webDir
    if (!existsSync(join(cacheDir, 'node_modules', spec.pkg))) {
      const rel = relative(rootDir, cacheDir).replaceAll('\\', '/')
      const pkgArg = spec.pkgInstallSpec ?? spec.pkg
      console.log(`Missing ${spec.pkg} in ${rel}/ — install into isolated cache:`)
      console.log(`  npm --prefix ${rel} install --no-audit --no-fund ${pkgArg}`)
    }
  }

  const ctx: BenchCtx = { rootDir, cliPath, webDir, fast }
  const rows: WebBenchRow[] = []
  for (const spec of selected) {
    rows.push(await runWebApp(spec, ctx))
  }
  printWebMarkdown(rows, fast)
}

if (process.argv[1] && resolve(process.argv[1]) === resolve(fileURLToPath(import.meta.url))) {
  const root = resolve(import.meta.dirname, '..')
  await runWebBench(root, join(root, 'jex.ts'), process.argv.slice(2))
}
