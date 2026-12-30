export type IgnoreAttrOpt =
  boolean | readonly (string | RegExp)[] | ((name: string, jPath: string) => boolean)
export type NumOpts = {
  hex?: boolean
  leadingZeros?: boolean
  eNotation?: boolean
  skipLike?: RegExp
}
export type ValidationOptions = {
  allowBooleanAttributes?: boolean
  unpairedTags?: readonly string[]
}
export type ValidationError = { err: { code: string; msg: string; line: number; col?: number } }
interface CommonOpts {
  attributeNamePrefix?: string
  attributesGroupName?: false | string
  textNodeName?: string
  ignoreAttributes?: IgnoreAttrOpt
  cdataPropName?: false | string
  commentPropName?: false | string
  unpairedTags?: readonly string[]
}

export interface X2jOptions extends CommonOpts {
  removeNSPrefix?: boolean
  allowBooleanAttributes?: boolean
  parseTagValue?: boolean
  parseAttributeValue?: boolean
  trimValues?: boolean
  alwaysCreateTextNode?: boolean
  isArray?: (tagName: string, jPath: string, isLeafNode: boolean, isAttribute: boolean) => boolean
  processEntities?: boolean | { enabled?: boolean }
  htmlEntities?: boolean
  ignoreDeclaration?: boolean
  ignorePiTags?: boolean
  transformTagName?: ((tagName: string) => string) | false
  transformAttributeName?: ((attrName: string) => string) | false
  tagValueProcessor?: (t: string, v: string, p: string, hasA: boolean, leaf: boolean) => unknown
  attributeValueProcessor?: (attr: string, val: string, jPath: string) => unknown
  stopNodes?: readonly string[]
  maxNestedTags?: number
  numberParseOptions?: NumOpts
}

export interface XmlBuilderOptions extends CommonOpts {
  format?: boolean
  indentBy?: string
  arrayNodeName?: string
  suppressEmptyNode?: boolean
  suppressBooleanAttributes?: boolean
  processEntities?: boolean
  tagValueProcessor?: (name: string, value: unknown) => unknown
  attributeValueProcessor?: (name: string, value: unknown) => unknown
}

type StrMap = Record<string, string>
type Obj = Record<string, unknown>
type Entry = readonly [string, unknown]
type BOpt = XmlBuilderOptions
type ExtMap = Map<string, string>
type BlockRes = { children: Entry[]; text: string; hasCdata: boolean; pos: number }
type NodeData = { tag: string; jPath: string; attrs: Obj | null } & Omit<BlockRes, 'pos'>
type PCtx = {
  xml: string
  o: X2jOptions
  ext: ExtMap
  unpaired: readonly string[]
  stops: string[]
}
const XML_ENT: StrMap = { amp: '&', lt: '<', gt: '>', quot: '"', apos: "'" }
const EXTRA_ENT =
  'nbsp:\u00a0,copy:\u00a9,reg:\u00ae,euro:\u20ac,pound:\u00a3,yen:\u00a5,mdash:\u2014,ndash:\u2013'
