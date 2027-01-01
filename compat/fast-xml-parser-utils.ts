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

export type StrMap = Record<string, string>
export type Obj = Record<string, unknown>
export type Entry = readonly [string, unknown]
export type BOpt = XmlBuilderOptions
export type ExtMap = Map<string, string>
export type BlockRes = { children: Entry[]; text: string; hasCdata: boolean; pos: number }

export type NodeData = { tag: string; jPath: string; attrs: Obj | null } & Omit<BlockRes, 'pos'>
export type PCtx = {
  xml: string
  o: X2jOptions
  ext: ExtMap
  unpaired: readonly string[]
  stops: string[]
}

export const XML_ENT: StrMap = { amp: '&', lt: '<', gt: '>', quot: '"', apos: "'" }
export const EXTRA_ENT =
  'nbsp:\u00a0,copy:\u00a9,reg:\u00ae,euro:\u20ac,pound:\u00a3,yen:\u00a5,mdash:\u2014,ndash:\u2013'
export const HTML_ENT: StrMap = {
  ...XML_ENT,
  ...Object.fromEntries(EXTRA_ENT.split(',').map((p) => p.split(':'))),
}

export const ESC: StrMap = { '&': '&amp;', '>': '&gt;', '<': '&lt;', "'": '&apos;', '"': '&quot;' }
export const ENT_RE = /&(#x[0-9a-fA-F]+|#\d+|[A-Za-z0-9_]+);/g
export const ATTR_HEAD_RE = /^([^\s=/>]+)(?:\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s/>]*)))?/
export const HEX_RE = /^[+-]?0[xX][0-9a-fA-F]+$/
export const DEC_RE = /^[+-]?(?:\d+\.?\d*|\.\d+)(?:[eE][+-]?\d+)?$/

export const NAME_RE = /^[A-Za-z_:\u00C0-\u02FF][A-Za-z0-9_:\-.\u00B7\u00C0-\u02FF]*$/
export const isWs = (c: string) => c === ' ' || c === '\t' || c === '\n' || c === '\r'
export const skipWs = (s: string, k: number) => {
  while (k < s.length && isWs(s[k])) {
    k++
  }
  return k
}

export const escXml = (v: string, on: boolean) => (on ? v.replace(/[&><'"]/g, (c) => ESC[c]) : v)
export const entOn = (o: X2jOptions) =>
  typeof o.processEntities === 'boolean' ? o.processEntities : o.processEntities?.enabled !== false
export function ignoreAttr(opt: IgnoreAttrOpt, name: string, jPath: string): boolean {
  if (typeof opt === 'boolean') {
    return opt
  }
  if (typeof opt === 'function') {
    return opt(name, jPath)
  }
  return opt.some((x) => (typeof x === 'string' ? x === name : x.test(name)))
}
export function stripNs(name: string, on: boolean): string {
  if (!on) {
    return name
  }
  const i = name.indexOf(':')
  if (i < 0) {
    return name
  }
  return name.slice(0, i) === 'xmlns' ? '' : name.slice(i + 1)
}

export function decodeEnt(s: string, on: boolean, html: boolean, ext: ExtMap): string {
  if (!on || !s.includes('&')) {
    return s
  }
  const tbl = html ? HTML_ENT : XML_ENT
  return s.replace(ENT_RE, (full, body: string) => {
    if (html && body.startsWith('#')) {
      const hex = body[1] === 'x' || body[1] === 'X'
      const cp = Number.parseInt(body.slice(hex ? 2 : 1), hex ? 16 : 10)
      return cp >= 0 && cp <= 0x10ffff ? String.fromCodePoint(cp) : full
    }
    const ev = ext.get(body)
    if (ev !== undefined) {
      return ev
    }
    return Object.hasOwn(tbl, body) ? tbl[body] : full
  })
}

export function parsePrim(raw: string, on: boolean, num: NumOpts): unknown {
  if (!on) {
    return raw
  }
  if (raw === 'true' || raw === 'false') {
    return raw === 'true'
  }
  if (num.skipLike?.test(raw)) {
    return raw
  }
  if (HEX_RE.test(raw)) {
    if (num.hex === false) {
      return raw
    }
    const sign = raw.startsWith('-') ? -1 : 1
    return sign * Number.parseInt(raw.slice(raw[0] === '+' || raw[0] === '-' ? 3 : 2), 16)
  }
  if (!DEC_RE.test(raw)) {
    return raw
  }
  if (num.eNotation === false && /[eE]/.test(raw)) {
    return raw
  }
  if (num.leadingZeros === false && /^[+-]?0\d/.test(raw)) {
    return raw
  }

  const n = Number(raw)
  return Number.isFinite(n) ? n : raw
}

export function parseAttrs(raw: string, jPath: string, o: X2jOptions, ext: ExtMap): Obj | null {
  const ign = o.ignoreAttributes ?? true
  if (ign === true || !raw.trim()) {
    return null
  }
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
    if (rv === undefined && !o.allowBooleanAttributes) {
      continue
    }
    if (o.removeNSPrefix) {
      if (name === 'xmlns') {
        continue
      }
      name = stripNs(name, true)
      if (!name) {
        continue
      }
    }
    if (ignoreAttr(ign, name, jPath)) {
      continue
    }
    if (o.transformAttributeName) {
      name = o.transformAttributeName(name)
    }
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

export function addEntry(
  list: Entry[],
  k: string,
  v: unknown,
  pp: string,
  leaf: boolean,
  o: X2jOptions,
) {
  const idx = list.findIndex((e) => e[0] === k)
  if (idx >= 0) {
    const cur = list[idx][1]
    const nv = Array.isArray(cur) ? [...cur, v] : [cur, v]
    return list.map((e, i) => (i === idx ? ([k, nv] as Entry) : e))
  }
  const p = pp ? `${pp}.${k}` : k
  return [...list, [k, o.isArray?.(k, p, leaf, false) ? [v] : v] as Entry]
}

export function finalizeNode(d: NodeData, o: X2jOptions): unknown {
  const [hasAttrs, hasKids] = [d.attrs !== null, d.children.length > 0]
  const numOpts = { hex: true, leadingZeros: true, eNotation: true, ...o.numberParseOptions }
  let tv: unknown = d.text
  if (d.text && !d.hasCdata) {
    const p = o.tagValueProcessor?.(d.tag, d.text, d.jPath, hasAttrs, !hasKids) ?? d.text
    if (typeof p !== 'string' || p !== d.text) {
      tv = p
    } else if ((o.trimValues ?? true) || d.text.trim() === d.text) {
      tv = parsePrim(d.text, o.parseTagValue ?? true, numOpts)
    }
  }
  if (!hasKids && !hasAttrs) {
    if (!d.text) {
      return ''
    }
    return o.alwaysCreateTextNode ? { [o.textNodeName ?? '#text']: tv } : tv
  }
  let attrEnt: Entry[] = []
  if (d.attrs) {
    if (o.attributesGroupName) {
      attrEnt = [[o.attributesGroupName, d.attrs]]
    } else {
      attrEnt = Object.entries(d.attrs)
    }
  }
  const txtEnt: Entry[] = d.text ? [[o.textNodeName ?? '#text', tv]] : []
  return Object.fromEntries([...d.children, ...txtEnt, ...attrEnt])
}

export function findTagEnd(xml: string, start: number): number {
  let q = ''
  for (let i = start; i < xml.length; i++) {
    const c = xml[i]
    if (q) {
      q = c === q ? '' : q
    } else if (c === '"' || c === "'") {
      q = c
    } else if (c === '>') {
      return i
    }
  }
  return -1
}
