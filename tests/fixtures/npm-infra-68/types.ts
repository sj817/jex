export interface QuerySpec {
  readonly scope: string
  readonly range: string
  readonly tags: string[]
  readonly meta: {
    readonly strict: string
    readonly limit: string
  }
}

export interface ResolutionRecord {
  readonly query: string
  readonly matched: string | null
  readonly bumped: string | null
  readonly coerced: string | null
  readonly diffKind: string | null
  readonly cacheHit: boolean
}

export interface InfraSummary {
  readonly semverOk: boolean
  readonly lruOk: boolean
  readonly qsOk: boolean
  readonly records: ResolutionRecord[]
  readonly cacheSize: number
  readonly evictedCount: number
  readonly sortedSample: string
  readonly rebuiltQuery: string
}
