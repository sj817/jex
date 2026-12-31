import type { Matcher, MatcherView } from './path-expression-matcher.ts'

export type Segment = {
  type: 'tag' | 'deep-wildcard'
  tag?: string
  namespace?: string
  attrName?: string
  attrValue?: string
  position?: string
  positionValue?: number
}

export type PathNode = {
  tag: string
  position: number
  counter: number
  namespace?: string
  values?: Record<string, unknown>
}

export type Level = { counts: Map<string, number>; total: number }

export type KeptAttr = { depth: number; name: string; value: unknown }

export type MatcherSnapshot = { path: PathNode[]; siblingStacks: Level[]; keptAttrs: KeptAttr[] }

function parseSeg(part: string): Segment {
  let br: string | null = null

  let bare = part

  const bm = /^([^[]+)([[^]]*])(.*)$/.exec(part)
  if (bm) {
    bare = bm[1] + bm[3]
    if (bm[2].length > 2) {
      br = bm[2].slice(1, -1)
    }
  }

  let ns: string | undefined
  let rest = bare

  const ni = bare.indexOf('::')
  if (ni >= 0) {
    ns = bare.slice(0, ni).trim()
    rest = bare.slice(ni + 2).trim()
    if (!ns) {
      throw new Error(`Invalid namespace: ${part}`)
    }
  }

  let tag = rest

  let pos: string | null = null

  const ci = rest.lastIndexOf(':')
  if (ci >= 0) {
    const p = rest.slice(ci + 1).trim()
    if (['first', 'last', 'odd', 'even'].includes(p) || /^nth(d+)$/.test(p)) {
      tag = rest.slice(0, ci).trim()
      pos = p
    }
  }
  if (!tag) {
    throw new Error(`Invalid segment: ${part}`)
  }
  const seg: Segment = { type: 'tag', tag }
  if (ns) {
    seg.namespace = ns
  }
  if (br) {
    const eq = br.indexOf('=')
    if (eq >= 0) {
      seg.attrName = br.slice(0, eq).trim()
      seg.attrValue = br.slice(eq + 1).trim()
    } else {
      seg.attrName = br.trim()
    }
  }
  if (pos) {
    const nm = /^nth((d+))$/.exec(pos)
    seg.position = nm ? 'nth' : pos
    if (nm) {
      seg.positionValue = Number.parseInt(nm[1], 10)
    }
  }
  return seg
}

export class Expression {
  pattern: string
  separator: string
  segments: Segment[] = []
  data: unknown
  _hasDeepWildcard: boolean
  _hasAttributeCondition: boolean
  _hasPositionSelector: boolean
  constructor(pattern: string, options: { separator?: string } = {}, data?: unknown) {
    this.pattern = pattern
    this.separator = options.separator || '.'
    this.data = data
    let cur = ''
    for (let i = 0; i < pattern.length; i++) {
      if (pattern[i] === this.separator) {
        if (cur.trim()) {
          this.segments.push(parseSeg(cur.trim()))
        }
        cur = ''
        if (pattern[i + 1] === this.separator) {
          this.segments.push({ type: 'deep-wildcard' })
          i++
        }
      } else {
        cur += pattern[i]
      }
    }
    if (cur.trim()) {
      this.segments.push(parseSeg(cur.trim()))
    }
    this._hasDeepWildcard = this.segments.some((s) => s.type === 'deep-wildcard')
    this._hasAttributeCondition = this.segments.some((s) => s.attrName !== undefined)
    this._hasPositionSelector = this.segments.some((s) => s.position !== undefined)
  }
  get length(): number {
    return this.segments.length
  }
  hasDeepWildcard(): boolean {
    return this._hasDeepWildcard
  }
  hasAttributeCondition(): boolean {
    return this._hasAttributeCondition
  }
  hasPositionSelector(): boolean {
    return this._hasPositionSelector
  }
  toString(): string {
    return this.pattern
  }
}

export class ExpressionSet {
  _byDepthAndTag = new Map<string, Expression[]>()
  _wildcardByDepth = new Map<number, Expression[]>()
  _deepByTerminalTag = new Map<string, Expression[]>()
  _deepWildcards: Expression[] = []
  _patterns = new Set<string>()
  _sealed = false
  add(e: Expression): this {
    if (this._sealed) {
      throw new TypeError('ExpressionSet is sealed.')
    }
    if (this._patterns.has(e.pattern)) {
      return this
    }
    this._patterns.add(e.pattern)
    const last = e.segments[e.segments.length - 1]
    if (e.hasDeepWildcard()) {
      if (last && last.type !== 'deep-wildcard' && last.tag && last.tag !== '*') {
        const a = this._deepByTerminalTag.get(last.tag) ?? []
        a.push(e)
        this._deepByTerminalTag.set(last.tag, a)
      } else {
        this._deepWildcards.push(e)
      }
    } else if (!last?.tag || last.tag === '*') {
      const a = this._wildcardByDepth.get(e.length) ?? []
      a.push(e)
      this._wildcardByDepth.set(e.length, a)
    } else {
      const k = `${e.length}:${last.tag}`
      const a = this._byDepthAndTag.get(k) ?? []
      a.push(e)
      this._byDepthAndTag.set(k, a)
    }
    return this
  }
  addAll(es: readonly Expression[]): this {
    for (const e of es) {
      this.add(e)
    }
    return this
  }
  has(e: Expression): boolean {
    return this._patterns.has(e.pattern)
  }
  get size(): number {
    return this._patterns.size
  }
  seal(): this {
    this._sealed = true
    return this
  }
  get isSealed(): boolean {
    return this._sealed
  }
  matchesAny(m: Matcher | MatcherView): boolean {
    return this.findMatch(m) !== null
  }
  findMatch(m: Matcher | MatcherView): Expression | null {
    const d = m.getDepth()
    const t = m.getCurrentTag()
    for (const b of [
      this._byDepthAndTag.get(`${d}:${t}`),
      this._wildcardByDepth.get(d),
      t !== undefined ? this._deepByTerminalTag.get(t) : undefined,
      this._deepWildcards,
    ]) {
      if (!b) {
        continue
      }
      for (const e of b) {
        if (m.matches(e)) {
          return e
        }
      }
    }
    return null
  }
}
