export type Segment = { type: "tag" | "deep-wildcard"; tag?: string; namespace?: string; attrName?: string; attrValue?: string; position?: string; positionValue?: number }
export type PathNode = { tag: string; position: number; counter: number; namespace?: string; values?: Record<string, unknown> }
type Level = { counts: Map<string, number>; total: number }
type KeptAttr = { depth: number; name: string; value: unknown }
export type MatcherSnapshot = { path: PathNode[]; siblingStacks: Level[]; keptAttrs: KeptAttr[] }

function parseSeg(part: string): Segment {
  let br: string | null = null
  let bare = part
  const bm = /^([^[]+)([[^]]*])(.*)$/.exec(part)
  if (bm) { bare = bm[1] + bm[3]; if (bm[2].length > 2) br = bm[2].slice(1, -1) }
  let ns: string | undefined
  let rest = bare
  const ni = bare.indexOf("::")
  if (ni >= 0) { ns = bare.slice(0, ni).trim(); rest = bare.slice(ni + 2).trim(); if (!ns) throw new Error("Invalid namespace: " + part) }
  let tag = rest
  let pos: string | null = null
  const ci = rest.lastIndexOf(":")
  if (ci >= 0) { const p = rest.slice(ci + 1).trim(); if (["first","last","odd","even"].includes(p) || /^nth(d+)$/.test(p)) { tag = rest.slice(0, ci).trim(); pos = p } }
  if (!tag) throw new Error("Invalid segment: " + part)
  const seg: Segment = { type: "tag", tag }
  if (ns) seg.namespace = ns
  if (br) { const eq = br.indexOf("="); if (eq >= 0) { seg.attrName = br.slice(0, eq).trim(); seg.attrValue = br.slice(eq + 1).trim() } else seg.attrName = br.trim() }
  if (pos) { const nm = /^nth((d+))$/.exec(pos); seg.position = nm ? "nth" : pos; if (nm) seg.positionValue = Number.parseInt(nm[1], 10) }
  return seg
}

export class Expression {
  pattern: string; separator: string; segments: Segment[] = []; data: unknown
  _hasDeepWildcard: boolean; _hasAttributeCondition: boolean; _hasPositionSelector: boolean
  constructor(pattern: string, options: { separator?: string } = {}, data?: unknown) {
    this.pattern = pattern; this.separator = options.separator || "."; this.data = data
    let cur = ""
    for (let i = 0; i < pattern.length; i++) {
      if (pattern[i] === this.separator) {
        if (cur.trim()) this.segments.push(parseSeg(cur.trim())); cur = ""
        if (pattern[i + 1] === this.separator) { this.segments.push({ type: "deep-wildcard" }); i++ }
      } else cur += pattern[i]
    }
    if (cur.trim()) this.segments.push(parseSeg(cur.trim()))
    this._hasDeepWildcard = this.segments.some((s) => s.type === "deep-wildcard")
    this._hasAttributeCondition = this.segments.some((s) => s.attrName !== undefined)
    this._hasPositionSelector = this.segments.some((s) => s.position !== undefined)
  }
  get length(): number { return this.segments.length }
  hasDeepWildcard(): boolean { return this._hasDeepWildcard }
  hasAttributeCondition(): boolean { return this._hasAttributeCondition }
  hasPositionSelector(): boolean { return this._hasPositionSelector }
  toString(): string { return this.pattern }
}

