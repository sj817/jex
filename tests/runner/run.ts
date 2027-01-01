import { mkdirSync, mkdtempSync, rmSync } from 'node:fs'
import { join, resolve } from 'node:path'
import { stdlibExtraTests } from '../core/stdlib.ts'
import { stage38Alpha68Tests } from '../stages/c-alpha68.ts'
import { stage33CDirectSubstrHttp63Tests } from '../stages/c-direct-substr-http-63.ts'
import { stage36CMarkedCli66Tests } from '../stages/c-marked-cli-66.ts'
import { stage35CNbHttpExpress65Tests } from '../stages/c-nb-http-express-65.ts'
import { stage47NpmAsyncEvents69Tests } from '../stages/c-npm-async-events-69.ts'
import { stage46NpmCliConfig69Tests } from '../stages/c-npm-cli-config-69.ts'
import { stage39NpmCommander68Tests } from '../stages/c-npm-commander-68.ts'
import { stage42HonoMatrix68Tests } from '../stages/c-npm-hono-matrix-68.ts'
import { stage45NpmIdCrypto69Tests } from '../stages/c-npm-id-crypto-69.ts'
import { stage41NpmInfra68Tests } from '../stages/c-npm-infra-68.ts'
import { stage44NpmLodashUtils69Tests } from '../stages/c-npm-lodash-utils-69.ts'
import { stage43NpmTimeBytes69Tests } from '../stages/c-npm-time-bytes-69.ts'
import { stage48NpmWebStdlib69Tests } from '../stages/c-npm-web-stdlib-69.ts'
import { stage40NpmYaml68Tests } from '../stages/c-npm-yaml-68.ts'
import { stage37CRegexHono67Tests } from '../stages/c-regex-hono-67.ts'
import { stage32CSlabPicHttp62Tests } from '../stages/c-slab-pic-http-62.ts'
import { stage34CSraSoaDefineIc64Tests } from '../stages/c-sra-soa-defineic-64.ts'
import { stage31CStartupJson61Tests } from '../stages/c-startup-json-61.ts'
import { stage52Wave1HardbonesTests } from '../stages/c-wave1-hardbones.ts'
import { stage49WebExpress569Tests } from '../stages/c-web-express5-69.ts'
import { stage50WebFastify569Tests } from '../stages/c-web-fastify5-69.ts'
import { stage51WebKoa369Tests } from '../stages/c-web-koa3-69.ts'
import { stage28Ecosystem58Tests } from '../stages/ecosystem-58.ts'
import { stage29Ecosystem59Tests } from '../stages/ecosystem-59.ts'
import { stage30Ecosystem60Tests } from '../stages/ecosystem-60.ts'
import {
  registerCoreCollections,
  registerCoreExamples,
  registerCoreMemory,
  registerCoreMutationInvalid,
} from './core-suites.ts'
import {
  formatStageResultMarker,
  getCacheStats,
  matchesFilters,
  parseCliArgs,
  resetCacheStats,
  runStagePool,
  type StageSpec,
  stripResultMarker,
} from './parallel-runner.ts'
import { TestRunner } from './runner.ts'

type StageEntry = StageSpec & {
  register: (runner: TestRunner, tmp: string) => void
}

const st = (
  id: string,
  label: string,
  weight: number,
  register: StageEntry['register'],
): StageEntry => ({ id, label, weight, register })

