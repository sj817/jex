import { LRUCache } from 'lru-cache'
import qs from 'qs'
import semver from 'semver'
import type { InfraSummary, QuerySpec, ResolutionRecord } from './types.ts'

const VERSION_POOL: string[] = [
  '0.9.0',
  '1.0.0',
  '1.2.3-alpha.2',
  '1.2.3-beta.1',
  '1.2.3',
  '1.5.4',
  '1.9.8',
  '2.0.0-alpha.1',
  '2.0.0-alpha.5',
  '2.1.0',
  '2.4.2',
  '3.0.0-rc.1',
  '3.0.0',
]

const COMPLEX_RANGE = '^1.2.3 || >=2.0.0-alpha.1 <3.0.0'

export function parseQuerySpec(raw: string): QuerySpec {
  const parsed = qs.parse(raw) as {
    scope?: string
    range?: string
    tags?: string[]
    meta?: { strict?: string; limit?: string }
  }
  return {
    scope: typeof parsed.scope === 'string' ? parsed.scope : 'default',
    range: typeof parsed.range === 'string' ? parsed.range : COMPLEX_RANGE,
    tags: Array.isArray(parsed.tags) ? parsed.tags.map(String) : [],
    meta: {
      strict: parsed.meta && typeof parsed.meta.strict === 'string' ? parsed.meta.strict : 'false',
      limit: parsed.meta && typeof parsed.meta.limit === 'string' ? parsed.meta.limit : '10',
    },
  }
}

export function runSemverChecks(): { ok: boolean; sortedSample: string } {
  const validOk = semver.valid('1.2.3') === '1.2.3' && semver.valid('not-a-ver') === null
  const cleanOk = semver.clean('  =v1.2.3-alpha.1  ') === '1.2.3-alpha.1'
  const satOk =
    semver.satisfies('1.5.4', COMPLEX_RANGE) &&
    semver.satisfies('2.0.0-alpha.5', COMPLEX_RANGE) &&
    !semver.satisfies('3.0.0', COMPLEX_RANGE)
  const maxOk = semver.maxSatisfying(VERSION_POOL, COMPLEX_RANGE) === '2.4.2'
  const sorted = semver.sort(['2.0.0', '1.2.3-beta.1', '1.2.3', '1.2.3-alpha.2', '0.9.0'])
  const sortedSample = sorted.join(',')
  const incOk =
    semver.inc('1.2.3', 'minor') === '1.3.0' &&
    semver.inc('1.2.3-alpha.1', 'prerelease', 'alpha') === '1.2.3-alpha.2'
  const diffOk =
    semver.diff('1.2.3', '2.0.0') === 'major' && semver.diff('1.2.3', '1.2.4') === 'patch'
  const coerced = semver.coerce('v42.6.7.9.3-alpha')
  const coerceOk = coerced !== null && coerced.version === '42.6.7'
  return {
    ok: validOk && cleanOk && satOk && maxOk && incOk && diffOk && coerceOk,
    sortedSample,
  }
}

export function runLruEvictionChecks(): { ok: boolean; evictedCount: number } {
  const cache = new LRUCache<string, number>({ max: 64 })
  for (let i = 0; i < 80; i++) {
    cache.set(`k-${i}`, i * 10)
    if (i === 5) {
      cache.get('k-0')
    }
  }
  const hasEvicted1 = cache.has('k-1')
  const hasEvicted15 = cache.has('k-15')
  const hasNewest = cache.has('k-79') && cache.get('k-79') === 790
  const sizeOk = cache.size === 64
  const deleted = cache.delete('k-70')
  const afterDeleteOk = deleted && !cache.has('k-70') && cache.size === 63
  let iterCount = 0
  for (const key of cache.keys()) {
    if (key.startsWith('k-')) iterCount++
  }
  const iterOk = iterCount === 63
  return {
    ok: !hasEvicted1 && !hasEvicted15 && hasNewest && sizeOk && afterDeleteOk && iterOk,
    evictedCount: 80 - 64,
  }
}

export function runInfraPipeline(): InfraSummary {
  const semverCheck = runSemverChecks()
  const lruCheck = runLruEvictionChecks()

  const resolverCache = new LRUCache<string, ResolutionRecord>({ max: 64 })
  const rawQueries = [
    'scope=core&range=%5E1.2.3&tags[]=alpha&tags[]=beta&meta[strict]=true&meta[limit]=5',
    'scope=edge&range=%3E%3D2.0.0-alpha.1%20%3C3.0.0&tags[]=wasm&tags[]=aot&meta[strict]=false&meta[limit]=12',
    'scope=core&range=%5E1.2.3&tags[]=alpha&tags[]=beta&meta[strict]=true&meta[limit]=5',
  ]

  const records: ResolutionRecord[] = []
  let firstRebuilt = ''
  for (let i = 0; i < rawQueries.length; i++) {
    const raw = rawQueries[i]
    const spec = parseQuerySpec(raw)
    const canonical = qs.stringify(spec, { encode: false, sort: (a, b) => a.localeCompare(b) })
    if (i === 0) firstRebuilt = canonical
    const cached = resolverCache.get(canonical)
    if (cached) {
      records.push({ ...cached, cacheHit: true })
      continue
    }
    const matched = semver.maxSatisfying(VERSION_POOL, spec.range)
    const bumped = matched ? semver.inc(matched, 'patch') : null
    const coercedObj = semver.coerce(`v${spec.meta.limit}.1.0.9`)
    const coerced = coercedObj ? coercedObj.version : null
    const diffKind = matched && bumped ? semver.diff(matched, bumped) : null
    const rec: ResolutionRecord = {
      query: `${spec.scope}:${spec.tags.join('+')}`,
      matched,
      bumped,
      coerced,
      diffKind,
      cacheHit: false,
    }
    resolverCache.set(canonical, rec)
    records.push(rec)
  }

  const qsCheck =
    firstRebuilt === 'meta[limit]=5&meta[strict]=true&range=^1.2.3&scope=core&tags[0]=alpha&tags[1]=beta'

  return {
    semverOk: semverCheck.ok,
    lruOk: lruCheck.ok,
    qsOk: qsCheck,
    records,
    cacheSize: resolverCache.size,
    evictedCount: lruCheck.evictedCount,
    sortedSample: semverCheck.sortedSample,
    rebuiltQuery: firstRebuilt,
  }
}
