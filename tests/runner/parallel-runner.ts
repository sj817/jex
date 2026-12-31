import { spawn } from 'node:child_process'
import { createHash, randomBytes } from 'node:crypto'
import { existsSync, mkdirSync, readFileSync, renameSync, writeFileSync } from 'node:fs'
import { availableParallelism } from 'node:os'
import { dirname, isAbsolute, join, resolve } from 'node:path'

export type CacheStats = {
  hits: number
  misses: number
  bypassed: number
}

export type CliOptions = {
  jobs: number
  filters: string[]
  workerStage: string | null
  noCache: boolean
  keepGoing: boolean
}

export type StageSpec = {
  id: string
  label: string
  weight: number
}

export type StageResult = {
  id: string
  label: string
  status: number | null
  durationMs: number
  cases: number
  cacheHits: number
  cacheMisses: number
  cacheBypassed: number
  stdout: string
  stderr: string
}

type CachedNodePayload = {
  version: 1
  node: string
  status: number
  stdout: string
  stderr: string
}

const repoRoot = resolve(import.meta.dirname, '../..')
const cacheDir = join(repoRoot, '.jex', 'cache', 'node-ref')
const RESULT_MARKER = '__JEX_STAGE_RESULT__='
const MAX_DEP_FILES = 64

const cacheStats: CacheStats = {
  hits: 0,
  misses: 0,
  bypassed: 0,
}

const IMPORT_RE =
  /(?:import|export)\s+(?:[\s\S]*?\s+from\s+)?['"](\.{1,2}\/[^'"]+)['"]|require\(\s*['"](\.{1,2}\/[^'"]+)['"]\s*\)/g
