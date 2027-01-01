import {
  addEntry,
  type BlockRes,
  type BOpt,
  decodeEnt,
  type Entry,
  type ExtMap,
  entOn,
  escXml,
  finalizeNode,
  findTagEnd,
  ignoreAttr,
  type Obj,
  type PCtx,
  parseAttrs,
  stripNs,
  type ValidationOptions,
  type X2jOptions,
  type XmlBuilderOptions,
} from './fast-xml-parser-utils.ts'
import { validateXml } from './fast-xml-parser-validate.ts'

export type {
  IgnoreAttrOpt,
  NumOpts,
  ValidationError,
  ValidationOptions,
  X2jOptions,
  XmlBuilderOptions,
} from './fast-xml-parser-utils.ts'
export { XMLValidator } from './fast-xml-parser-validate.ts'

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
    if (o.cdataPropName) {
      return { ...st, children: addEntry(st.children, o.cdataPropName, body, jPath, true, o), pos }
    }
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
      if (seg) {
        text += decodeEnt(seg, ent, Boolean(o.htmlEntities), ext)
      }
    }
    if (lt < 0) {
      return { children, text, hasCdata, pos: xml.length }
    }

    const nx = xml[lt + 1]
    if (nx === '!' || nx === '?') {
      const sp = parseSpecial(lt, jPath, { children, text, hasCdata, pos }, c)
      ;[children, text, hasCdata, pos] = [sp.children, sp.text, sp.hasCdata, sp.pos]
      continue
    }
    const gt = findTagEnd(xml, lt + 1)
    if (gt < 0) {
      return { children, text, hasCdata, pos: xml.length }
    }
    const inside = xml.slice(lt + 1, gt)
    if (nx === '/') {
      const cl = inside.slice(1).trim()
      if (depth > 0) {
        return { children, text, hasCdata, pos: cl === closeTag || !closeTag ? gt + 1 : lt }
      }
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
      if (depth + 1 > (o.maxNestedTags ?? 100)) {
        throw new Error('Maximum nested tags exceeded')
      }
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
  if (ign === true) {
    return ''
  }
  const pfx = o.attributeNamePrefix ?? '@_'

  const grp = o.attributesGroupName ? obj[o.attributesGroupName] : null
  const src = grp && typeof grp === 'object' ? (grp as Obj) : obj

  let out = ''
  for (const key of Object.keys(src)) {
    const val = src[key]
    if (!key.startsWith(pfx) || val == null || typeof val === 'object') {
      continue
    }

    const name = key.slice(pfx.length)
    if (ignoreAttr(ign, name, jPath)) {
      continue
    }
    if (val === true && (o.suppressBooleanAttributes ?? true)) {
      out += ` ${name}`
    } else {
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
  if (val === undefined) {
    return ''
  }
  if (key === o.commentPropName) {
    return `${ind}<!--${String(val)}-->${nl}`
  }
  if (key === o.cdataPropName) {
    return `${ind}<![CDATA[${String(val)}]]>${nl}`
  }
  if (key.startsWith('?')) {
    const ok = val && typeof val === 'object' && !Array.isArray(val)
    return `${ind}<${key}${ok ? buildAttrs(val as Obj, jPath, o) : ''}?>${nl}`
  }
  if (val === null) {
    return `${ind}<${key}/>${nl}`
  }

  if (Array.isArray(val)) {
    return val.map((it) => renderTag(key, it, lvl, jPath, o)).join('')
  }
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
    if (o.attributesGroupName && ck === o.attributesGroupName) {
      continue
    }
    if (hasIgn && ck.startsWith(pfx) && (cv == null || typeof cv !== 'object')) {
      continue
    }
    if (ck === (o.textNodeName ?? '#text')) {
      if (cv != null) {
        text += escXml(String(o.tagValueProcessor?.(ck, cv) ?? cv), ent)
      }
      continue
    }
    inner += renderTag(ck, cv, lvl + 1, jPath ? `${jPath}.${ck}` : ck, o)
    hasKids = true
  }
  if (!hasKids && !text) {
    return `${ind}<${key}${attrs}${emptyEnd}${nl}`
  }
  if (!hasKids) {
    return `${ind}<${key}${attrs}>${text}</${key}>${nl}`
  }

  const txt = text ? `${o.format ? (o.indentBy ?? '  ').repeat(lvl + 1) : ''}${text}${nl}` : ''
  return `${ind}<${key}${attrs}>${nl}${txt}${inner}${ind}</${key}>${nl}`
}

export class XMLParser {
  private readonly opts: X2jOptions
  private readonly ext: ExtMap
  constructor(options?: X2jOptions) {
    this.opts = options ? { ...options } : {}
    this.ext = new Map()
  }
  addEntity(key: string, value: string): void {
    if (value.includes('&')) {
      throw new Error("Entity value can't have '&'")
    }
    if (key.includes('&') || key.includes(';')) {
      throw new Error('Invalid entity key')
    }
    this.ext.set(key, value)
  }
  parse(xmlData: string | Uint8Array, validationOption?: ValidationOptions | boolean): unknown {
    let xml: string | null = null
    if (typeof xmlData === 'string') {
      xml = xmlData
    } else if (xmlData instanceof Uint8Array) {
      xml = new TextDecoder('utf-8').decode(xmlData)
    }
    if (xml === null) {
      throw new Error('XML data is accepted in String or Bytes[] form.')
    }
    if (validationOption) {
      const c = validateXml(xml, validationOption === true ? undefined : validationOption)
      if (c !== true) {
        throw new Error(`${c.err.msg}:${c.err.line}:${c.err.col ?? 1}`)
      }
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
    if (jObj == null) {
      return ''
    }
    if (typeof jObj !== 'object') {
      return escXml(String(jObj), this.opts.processEntities ?? true)
    }
    const root = Array.isArray(jObj)
      ? { [this.opts.arrayNodeName ?? 'array']: jObj }
      : (jObj as Obj)
    return Object.keys(root)
      .map((k) => renderTag(k, root[k], 0, k, this.opts))
      .join('')
  }
}