export class ExpressionSet {
  _byDepthAndTag = new Map<string, Expression[]>()
  _wildcardByDepth = new Map<number, Expression[]>()
  _deepByTerminalTag = new Map<string, Expression[]>()
  _deepWildcards: Expression[] = []
  _patterns = new Set<string>(); _sealed = false
  add(e: Expression): this {
    if (this._sealed) throw new TypeError("ExpressionSet is sealed.")
    if (this._patterns.has(e.pattern)) return this; this._patterns.add(e.pattern)
    const last = e.segments[e.segments.length - 1]
    if (e.hasDeepWildcard()) {
      if (last && last.type !== "deep-wildcard" && last.tag && last.tag !== "*") {
        const a = this._deepByTerminalTag.get(last.tag) ?? []; a.push(e); this._deepByTerminalTag.set(last.tag, a)
      } else this._deepWildcards.push(e)
    } else if (!last?.tag || last.tag === "*") {
      const a = this._wildcardByDepth.get(e.length) ?? []; a.push(e); this._wildcardByDepth.set(e.length, a)
    } else {
      const k = e.length + ":" + last.tag; const a = this._byDepthAndTag.get(k) ?? []; a.push(e); this._byDepthAndTag.set(k, a)
    }
    return this
  }
  addAll(es: readonly Expression[]): this { for (const e of es) this.add(e); return this }
  has(e: Expression): boolean { return this._patterns.has(e.pattern) }
  get size(): number { return this._patterns.size }
  seal(): this { this._sealed = true; return this }
  get isSealed(): boolean { return this._sealed }
  matchesAny(m: Matcher | MatcherView): boolean { return this.findMatch(m) !== null }
  findMatch(m: Matcher | MatcherView): Expression | null {
    const d = m.getDepth(); const t = m.getCurrentTag()
    for (const b of [this._byDepthAndTag.get(d + ":" + t), this._wildcardByDepth.get(d), t !== undefined ? this._deepByTerminalTag.get(t) : undefined, this._deepWildcards]) {
      if (!b) continue; for (const e of b) if (m.matches(e)) return e
    }
    return null
  }
}

function matchSeg(s: Segment, n: PathNode, cur: boolean): boolean {
  if (s.tag !== "*" && s.tag !== n.tag) return false
  if (s.namespace !== undefined && s.namespace !== "*" && s.namespace !== n.namespace) return false
  if (s.attrName !== undefined) {
    if (!cur || !n.values || !(s.attrName in n.values)) return false
    if (s.attrValue !== undefined && String(n.values[s.attrName]) !== String(s.attrValue)) return false
  }
  if (s.position !== undefined) {
    if (!cur) return false; const c = n.counter ?? 0
    if ((s.position === "first" && c !== 0) || (s.position === "odd" && c % 2 !== 1) || (s.position === "even" && c % 2 !== 0) || (s.position === "nth" && c !== s.positionValue)) return false
  }
  return true
}

export class MatcherView {
  _matcher: Matcher
  constructor(matcher: Matcher) { this._matcher = matcher }
  get separator(): string { return this._matcher.separator }
  getCurrentTag(): string | undefined { return this._matcher.getCurrentTag() }
  getCurrentNamespace(): string | undefined { return this._matcher.getCurrentNamespace() }
  getAttrValue(k: string): unknown { return this._matcher.getAttrValue(k) }
  hasAttr(k: string): boolean { return this._matcher.hasAttr(k) }
  getAnyParentAttr(k: string): unknown { return this._matcher.getAnyParentAttr(k) }
  hasAnyParentAttr(k: string): boolean { return this._matcher.hasAnyParentAttr(k) }
  getPosition(): number { return this._matcher.getPosition() }
  getCounter(): number { return this._matcher.getCounter() }
  getIndex(): number { return this._matcher.getIndex() }
  getDepth(): number { return this._matcher.getDepth() }
  toString(sep?: string, ns = true): string { return this._matcher.toString(sep, ns) }
  toArray(): string[] { return this._matcher.toArray() }
  matches(e: Expression): boolean { return this._matcher.matches(e) }
  matchesAny(es: ExpressionSet): boolean { return es.matchesAny(this._matcher) }
}