const NONDETERMINISTIC_RE =
  /\b(?:Date\.now|new\s+Date\s*\(\s*\)|Math\.random|performance\.now|process\.pid|process\.hrtime|process\.uptime|os\.uptime|randomUUID|randomBytes|listen\s*\(\s*0\b)/

export function getCacheStats(): CacheStats {
  return { ...cacheStats }
}

export function resetCacheStats(): void {
  cacheStats.hits = 0
  cacheStats.misses = 0
  cacheStats.bypassed = 0
}

export function defaultJobs(): number {
  const envJobs = Number(process.env.JEX_TEST_JOBS)
  if (Number.isInteger(envJobs) && envJobs > 0) {
    return envJobs
  }
  return Math.min(Math.max(2, availableParallelism()), 10)
}

export function parseCliArgs(argv: string[]): CliOptions {
  let jobs = defaultJobs()
  const filters: string[] = []
  let workerStage: string | null = null
  let noCache = process.env.JEX_NO_NODE_CACHE === '1'
  let keepGoing = false

  for (let i = 0; i < argv.length; i++) {
    const arg = argv[i]
    if (arg === '--jobs' && i + 1 < argv.length) {
      const parsed = Number(argv[++i])
      if (!Number.isInteger(parsed) || parsed < 1) {
        throw Error(`invalid --jobs value: ${argv[i]}`)
      }
      jobs = parsed
    } else if (arg.startsWith('--jobs=')) {
      const raw = arg.slice('--jobs='.length)
      const parsed = Number(raw)
      if (!Number.isInteger(parsed) || parsed < 1) {
        throw Error(`invalid --jobs value: ${raw}`)
      }
      jobs = parsed
    } else if (arg === '--filter' && i + 1 < argv.length) {
      for (const part of argv[++i].split(',')) {
        const trimmed = part.trim().toLowerCase()
        if (trimmed) {
          filters.push(trimmed)
        }
      }
    } else if (arg.startsWith('--filter=')) {
      for (const part of arg.slice('--filter='.length).split(',')) {
        const trimmed = part.trim().toLowerCase()
        if (trimmed) {
          filters.push(trimmed)
        }
      }
    } else if (arg === '--worker-stage' && i + 1 < argv.length) {
      workerStage = argv[++i]
    } else if (arg.startsWith('--worker-stage=')) {
      workerStage = arg.slice('--worker-stage='.length)
    } else if (arg === '--no-cache') {
      noCache = true
    } else if (arg === '--keep-going') {
      keepGoing = true
    }
  }

  return { jobs, filters, workerStage, noCache, keepGoing }
}

export function matchesFilters(stage: StageSpec, filters: string[]): boolean {
  if (!filters.length) {
    return true
  }
  const hay = `${stage.id} ${stage.label}`.toLowerCase()
  return filters.some((kw) => hay.includes(kw))
}

function hasVolatileArg(args: string[]): boolean {
  for (const arg of args) {
    const norm = arg.replaceAll('\\', '/').toLowerCase()
    if (
      norm.includes('.jex/tmp/') ||
      norm.includes('appdata/local/temp') ||
      norm.includes('/tmp/') ||
      norm.includes('w2-t') ||
      norm.includes('jex test ')
    ) {
      return true
    }
  }
  return false
}

function resolveLocalImport(fromFile: string, specifier: string): string | null {
  const base = resolve(dirname(fromFile), specifier)
  const candidates = [
    base,
    `${base}.ts`,
    `${base}.js`,
    `${base}.mjs`,
    `${base}.cjs`,
    `${base}.json`,
    join(base, 'index.ts'),
    join(base, 'index.js'),
  ]
  for (const candidate of candidates) {
    if (existsSync(candidate)) {
      return candidate
    }
  }
  return null
}

function collectFixtureHash(entryFile: string, args: string[]): string | null {
  const absEntry = isAbsolute(entryFile) ? entryFile : resolve(entryFile)
  if (!existsSync(absEntry) || hasVolatileArg(args)) {
    return null
  }

  const visited = new Map<string, string>()
  const queue = [absEntry]

  while (queue.length > 0) {
    const file = queue.pop()
    if (!file || visited.has(file)) {
      continue
    }
    if (visited.size >= MAX_DEP_FILES) {
      return null
    }

    let content: string
    try {
      content = readFileSync(file, 'utf8')
    } catch {
      return null
    }

    if (NONDETERMINISTIC_RE.test(content)) {
      return null
    }

    const fileHash = createHash('sha256').update(content).digest('hex')
    visited.set(file, fileHash)

    for (const match of content.matchAll(IMPORT_RE)) {
      const spec = match[1] ?? match[2]
      if (!spec) {
        continue
      }
      const dep = resolveLocalImport(file, spec)
      if (dep && !visited.has(dep)) {
        queue.push(dep)
      }
    }
  }

  const hash = createHash('sha256')
  hash.update(`node:${process.version}\n`)
  hash.update(`platform:${process.platform}:${process.arch}\n`)
  hash.update(`args:${JSON.stringify(args)}\n`)
  const entries = [...visited.entries()].sort((a, b) => a[0].localeCompare(b[0]))
  for (const [file, digest] of entries) {
    hash.update(`${file}:${digest}\n`)
  }
  return hash.digest('hex')
}

function readCachedResult(key: string): CachedNodePayload | null {
  const file = join(cacheDir, `${key}.json`)
  if (!existsSync(file)) {
    return null
  }
  try {
    const raw = readFileSync(file, 'utf8')
    const parsed = JSON.parse(raw) as Partial<CachedNodePayload>
    if (
      parsed.version !== 1 ||
      parsed.node !== process.version ||
      typeof parsed.status !== 'number' ||
      typeof parsed.stdout !== 'string' ||
      typeof parsed.stderr !== 'string'
    ) {
      return null
    }
    return parsed as CachedNodePayload
  } catch {
    return null
  }
}

function writeCachedResult(key: string, payload: CachedNodePayload): void {
  try {
    mkdirSync(cacheDir, { recursive: true })
    const target = join(cacheDir, `${key}.json`)
    const tmpFile = `${target}.${process.pid}.${randomBytes(4).toString('hex')}.tmp`
    writeFileSync(tmpFile, JSON.stringify(payload), 'utf8')
    renameSync(tmpFile, target)
  } catch {
    // Cache writes are best-effort; ignore races or filesystem glitches.
  }
}

export async function runNodeBaselineCached(
  file: string,
  args: string[],
  runnerFn: (
    exe: string,
    runArgs: string[],
  ) => Promise<{ status: number | null; stdout: string; stderr: string }>,
  options?: { noCache?: boolean },
): Promise<string> {
  const disableCache = options?.noCache ?? process.env.JEX_NO_NODE_CACHE === '1'
  const key = disableCache ? null : collectFixtureHash(file, args)

  if (key) {
    const hit = readCachedResult(key)
    if (hit && hit.status === 0) {
      cacheStats.hits++
      return hit.stdout
    }
  } else {
    cacheStats.bypassed++
  }

  const res = await runnerFn(process.execPath, [file, ...args])
  if (res.status !== 0) {
    throw Error(`node baseline failed (${file} ${args.join(' ')}): ${res.stderr}`)
  }

  if (key) {
    cacheStats.misses++
    writeCachedResult(key, {
      version: 1,
      node: process.version,
      status: 0,
      stdout: res.stdout,
      stderr: res.stderr,
    })
  }
  return res.stdout
}

export function formatStageResultMarker(result: Omit<StageResult, 'stdout' | 'stderr'>): string {
  return `${RESULT_MARKER}${JSON.stringify(result)}`
}

function parseStageMarker(
  stdout: string,
  fallback: StageSpec,
  status: number | null,
  durationMs: number,
): Omit<StageResult, 'stdout' | 'stderr'> {
  const lines = stdout.split(/\r?\n/)
  for (let i = lines.length - 1; i >= 0; i--) {
    const line = lines[i]
    if (!line.startsWith(RESULT_MARKER)) {
      continue
    }
    try {
      const parsed = JSON.parse(line.slice(RESULT_MARKER.length)) as Partial<StageResult>
      return {
        id: fallback.id,
        label: fallback.label,
        status: typeof parsed.status === 'number' ? parsed.status : status,
        durationMs: typeof parsed.durationMs === 'number' ? parsed.durationMs : durationMs,
        cases: typeof parsed.cases === 'number' ? parsed.cases : 0,
        cacheHits: typeof parsed.cacheHits === 'number' ? parsed.cacheHits : 0,
        cacheMisses: typeof parsed.cacheMisses === 'number' ? parsed.cacheMisses : 0,
        cacheBypassed: typeof parsed.cacheBypassed === 'number' ? parsed.cacheBypassed : 0,
      }
    } catch {
      break
    }
  }
  return {
    id: fallback.id,
    label: fallback.label,
    status,
    durationMs,
    cases: 0,
    cacheHits: 0,
    cacheMisses: 0,
    cacheBypassed: 0,
  }
}

function spawnStageWorker(
  entryScript: string,
  stage: StageSpec,
  innerJobs: number,
  noCache: boolean,
): Promise<StageResult> {
  return new Promise((done) => {
    const started = performance.now()
    const args = [entryScript, '--worker-stage', stage.id, '--jobs', String(innerJobs)]
    if (noCache) {
      args.push('--no-cache')
    }
    const child = spawn(process.execPath, args, {
      cwd: repoRoot,
      env: { ...process.env, JEX_TEST_JOBS: String(innerJobs) },
      windowsHide: true,
      stdio: ['ignore', 'pipe', 'pipe'],
    })
    let stdout = ''
    let stderr = ''
    child.stdout.setEncoding('utf8')
    child.stderr.setEncoding('utf8')
    child.stdout.on('data', (chunk: string) => {
      stdout += chunk
    })
    child.stderr.on('data', (chunk: string) => {
      stderr += chunk
    })
    child.on('error', (err) => {
      const durationMs = Math.round(performance.now() - started)
      done({
        id: stage.id,
        label: stage.label,
        status: 1,
        durationMs,
        cases: 0,
        cacheHits: 0,
        cacheMisses: 0,
        cacheBypassed: 0,
        stdout,
        stderr: `${stderr}
${String(err)}`.trim(),
      })
    })
    child.on('close', (status) => {
      const durationMs = Math.round(performance.now() - started)
      done({ ...parseStageMarker(stdout, stage, status, durationMs), stdout, stderr })
    })
  })
}

export async function runStagePool(
  entryScript: string,
  stages: StageSpec[],
  options: { jobs: number; noCache: boolean; keepGoing?: boolean },
): Promise<StageResult[]> {
  if (!stages.length) {
    return []
  }
  const order = new Map<string, number>(stages.map((s, idx) => [s.id, idx]))
  // LPT: schedule longest/heaviest stages first for balanced multi-core load.
  const queue = [...stages].sort(
    (a, b) => b.weight - a.weight || (order.get(a.id) ?? 0) - (order.get(b.id) ?? 0),
  )
  const workerCount = Math.min(options.jobs, queue.length)
  const innerJobs =
    queue.length === 1 ? options.jobs : Math.max(1, Math.floor(options.jobs / workerCount))
  const results: StageResult[] = []
  let cursor = 0
  let failed = false
  const workers = Array.from({ length: workerCount }, async () => {
    while (!failed && cursor < queue.length) {
      const stage = queue[cursor++]
      const res = await spawnStageWorker(entryScript, stage, innerJobs, options.noCache)
      results.push(res)
      if (res.status !== 0 && !options.keepGoing) {
        failed = true
      }
    }
  })
  await Promise.all(workers)
  results.sort((a, b) => (order.get(a.id) ?? 0) - (order.get(b.id) ?? 0))
  return results
}

export function stripResultMarker(stdout: string): string {
  return stdout
    .split(/\r?\n/)
    .filter((line) => !line.startsWith(RESULT_MARKER))
    .join('\n')
    .trimEnd()
}