const stages: StageEntry[] = [
  st('core-examples', 'Core Examples & Modules', 30, registerCoreExamples),
  st('core-memory', 'Core Memory ARC/No-ARC', 40, registerCoreMemory),
  st('core-collections', 'Core Collections & Runtime', 60, registerCoreCollections),
  st('core-mutation-invalid', 'Core Mutation & Invalid', 20, registerCoreMutationInvalid),
  st('stdlib', 'Stdlib Stages (1-27)', 100, (r) => stdlibExtraTests(r)),
  st('stage28-ecosystem-58', 'Stage 28 Ecosystem 58', 50, (r) => stage28Ecosystem58Tests(r)),
  st('stage29-ecosystem-59', 'Stage 29 Ecosystem 59', 50, (r) => stage29Ecosystem59Tests(r)),
  st('stage30-ecosystem-60', 'Stage 30 Ecosystem 60', 50, (r) => stage30Ecosystem60Tests(r)),
  st('stage31-c-startup-json-61', 'Stage 31 Startup JSON 61', 55, (r) =>
    stage31CStartupJson61Tests(r),
  ),
  st('stage32-c-slab-pic-http-62', 'Stage 32 Slab PIC HTTP 62', 55, (r) =>
    stage32CSlabPicHttp62Tests(r),
  ),
  st('stage33-c-direct-substr-http-63', 'Stage 33 Direct Substr HTTP 63', 55, (r) =>
    stage33CDirectSubstrHttp63Tests(r),
  ),
  st('stage34-c-sra-soa-defineic-64', 'Stage 34 SRA SOA DefineIC 64', 55, (r) =>
    stage34CSraSoaDefineIc64Tests(r),
  ),
  st('stage35-c-nb-http-express-65', 'Stage 35 NB HTTP Express 65', 60, (r) =>
    stage35CNbHttpExpress65Tests(r),
  ),
  st('stage36-c-marked-cli-66', 'Stage 36 Marked CLI 66', 65, (r) => stage36CMarkedCli66Tests(r)),
  st('stage37-c-regex-hono-67', 'Stage 37 Regex Hono 67', 65, (r) => stage37CRegexHono67Tests(r)),
  st('stage38-c-alpha68', 'Stage 38 Alpha 68 Kernel & Compact', 60, (r) => stage38Alpha68Tests(r)),
  st('stage39-c-npm-commander-68', 'Stage 39 NPM Commander 68', 65, (r) =>
    stage39NpmCommander68Tests(r),
  ),
  st('stage40-c-npm-yaml-68', 'Stage 40 NPM YAML 68', 70, (r) => stage40NpmYaml68Tests(r)),
  st('stage41-c-npm-infra-68', 'Stage 41 NPM Infra 68', 60, (r) => stage41NpmInfra68Tests(r)),
  st('stage42-c-npm-hono-matrix-68', 'Stage 42 NPM Hono Matrix 68', 75, (r) =>
    stage42HonoMatrix68Tests(r),
  ),
  st('stage43-c-npm-time-bytes-69', 'Stage 43 NPM Time Bytes 69', 65, (r) =>
    stage43NpmTimeBytes69Tests(r),
  ),
  st('stage44-c-npm-lodash-utils-69', 'Stage 44 NPM Lodash Utils 69', 65, (r) =>
    stage44NpmLodashUtils69Tests(r),
  ),
  st('stage45-c-npm-id-crypto-69', 'Stage 45 NPM ID Crypto 69', 65, (r) =>
    stage45NpmIdCrypto69Tests(r),
  ),
  st('stage46-c-npm-cli-config-69', 'Stage 46 NPM CLI Config 69', 65, (r) =>
    stage46NpmCliConfig69Tests(r),
  ),
  st('stage47-c-npm-async-events-69', 'Stage 47 NPM Async Events 69', 65, (r) =>
    stage47NpmAsyncEvents69Tests(r),
  ),
  st('stage48-c-npm-web-stdlib-69', 'Stage 48 NPM Web Stdlib 69', 65, (r) =>
    stage48NpmWebStdlib69Tests(r),
  ),
  st('stage49-c-web-express5-69', 'Stage 49 Web Express 5 69', 200, (r) =>
    stage49WebExpress569Tests(r),
  ),
  st('stage50-c-web-fastify5-69', 'Stage 50 Web Fastify 5 69', 200, (r) =>
    stage50WebFastify569Tests(r),
  ),
  st('stage51-c-web-koa3-69', 'Stage 51 Web Koa 3 69', 180, (r) => stage51WebKoa369Tests(r)),
  st('stage52-c-wave1-hardbones', 'Stage 52 Wave 1 Hardbones', 200, (r) =>
    stage52Wave1HardbonesTests(r),
  ),
]