export class Matcher {
  separator: string; path: PathNode[] = []; siblingStacks: Level[] = []
  _pathStringCache: string | null = null; _keptAttrs: KeptAttr[] = []
  constructor(options: { separator?: string } = {}) { this.separator = options.separator || "." }
  push(tag: string, attrs: Record<string, unknown> | null = null, ns: string | null = null, opts: { keep?: readonly string[] } | null = null): void {
    this._pathStringCache = null
    if (this.path.length > 0) this.path[this.path.length - 1].values = undefined
    let lvl = this.siblingStacks[this.path.length]
    if (!lvl) { lvl = { counts: new Map<string, number>(), total: 0 }; this.siblingStacks[this.path.length] = lvl }
    const key = ns ? ns + ":" + tag : tag
    const counter = lvl.counts.get(key) || 0; const position = lvl.total
    lvl.counts.set(key, counter + 1); lvl.total++
    const node: PathNode = { tag, position, counter }
    if (ns !== null && ns !== undefined) node.namespace = ns
    if (attrs !== null && attrs !== undefined) node.values = attrs
    this.path.push(node)
    if (opts?.keep && opts.keep.length > 0 && attrs) {
      const depth = this.path.length
      for (const name of opts.keep) if (attrs[name] !== undefined) this._keptAttrs.push({ depth, name, value: attrs[name] })
    }
  }
  pop(): PathNode | undefined {
    if (this.path.length === 0) return undefined; this._pathStringCache = null
    const node = this.path.pop()
    if (this.siblingStacks.length > this.path.length + 1) this.siblingStacks.length = this.path.length + 1
    const pd = this.path.length + 1
    while (this._keptAttrs.length > 0 && this._keptAttrs[this._keptAttrs.length - 1].depth >= pd) this._keptAttrs.pop()
    return node
  }
  updateCurrent(attrs: Record<string, unknown> | null): void { if (this.path.length > 0 && attrs !== null && attrs !== undefined) this.path[this.path.length - 1].values = attrs }
  getCurrentTag(): string | undefined { return this.path[this.path.length - 1]?.tag }
  getCurrentNamespace(): string | undefined { return this.path[this.path.length - 1]?.namespace }
  getAttrValue(k: string): unknown { return this.path[this.path.length - 1]?.values?.[k] }
  hasAttr(k: string): boolean { const v = this.path[this.path.length - 1]?.values; return v !== undefined && k in v }
  getAnyParentAttr(k: string): unknown { for (let i = this._keptAttrs.length - 1; i >= 0; i--) if (this._keptAttrs[i].name === k) return this._keptAttrs[i].value; return undefined }
  hasAnyParentAttr(k: string): boolean { for (let i = this._keptAttrs.length - 1; i >= 0; i--) if (this._keptAttrs[i].name === k) return true; return false }
  getPosition(): number { return this.path.length === 0 ? -1 : (this.path[this.path.length - 1].position ?? 0) }
  getCounter(): number { return this.path.length === 0 ? -1 : (this.path[this.path.length - 1].counter ?? 0) }
  getIndex(): number { return this.getPosition() }
  getDepth(): number { return this.path.length }
  toString(sep?: string, ns = true): string {
    const s = sep || this.separator; const def = s === this.separator && ns
    if (def && this._pathStringCache !== null) return this._pathStringCache
    const out = this.path.map((n) => (ns && n.namespace ? n.namespace + ":" + n.tag : n.tag)).join(s)
    if (def) this._pathStringCache = out; return out
  }
  toArray(): string[] { return this.path.map((n) => n.tag) }
  reset(): void { this._pathStringCache = null; this.path = []; this.siblingStacks = []; this._keptAttrs = [] }
  matches(e: Expression): boolean {
    const segs = e.segments; if (segs.length === 0) return false
    if (!e.hasDeepWildcard()) {
      if (this.path.length !== segs.length) return false
      for (let i = 0; i < segs.length; i++) if (!matchSeg(segs[i], this.path[i], i === this.path.length - 1)) return false
      return true
    }
    let pi = this.path.length - 1; let si = segs.length - 1
    while (si >= 0 && pi >= 0) {
      if (segs[si].type === "deep-wildcard") {
        if (--si < 0) return true; let ok = false
        for (let i = pi; i >= 0; i--) if (matchSeg(segs[si], this.path[i], i === this.path.length - 1)) { pi = i - 1; si--; ok = true; break }
        if (!ok) return false
      } else { if (!matchSeg(segs[si], this.path[pi], pi === this.path.length - 1)) return false; pi--; si-- }
    }
    return si < 0
  }
  matchesAny(es: ExpressionSet): boolean { return es.matchesAny(this) }
  snapshot(): MatcherSnapshot { return { path: this.path.map((n) => ({ ...n })), siblingStacks: this.siblingStacks.map((l) => (l ? { counts: new Map(l.counts), total: l.total } : l)), keptAttrs: this._keptAttrs.map((e) => ({ ...e })) } }
  restore(s: MatcherSnapshot): void { this._pathStringCache = null; this.path = s.path.map((n) => ({ ...n })); this.siblingStacks = s.siblingStacks.map((l) => (l ? { counts: new Map(l.counts), total: l.total } : l)); this._keptAttrs = (s.keptAttrs || []).map((e) => ({ ...e })) }
  readOnly(): MatcherView { return new MatcherView(this) }
}
export default { Expression, Matcher, MatcherView, ExpressionSet }