const HTML_ENT: StrMap = {
  ...XML_ENT,
  ...Object.fromEntries(EXTRA_ENT.split(',').map((p) => p.split(':'))),
}
const ESC: StrMap = { '&': '&amp;', '>': '&gt;', '<': '&lt;', "'": '&apos;', '"': '&quot;' }
const ENT_RE = /&(#x[0-9a-fA-F]+|#\d+|[A-Za-z0-9_]+);/g
const ATTR_HEAD_RE = /^([^\s=/>]+)(?:\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s/>]*)))?/
const HEX_RE = /^[+-]?0[xX][0-9a-fA-F]+$/
const DEC_RE = /^[+-]?(?:\d+\.?\d*|\.\d+)(?:[eE][+-]?\d+)?$/
const NAME_RE = /^[A-Za-z_:\u00C0-\u02FF][A-Za-z0-9_:\-.\u00B7\u00C0-\u02FF]*$/
const isWs = (c: string) => c === ' ' || c === '\t' || c === '\n' || c === '\r'
const skipWs = (s: string, k: number) => {
  while (k < s.length && isWs(s[k])) k++
  return k
}
const escXml = (v: string, on: boolean) => (on ? v.replace(/[&><'"]/g, (c) => ESC[c]) : v)
const entOn = (o: X2jOptions) =>
  typeof o.processEntities === 'boolean' ? o.processEntities : o.processEntities?.enabled !== false
const ignoreAttr = (opt: IgnoreAttrOpt, name: string, jPath: string): boolean =>
  typeof opt === 'boolean'
    ? opt
    : typeof opt === 'function'
      ? opt(name, jPath)
      : opt.some((x) => (typeof x === 'string' ? x === name : x.test(name)))
function stripNs(name: string, on: boolean): string {
  if (!on) return name
  const i = name.indexOf(':')
  return i < 0 ? name : name.slice(0, i) === 'xmlns' ? '' : name.slice(i + 1)
}
function decodeEnt(s: string, on: boolean, html: boolean, ext: ExtMap): string {
  if (!on || !s.includes('&')) return s
  const tbl = html ? HTML_ENT : XML_ENT
  return s.replace(ENT_RE, (full, body: string) => {
    if (html && body.startsWith('#')) {
      const hex = body[1] === 'x' || body[1] === 'X'
      const cp = Number.parseInt(body.slice(hex ? 2 : 1), hex ? 16 : 10)
      return cp >= 0 && cp <= 0x10ffff ? String.fromCodePoint(cp) : full
    }
    const ev = ext.get(body)
    return ev !== undefined ? ev : Object.hasOwn(tbl, body) ? tbl[body] : full
  })
}
function parsePrim(raw: string, on: boolean, num: NumOpts): unknown {
  if (!on) return raw
  if (raw === 'true' || raw === 'false') return raw === 'true'
  if (num.skipLike?.test(raw)) return raw
  if (HEX_RE.test(raw)) {
    if (num.hex === false) return raw
    const sign = raw.startsWith('-') ? -1 : 1
    return sign * Number.parseInt(raw.slice(raw[0] === '+' || raw[0] === '-' ? 3 : 2), 16)
  }
  if (!DEC_RE.test(raw)) return raw
  if (num.eNotation === false && /[eE]/.test(raw)) return raw
  if (num.leadingZeros === false && /^[+-]?0\d/.test(raw)) return raw
  const n = Number(raw)
  return Number.isFinite(n) ? n : raw
}

function parseAttrs(raw: string, jPath: string, o: X2jOptions, ext: ExtMap): Obj | null {
  const ign = o.ignoreAttributes ?? true
  if (ign === true || !raw.trim()) return null
  const numOpts = { hex: true, leadingZeros: true, eNotation: true, ...o.numberParseOptions }
  let entries: Entry[] = []
  for (let i = skipWs(raw, 0); i < raw.length; i = skipWs(raw, i)) {
    const m = ATTR_HEAD_RE.exec(raw.slice(i))
    if (!m) {
      i++
      continue
    }
    i += m[0].length
    let name = m[1]
    const rv = m[2] ?? m[3] ?? m[4]
    if (rv === undefined && !o.allowBooleanAttributes) continue
    if (o.removeNSPrefix && (name === 'xmlns' || !(name = stripNs(name, true)))) continue
    if (ignoreAttr(ign, name, jPath)) continue
    if (o.transformAttributeName) name = o.transformAttributeName(name)
    let val: unknown = true
    if (rv !== undefined) {
      const dec = decodeEnt(rv, entOn(o), Boolean(o.htmlEntities), ext)
      const str = (o.trimValues ?? true) ? dec.trim() : dec
      const p = o.attributeValueProcessor?.(name, str, jPath) ?? str
      val =
        typeof p === 'string' && p === str
          ? parsePrim(str, Boolean(o.parseAttributeValue), numOpts)
          : p
    }
    entries = [...entries, [(o.attributeNamePrefix ?? '@_') + name, val]]
  }
  return entries.length > 0 ? Object.fromEntries(entries) : null
}
function addEntry(list: Entry[], k: string, v: unknown, pp: string, leaf: boolean, o: X2jOptions) {
  const idx = list.findIndex((e) => e[0] === k)
  if (idx >= 0) {
    const cur = list[idx][1]
    const nv = Array.isArray(cur) ? [...cur, v] : [cur, v]
    return list.map((e, i) => (i === idx ? ([k, nv] as Entry) : e))
  }
  const p = pp ? `${pp}.${k}` : k
  return [...list, [k, o.isArray?.(k, p, leaf, false) ? [v] : v] as Entry]
}
function finalizeNode(d: NodeData, o: X2jOptions): unknown {
  const [hasAttrs, hasKids] = [d.attrs !== null, d.children.length > 0]
  const numOpts = { hex: true, leadingZeros: true, eNotation: true, ...o.numberParseOptions }
  let tv: unknown = d.text
  if (d.text && !d.hasCdata) {
    const p = o.tagValueProcessor?.(d.tag, d.text, d.jPath, hasAttrs, !hasKids) ?? d.text
    if (typeof p !== 'string' || p !== d.text) tv = p
    else if ((o.trimValues ?? true) || d.text.trim() === d.text) {
      tv = parsePrim(d.text, o.parseTagValue ?? true, numOpts)
    }
  }
  if (!hasKids && !hasAttrs) {
    return !d.text ? '' : o.alwaysCreateTextNode ? { [o.textNodeName ?? '#text']: tv } : tv
  }
  const attrEnt: Entry[] = !d.attrs
    ? []
    : o.attributesGroupName
      ? [[o.attributesGroupName, d.attrs]]
      : Object.entries(d.attrs)
  const txtEnt: Entry[] = d.text ? [[o.textNodeName ?? '#text', tv]] : []
  return Object.fromEntries([...d.children, ...txtEnt, ...attrEnt])
}
function findTagEnd(xml: string, start: number): number {
  let q = ''
  for (let i = start; i < xml.length; i++) {
    const c = xml[i]
    if (q) q = c === q ? '' : q
    else if (c === '"' || c === "'") q = c
    else if (c === '>') return i
  }
  return -1
}
function parseSpecial(lt: number, jPath: string, st: BlockRes, c: PCtx): BlockRes {
  const { xml, o, ext } = c
  const sliceTo = (tok: string, off: number) => {
    const end = xml.indexOf(tok, lt + off)
    return [
      xml.slice(lt + off, end >= 0 ? end : xml.length),
      end >= 0 ? end + tok.length : xml.length,
    ] as const
  }
  if (xml.startsWith('<!--', lt)) {
    const [body, pos] = sliceTo('-->', 4)
    const ch = o.commentPropName
      ? addEntry(st.children, o.commentPropName, body, jPath, true, o)
      : st.children
    return { ...st, children: ch, pos }
  }
  if (xml.startsWith('<![CDATA[', lt)) {
    const [body, pos] = sliceTo(']]>', 9)
    if (o.cdataPropName)
      return { ...st, children: addEntry(st.children, o.cdataPropName, body, jPath, true, o), pos }
    return { ...st, text: st.text + body, hasCdata: true, pos }
  }
  if (xml.startsWith('<?', lt)) {
    const [raw, pos] = sliceTo('?>', 2)
    const m = /^([^\s]+)([\s\S]*)$/.exec(raw.trim())
    const tgt = m ? m[1] : ''
    let { children } = st
    if (tgt && !(tgt === 'xml' ? o.ignoreDeclaration : o.ignorePiTags)) {
      const k = `?${tgt}`
      const p = jPath ? `${jPath}.${k}` : k
      children = addEntry(children, k, parseAttrs(m ? m[2] : '', p, o, ext) ?? '', jPath, true, o)
    }
    return { ...st, children, pos }
  }
  const gt = findTagEnd(xml, lt + 2)
  return { ...st, pos: gt >= 0 ? gt + 1 : xml.length }
}
function parseBlock(
  pos0: number,
  closeTag: string,
  jPath: string,
  depth: number,
  c: PCtx,
): BlockRes {
  const { xml, o, ext, unpaired, stops } = c
  const [ent, trim] = [entOn(o), o.trimValues ?? true]
  let children: Entry[] = []
  let [text, hasCdata, pos] = ['', false, pos0]
  while (pos < xml.length) {
    const lt = xml.indexOf('<', pos)
    const txt = lt < 0 ? xml.slice(pos) : xml.slice(pos, lt)
    if (depth > 0 && txt) {
      const seg = trim ? txt.trim() : txt
      if (seg) text += decodeEnt(seg, ent, Boolean(o.htmlEntities), ext)
    }
    if (lt < 0) return { children, text, hasCdata, pos: xml.length }
    const nx = xml[lt + 1]
    if (nx === '!' || nx === '?') {
      const sp = parseSpecial(lt, jPath, { children, text, hasCdata, pos }, c)
      ;[children, text, hasCdata, pos] = [sp.children, sp.text, sp.hasCdata, sp.pos]
      continue
    }
    const gt = findTagEnd(xml, lt + 1)
    if (gt < 0) return { children, text, hasCdata, pos: xml.length }
    const inside = xml.slice(lt + 1, gt)
    if (nx === '/') {
      const cl = inside.slice(1).trim()
      if (depth > 0)
        return { children, text, hasCdata, pos: cl === closeTag || !closeTag ? gt + 1 : lt }
      pos = gt + 1
      continue
    }
    const selfClose = inside.endsWith('/')
    const m = /^([^\s]+)([\s\S]*)$/.exec(selfClose ? inside.slice(0, -1) : inside)
    const rawTag = m ? m[1] : inside
    const sTag = stripNs(rawTag, Boolean(o.removeNSPrefix))
    const tag = o.transformTagName ? o.transformTagName(sTag) : sTag
    const cp = jPath ? `${jPath}.${tag}` : tag
    const attrs = parseAttrs(m ? m[2] : '', cp, o, ext)
    if (selfClose || unpaired.includes(rawTag)) {
      const v = finalizeNode({ tag, jPath: cp, attrs, children: [], text: '', hasCdata: false }, o)
      children = addEntry(children, tag, v, jPath, attrs === null, o)
      pos = gt + 1
    } else if (stops.includes(cp) || stops.includes(`..${tag}`)) {
      const tok = `</${rawTag}>`
      const end = xml.indexOf(tok, gt + 1)
      const inner = xml.slice(gt + 1, end >= 0 ? end : xml.length)
      const nd = {
        tag,
        jPath: cp,
        attrs,
        children: [],
        text: trim ? inner.trim() : inner,
        hasCdata: true,
      }
      children = addEntry(children, tag, finalizeNode(nd, o), jPath, attrs === null, o)
      pos = end >= 0 ? end + tok.length : xml.length
    } else {
      if (depth + 1 > (o.maxNestedTags ?? 100)) throw new Error('Maximum nested tags exceeded')
      const sub = parseBlock(gt + 1, rawTag, cp, depth + 1, c)
      const v = finalizeNode({ tag, jPath: cp, attrs, ...sub }, o)
      children = addEntry(children, tag, v, jPath, sub.children.length === 0 && attrs === null, o)
      pos = sub.pos
    }
  }
  return { children, text, hasCdata, pos }
}
function buildAttrs(obj: Obj, jPath: string, o: XmlBuilderOptions): string {
  const ign = o.ignoreAttributes ?? true
  if (ign === true) return ''
  const pfx = o.attributeNamePrefix ?? '@_'
  const grp = o.attributesGroupName ? obj[o.attributesGroupName] : null
  const src = grp && typeof grp === 'object' ? (grp as Obj) : obj
  let out = ''
  for (const key of Object.keys(src)) {
    const val = src[key]
    if (!key.startsWith(pfx) || val == null || typeof val === 'object') continue
    const name = key.slice(pfx.length)
    if (ignoreAttr(ign, name, jPath)) continue
    if (val === true && (o.suppressBooleanAttributes ?? true)) out += ` ${name}`
    else {
      const s = String(o.attributeValueProcessor?.(name, val) ?? val)
      out += ` ${name}="${escXml(s, o.processEntities ?? true)}"`
    }
  }
  return out
}
function renderTag(key: string, val: unknown, lvl: number, jPath: string, o: BOpt): string {
  const ind = o.format ? (o.indentBy ?? '  ').repeat(lvl) : ''
  const nl = o.format ? '\n' : ''
  const ent = o.processEntities ?? true
  const pfx = o.attributeNamePrefix ?? '@_'
  const emptyEnd = o.suppressEmptyNode ? '/>' : `></${key}>`
  if (val === undefined) return ''
  if (key === o.commentPropName) return `${ind}<!--${String(val)}-->${nl}`
  if (key === o.cdataPropName) return `${ind}<![CDATA[${String(val)}]]>${nl}`
  if (key.startsWith('?')) {
    const ok = val && typeof val === 'object' && !Array.isArray(val)
    return `${ind}<${key}${ok ? buildAttrs(val as Obj, jPath, o) : ''}?>${nl}`
  }
  if (val === null) return `${ind}<${key}/>${nl}`
  if (Array.isArray(val)) return val.map((it) => renderTag(key, it, lvl, jPath, o)).join('')
  if (typeof val !== 'object' || val instanceof Date) {
    const s = val instanceof Date ? val.toISOString() : String(val)
    const p = String(o.tagValueProcessor?.(key, s) ?? s)
    return p ? `${ind}<${key}>${escXml(p, ent)}</${key}>${nl}` : `${ind}<${key}${emptyEnd}${nl}`
  }
  const rec = val as Obj
  const attrs = buildAttrs(rec, jPath, o)
  const hasIgn = (o.ignoreAttributes ?? true) !== true
  let [inner, text, hasKids] = ['', '', false]
  for (const ck of Object.keys(rec)) {
    const cv = rec[ck]
    if (o.attributesGroupName && ck === o.attributesGroupName) continue
    if (hasIgn && ck.startsWith(pfx) && (cv == null || typeof cv !== 'object')) continue
    if (ck === (o.textNodeName ?? '#text')) {
      if (cv != null) text += escXml(String(o.tagValueProcessor?.(ck, cv) ?? cv), ent)
      continue
    }
    inner += renderTag(ck, cv, lvl + 1, jPath ? `${jPath}.${ck}` : ck, o)
    hasKids = true
  }
  if (!hasKids && !text) return `${ind}<${key}${attrs}${emptyEnd}${nl}`
  if (!hasKids) return `${ind}<${key}${attrs}>${text}</${key}>${nl}`
  const txt = text ? `${o.format ? (o.indentBy ?? '  ').repeat(lvl + 1) : ''}${text}${nl}` : ''
  return `${ind}<${key}${attrs}>${nl}${txt}${inner}${ind}</${key}>${nl}`
}

function lineCol(xml: string, idx: number): { line: number; col: number } {
  let [line, col] = [1, 1]
  for (let i = 0; i < idx && i < xml.length; i++)
    [line, col] = xml[i] === '\n' ? [line + 1, 1] : [line, col + 1]
  return { line, col }
}
const mkErr = (xml: string, pos: number, code: string, msg: string): ValidationError => ({
  err: { code, msg, ...lineCol(xml, pos) },
})
function validAttrs(xml: string, s: string, base: number, allowBool: boolean) {
  const err = (pos: number, msg: string) => mkErr(xml, base + pos, 'InvalidAttr', msg)
  let seen: string[] = []
  for (let i = skipWs(s, 0); i < s.length; i = skipWs(s, i)) {
    const st = i
    while (i < s.length && !isWs(s[i]) && s[i] !== '=') i++
    const name = s.slice(st, i)
    if (!NAME_RE.test(name)) return err(st, `Attribute '${name}' is an invalid name.`)
    if (seen.includes(name)) return err(st, `Attribute '${name}' is repeated.`)
    seen = [...seen, name]
    i = skipWs(s, i)
    if (s[i] !== '=') {
      if (!allowBool) return err(st, `boolean attribute '${name}' is not allowed.`)
      continue
    }
    i = skipWs(s, i + 1)
    const q = s[i]
    if (q !== '"' && q !== "'") return err(i, `Attribute '${name}' value must be quoted.`)
    const end = s.indexOf(q, i + 1)
    if (end < 0) return err(i, `Attribute '${name}' has open quote.`)
    i = end + 1
    if (i < s.length && !isWs(s[i]))
      return err(i, `Attribute '${name}' missing whitespace after quote.`)
  }
  return true as const
}
function skipSpec(xml: string, i: number): number | ValidationError {
  const c =
    xml[i + 1] === '?'
      ? '?>'
      : xml.startsWith('<!--', i)
        ? '-->'
        : xml.startsWith('<![CDATA[', i)
          ? ']]>'
          : ''
  if (c) {
    const end = xml.indexOf(c, i + (c === '?>' ? 2 : c === '-->' ? 4 : 9))
    return end >= 0 ? end + c.length : mkErr(xml, i, 'InvalidTag', 'Unclosed special tag.')
  }
  const gt = findTagEnd(xml, i + 2)
  return gt >= 0 ? gt + 1 : mkErr(xml, i, 'InvalidTag', 'Unclosed declaration.')
}
function validateXml(xmlInput: string, options?: ValidationOptions): true | ValidationError {
  const xml = xmlInput.startsWith('\uFEFF') ? xmlInput.slice(1) : xmlInput
  const allowBool = Boolean(options?.allowBooleanAttributes)
  const unpaired = options?.unpairedTags ?? []
  const err = (pos: number, code: string, msg: string) => mkErr(xml, pos, code, msg)
  let stack: { name: string; pos: number }[] = []
  let [found, closedRoot] = [false, false]
  for (let i = 0; i < xml.length; ) {
    if (xml[i] !== '<') {
      if (stack.length === 0 && !isWs(xml[i]))
        return err(i, 'InvalidChar', `char '${xml[i]}' is not expected.`)
      i++
      continue
    }
    if (xml[i + 1] === '?' || xml[i + 1] === '!') {
      const nx = skipSpec(xml, i)
      if (typeof nx !== 'number') return nx
      i = nx
      continue
    }
    const [tagStart, closing] = [i, xml[i + 1] === '/']
    let cur = closing ? i + 2 : i + 1
    const ns = cur
    while (cur < xml.length && !isWs(xml[cur]) && xml[cur] !== '>' && xml[cur] !== '/') cur++
    const tag = xml.slice(ns, cur)
    if (!tag || !NAME_RE.test(tag)) {
      const m = tag ? `Tag '${tag}' is an invalid name.` : "Invalid space after '<'."
      return err(cur, 'InvalidTag', m)
    }
    const gt = findTagEnd(xml, cur)
    if (gt < 0) return err(tagStart, 'InvalidTag', `Tag '${tag}' is not closed.`)
    const rawAttr = xml.slice(cur, gt)
    const selfClose = !closing && rawAttr.endsWith('/')
    const attrPart = selfClose ? rawAttr.slice(0, -1) : rawAttr
    if (closing) {
      if (attrPart.trim())
        return err(
          tagStart,
          'InvalidTag',
          `Closing tag '${tag}' can't have attributes or invalid starting.`,
        )
      if (!stack.length)
        return err(tagStart, 'InvalidTag', `Closing tag '${tag}' has not been opened.`)
      const open = stack[stack.length - 1]
      stack = stack.slice(0, -1)
      if (open.name !== tag) {
        const op = lineCol(xml, open.pos)
        const m = `Expected closing tag '${open.name}' (opened in line ${op.line}, col ${op.col}) instead of closing tag '${tag}'.`
        return err(tagStart, 'InvalidTag', m)
      }
      if (!stack.length) closedRoot = true
    } else {
      if (closedRoot) return err(tagStart, 'InvalidXml', 'Multiple possible root nodes found.')
      const chk = validAttrs(xml, attrPart, cur, allowBool)
      if (chk !== true) return chk
      found = true
      if (selfClose || unpaired.includes(tag)) {
        if (!stack.length) closedRoot = true
      } else stack = [...stack, { name: tag, pos: tagStart }]
    }
    i = gt + 1
  }
  if (!found) return { err: { code: 'InvalidXml', msg: 'Start tag expected.', line: 1 } }
  const open = stack[stack.length - 1]
  return open ? err(open.pos, 'InvalidTag', `Unclosed tag '${open.name}'.`) : true
}
export class XMLParser {
  private readonly opts: X2jOptions
  private readonly ext: ExtMap
  constructor(options?: X2jOptions) {
    this.opts = options ? { ...options } : {}
    this.ext = new Map()
  }
  addEntity(key: string, value: string): void {
    if (value.includes('&')) throw new Error("Entity value can't have '&'")
    if (key.includes('&') || key.includes(';')) throw new Error('Invalid entity key')
    this.ext.set(key, value)
  }
  parse(xmlData: string | Uint8Array, validationOption?: ValidationOptions | boolean): unknown {
    const xml =
      typeof xmlData === 'string'
        ? xmlData
        : xmlData instanceof Uint8Array
          ? new TextDecoder('utf-8').decode(xmlData)
          : null
    if (xml === null) throw new Error('XML data is accepted in String or Bytes[] form.')
    if (validationOption) {
      const c = validateXml(xml, validationOption === true ? undefined : validationOption)
      if (c !== true) throw new Error(`${c.err.msg}:${c.err.line}:${c.err.col ?? 1}`)
    }
    const clean = xml.startsWith('\uFEFF') ? xml.slice(1) : xml
    const stops = (this.opts.stopNodes ?? []).map((s) =>
      s.startsWith('*.') ? `..${s.slice(2)}` : s,
    )
    const ctx: PCtx = {
      xml: clean,
      o: this.opts,
      ext: this.ext,
      unpaired: this.opts.unpairedTags ?? [],
      stops,
    }
    return Object.fromEntries(parseBlock(0, '', '', 0, ctx).children)
  }
}
export class XMLBuilder {
  private readonly opts: XmlBuilderOptions
  constructor(options?: XmlBuilderOptions) {
    this.opts = options ? { ...options } : {}
  }
  build(jObj: unknown): string {
    if (jObj == null) return ''
    if (typeof jObj !== 'object') return escXml(String(jObj), this.opts.processEntities ?? true)
    const root = Array.isArray(jObj)
      ? { [this.opts.arrayNodeName ?? 'array']: jObj }
      : (jObj as Obj)
    return Object.keys(root)
      .map((k) => renderTag(k, root[k], 0, k, this.opts))
      .join('')
  }
}
export const XMLValidator = { validate: validateXml }
export default { XMLParser, XMLBuilder, XMLValidator }
