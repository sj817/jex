import { type ChildProcess, spawn, spawnSync } from 'node:child_process'
import { cpSync, existsSync, mkdirSync, mkdtempSync, rmSync, statSync, symlinkSync } from 'node:fs'
import net from 'node:net'
import { join, resolve } from 'node:path'
import { runKeepAliveBench } from './http-keepalive-load.ts'

interface ExtraRuntime {
  readonly label: string
  readonly bin: string
}

interface BenchArgs {
  readonly fast: boolean
  readonly extras: readonly ExtraRuntime[]
}

interface BuildInfo {
  readonly ms: number
  readonly bytes: number
  readonly modules: number
}

interface RuntimeEntry {
  readonly label: string
  readonly cmd: string
  readonly args: readonly string[]
}

const rootDir = resolve(import.meta.dirname, '..')
const cliPath = join(rootDir, 'jex.ts')
const win = process.platform === 'win32'
const BENCH_PATH = '/api/articles?tag=zig'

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

function getFreePort(): Promise<number> {
  return new Promise<number>((res, rej) => {
    const srv = net.createServer()
    srv.once('error', rej)
    srv.listen(0, '127.0.0.1', () => {
      const addr = srv.address()
      const port = typeof addr === 'object' && addr ? addr.port : 0
      srv.close(() => res(port))
    })
  })
}

function fmtBytes(bytes: number): string {
  const kb = bytes / 1024
  return kb >= 1024 ? `${(kb / 1024).toFixed(2)} MB` : `${Math.round(kb)} KB`
}

function prepareSandbox(workDir: string): void {
  const srcDir = join(rootDir, 'tests', 'fixtures', 'hono-conduit-67')
  cpSync(srcDir, workDir, { recursive: true })
  const honoDir = join(rootDir, '.jex', 'cache', 'npm-web', 'node_modules', 'hono')
  const zodDir = join(rootDir, '.jex', 'cache', 'npm-bench', 'node_modules', 'zod')

  if (!existsSync(honoDir) || !existsSync(zodDir)) {
    throw new Error('missing cached hono/zod under .jex/cache')
  }
  const nm = join(workDir, 'node_modules')
  mkdirSync(nm, { recursive: true })
  const linkType = win ? 'junction' : 'dir'
  symlinkSync(honoDir, join(nm, 'hono'), linkType)
  symlinkSync(zodDir, join(nm, 'zod'), linkType)
}

function buildJex(entry: string, outExe: string, extraFlags: readonly string[]): BuildInfo {
  const t0 = performance.now()
  const r = spawnSync(process.execPath, [cliPath, 'build', entry, ...extraFlags, '-o', outExe], {
    cwd: rootDir,
    encoding: 'utf8',
    timeout: 300000,
  })
  const ms = performance.now() - t0
  if (r.status !== 0) {
    throw new Error(`Jex build failed: ${r.stderr || r.stdout}`)
  }
  const combined = `${r.stderr}\n${r.stdout}`
  const modMatch = /(\d+)\s+modules?/.exec(combined)
  return {
    ms,
    bytes: statSync(outExe).size,
    modules: modMatch ? Number(modMatch[1]) : 0,
  }
}

function verifyParityAndLeaks(workDir: string, entry: string, verifyExe: string): string {
  const nRes = spawnSync(process.execPath, [entry], {
    cwd: workDir,
    encoding: 'utf8',
    timeout: 60000,
  })
  const jRes = spawnSync(verifyExe, [], { cwd: workDir, encoding: 'utf8', timeout: 60000 })
  if (nRes.status !== 0 || jRes.status !== 0) {
    throw new Error(`self-test failed: node=${nRes.status} jex=${jRes.status}`)
  }
  if (jRes.stdout !== nRes.stdout) {
    throw new Error(`CRUD stdout mismatch: ${jRes.stdout}`)
  }

  const memOk = /live_bytes=0 /.test(jRes.stderr)
  const col = /JEX_COLLECTIONS created=(\d+) destroyed=(\d+) /.exec(jRes.stderr)
  if (!memOk || !col || col[1] !== col[2]) {
    throw new Error(`memory/collection leak detected: ${jRes.stderr}`)
  }
  return `0B (${col[1]}/${col[2]})`
}

