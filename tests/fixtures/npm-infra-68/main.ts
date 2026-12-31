import { runInfraPipeline } from './registry.ts'

const summary = runInfraPipeline()
console.log('flags', summary.semverOk, summary.lruOk, summary.qsOk)
console.log('sort', summary.sortedSample)
console.log('rebuilt', summary.rebuiltQuery)
console.log('cache', summary.cacheSize, summary.evictedCount)
for (const rec of summary.records) {
  console.log(
    'rec',
    rec.query,
    rec.matched,
    rec.bumped,
    rec.coerced,
    rec.diffKind,
    rec.cacheHit,
  )
}
const allOk = summary.semverOk && summary.lruOk && summary.qsOk && summary.records.length === 3
console.log('summary', allOk)