async function runWorkerStage(stageId: string, jobs: number, noCache: boolean): Promise<void> {
  const stage = stages.find((s) => s.id === stageId)
  if (!stage) {
    throw Error(
      `unknown --worker-stage: ${stageId}. Available: ${stages.map((s) => s.id).join(', ')}`,
    )
  }
  if (noCache) {
    process.env.JEX_NO_NODE_CACHE = '1'
  }
  resetCacheStats()
  const tempRoot = resolve(import.meta.dirname, '../../.jex/tmp')
  mkdirSync(tempRoot, { recursive: true })

  const tmp = mkdtempSync(join(tempRoot, `jex-s-${stage.id}-`))
  const started = performance.now()

  let status = 0
  let cases = 0
  try {
    const runner = new TestRunner(tmp)
    stage.register(runner, tmp)
    await runner.runAll({ jobs })
    cases = runner.cases
  } catch (err) {
    status = 1
    console.error(err)
  } finally {
    rmSync(tmp, { recursive: true, force: true })
    const durationMs = Math.round(performance.now() - started)
    const stats = getCacheStats()
    console.log(
      formatStageResultMarker({
        id: stage.id,
        label: stage.label,
        status,
        durationMs,
        cases,
        cacheHits: stats.hits,
        cacheMisses: stats.misses,
        cacheBypassed: stats.bypassed,
      }),
    )
    if (status !== 0) {
      process.exitCode = 1
    }
  }
}

async function runCoordinator(
  jobs: number,
  filters: string[],
  noCache: boolean,
  keepGoing: boolean,
): Promise<void> {
  const matched = stages.filter((s) => matchesFilters(s, filters))
  if (!matched.length) {
    throw Error(
      `no stages matched --filter ${filters.join(',')}. Available: ${stages.map((s) => s.id).join(', ')}`,
    )
  }

  const entryScript = resolve(import.meta.dirname, 'run.ts')
  const started = performance.now()

  const results = await runStagePool(entryScript, matched, { jobs, noCache, keepGoing })
  const wallMs = Math.round(performance.now() - started)

  let totalCases = 0

  let totalHits = 0
  let totalMisses = 0

  let totalBypassed = 0
  let failures = 0

  for (const res of results) {
    const out = stripResultMarker(res.stdout)
    if (out) {
      console.log(out)
    }
    if (res.status !== 0) {
      failures++
      if (res.stderr.trim()) {
        console.error(res.stderr.trim())
      }
      console.error(`FAIL STAGE ${res.id} (${res.durationMs}ms, exit=${res.status})`)
    } else {
      console.log(
        `STAGE OK ${res.id} (${res.durationMs}ms, cases=${res.cases}, cache=${res.cacheHits}h/${res.cacheMisses}m/${res.cacheBypassed}b)`,
      )
    }
    totalCases += res.cases
    totalHits += res.cacheHits
    totalMisses += res.cacheMisses
    totalBypassed += res.cacheBypassed
  }

  console.log(
    `SUMMARY stages=${results.length - failures}/${results.length} jobs=${jobs} wall=${wallMs}ms cases=${totalCases} node_cache=${totalHits}hits/${totalMisses}misses/${totalBypassed}bypassed`,
  )
  if (failures > 0) {
    process.exitCode = 1
  }
}

const opts = parseCliArgs(process.argv.slice(2))
if (opts.workerStage) {
  await runWorkerStage(opts.workerStage, opts.jobs, opts.noCache)
} else {
  await runCoordinator(opts.jobs, opts.filters, opts.noCache, opts.keepGoing)
}