function waitForListening(child: ChildProcess, timeoutMs: number): Promise<number> {
  return new Promise<number>((res, rej) => {
    let buf = ''
    let settled = false
    const timer = setTimeout(() => {
      if (settled) {
        return
      }
      settled = true
      rej(new Error('server start timed out'))
    }, timeoutMs)
    const onData = (chunk: Buffer | string): void => {
      buf += typeof chunk === 'string' ? chunk : chunk.toString('utf8')
      const m = /LISTENING (\d+)/.exec(buf)
      if (m && !settled) {
        settled = true
        clearTimeout(timer)
        res(Number(m[1]))
      }
    }
    child.stdout?.on('data', onData)
    child.once('exit', (code) => {
      if (settled) {
        return
      }
      settled = true
      clearTimeout(timer)
      rej(new Error(`server exited early with code ${code}`))
    })
  })
}

async function stopServer(child: ChildProcess, port: number): Promise<void> {
  try {
    await fetch(`http://127.0.0.1:${port}/__shutdown`)
  } catch {
    child.kill()
  }
  await new Promise<void>((res) => {
    if (child.exitCode !== null) {
      res()
      return
    }
    const timer = setTimeout(() => {
      child.kill()
      res()
    }, 2000)
    child.once('exit', () => {
      clearTimeout(timer)
      res()
    })
  })
}

async function measureRuntime(rt: RuntimeEntry, workDir: string): Promise<string> {
  const port = await getFreePort()
  const t0 = performance.now()
  const child = spawn(rt.cmd, [...rt.args, '--serve', String(port)], {
    cwd: workDir,
    stdio: ['ignore', 'pipe', 'pipe'],
  })
  try {
    const actualPort = await waitForListening(child, 15000)
    const startupMs = performance.now() - t0
    const bench = await runKeepAliveBench(actualPort, BENCH_PATH, {
      warmupReqs: 40,
      seqReqs: 300,
      concConns: 32,
      concWarmupPerConn: 2,
      concPerConn: 40,
    })
    return (
      '| ' +
      rt.label +
      ' | ' +
      startupMs.toFixed(1) +
      ' | ' +
      bench.rps.toFixed(0) +
      ' | ' +
      bench.concRps.toFixed(0) +
      ' |'
    )
  } finally {
    await stopServer(child, port)
  }
}

async function main(): Promise<void> {
  const args = parseArgs(process.argv.slice(2))
  const tmpRoot = join(rootDir, '.jex', 'tmp')
  mkdirSync(tmpRoot, { recursive: true })
  const workDir = mkdtempSync(join(tmpRoot, 'oss-bench-hono-'))
  try {
    prepareSandbox(workDir)
    const entry = join(workDir, 'server.ts')
    const verifyExe = join(workDir, `hono-verify${win ? '.exe' : ''}`)
    const prodExe = join(workDir, `hono-prod${win ? '.exe' : ''}`)
    buildJex(entry, verifyExe, ['--memory-stats'])
    const leakSummary = verifyParityAndLeaks(workDir, entry, verifyExe)
    const prodBuild = buildJex(entry, prodExe, args.fast ? ['--fast'] : [])

    const runtimes: RuntimeEntry[] = [
      { label: 'Node 24', cmd: process.execPath, args: [entry] },
      ...args.extras.map((ext) => ({ label: ext.label, cmd: ext.bin, args: [entry] })),
      { label: args.fast ? 'Jex Native (--fast)' : 'Jex Native', cmd: prodExe, args: [] },
    ]
    console.log('\n### hono-conduit-67 Hono + Zod + SQLite Backend Benchmark')
    const mode = args.fast ? ' --fast' : ''
    const mods = prodBuild.modules > 0 ? `${prodBuild.modules} modules, ` : ''
    console.log(
      `- Build (real Hono + compat Zod${mode}): ${mods}${(prodBuild.ms / 1000).toFixed(2)}s, ${fmtBytes(prodBuild.bytes)}`,
    )
    console.log(`- CRUD parity & memory leaks: PASS (${leakSummary})\n`)
    console.log(
      '| Runtime | Cold Start (ms) | Seq Keep-Alive (req/s) | 32-Conn Keep-Alive (req/s) |',
    )
    console.log('| --- | ---: | ---: | ---: |')
    for (const rt of runtimes) {
      try {
        console.log(await measureRuntime(rt, workDir))
      } catch (err) {
        const msg = err instanceof Error ? err.message : String(err)
        console.log(`| ${rt.label} | N/A | N/A | N/A | <!-- ${msg} -->`)
      }
    }
  } finally {
    rmSync(workDir, { recursive: true, force: true })
  }
}

main()
