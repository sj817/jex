import * as M from './marked-inline.ts'
import {
  getDefaults,
  type Hit,
  isBlank,
  isBlockStart,
  isBq,
  isFenceClose,
  isHrLine,
  isIndented,
  isTableDelimFast,
  isWsChar,
  matchAtx,
  matchListHead,
  matchSetext,
  parseAlign,
  RE_CRLF,
  RE_DEF,
  RE_FENCE,
  RE_HTML_BLK,
  RE_TASK,
  RE_WS_RUN,
  splitTableRow,
  stripBq,
  stripIndent,
} from './marked-lexer-utils.ts'

function matchFenced(lines: string[], start: number): Hit<M.CodeToken> | null {
  const open = RE_FENCE.exec(lines[start])
  if (!open) {
    return null
  }
  const [fence, info] = [open[1], open[2].trim()]
  if (fence[0] === '`' && info.includes('`')) {
    return null
  }

  const lang = info ? M.unescapeBackslash(info.split(RE_WS_RUN)[0]) : ''
  const fc = fence.charCodeAt(0)

  const minLen = fence.length
  let i = start + 1
  while (i < lines.length && !isFenceClose(lines[i], fc, minLen)) {
    i++
  }

  const end = i < lines.length ? i + 1 : i
  const raw = lines.slice(start, end).join('\n')
  const text = lines.slice(start + 1, i).join('\n')
  return { token: { type: 'code', raw, lang: lang || undefined, text }, next: end }
}

function matchIndented(lines: string[], start: number): Hit<M.CodeToken> | null {
  if (!isIndented(lines[start])) {
    return null
  }

  let i = start
  let last = start
  while (i < lines.length) {
    if (isIndented(lines[i])) {
      last = i++
    } else if (isBlank(lines[i])) {
      i++
    } else {
      break
    }
  }

  const sl = lines.slice(start, last + 1)
  const parts: string[] = []
  for (let k = 0; k < sl.length; k++) {
    parts.push(isIndented(sl[k]) ? stripIndent(sl[k]) : sl[k])
  }
  return {
    token: { type: 'code', raw: sl.join('\n'), codeBlockStyle: 'indented', text: parts.join('\n') },
    next: last + 1,
  }
}

function matchBlockquote(
  lines: string[],
  start: number,
  opts: M.MarkedOptions,
  links: M.Links,
): Hit<M.BlockquoteToken> | null {
  if (!isBq(lines[start])) {
    return null
  }

  let i = start
  const inner: string[] = []
  while (i < lines.length) {
    if (isBq(lines[i])) {
      inner.push(stripBq(lines[i++]))
    } else if (
      lines[i].trim() &&
      inner.length > 0 &&
      inner[inner.length - 1].trim() &&
      !isBlockStart(lines[i], lines[i + 1], opts)
    ) {
      inner.push(lines[i++])
    } else {
      break
    }
  }

  const [raw, text] = [lines.slice(start, i).join('\n'), inner.join('\n')]
  return {
    token: { type: 'blockquote', raw, text, tokens: lexBlockLines(inner, opts, links) },
    next: i,
  }
}

function matchTable(
  lines: string[],
  start: number,
  opts: M.MarkedOptions,
): Hit<M.TableToken> | null {
  if (opts.gfm === false || start + 1 >= lines.length) {
    return null
  }
  const [head, delim] = [lines[start], lines[start + 1]]
  if (!head.includes('|') || !isTableDelimFast(delim)) {
    return null
  }
  const [hRaw, dRaw] = [splitTableRow(head), splitTableRow(delim)]
  if (hRaw.length !== dRaw.length) {
    return null
  }

  const align = dRaw.map(parseAlign)
  const cell = (text: string, c: number, header: boolean): M.TableCell => ({
    text,
    tokens: [],
    header,
    align: align[c],
  })

  const header = hRaw.map((t, idx) => cell(t, idx, true))
  const rows: M.TableCell[][] = []

  let i = start + 2
  while (i < lines.length && lines[i].trim() && lines[i].includes('|')) {
    if (matchAtx(lines[i]) || RE_FENCE.test(lines[i]) || isHrLine(lines[i])) {
      break
    }
    const cs = splitTableRow(lines[i++])
    rows.push(header.map((_, c) => cell(cs[c] ?? '', c, false)))
  }
  return {
    token: { type: 'table', raw: lines.slice(start, i).join('\n'), align, header, rows },
    next: i,
  }
}

const sameBullet = (a: string, b: string) =>
  a.length > 1 === b.length > 1 && (a.length > 1 ? a[a.length - 1] === b[b.length - 1] : a === b)
function scanListItem(
  lines: string[],
  start: number,
  indent: number,
  bullet: string,
  opts: M.MarkedOptions,
): { raw: string[]; body: string[]; hadBlank: boolean; looseNext: boolean; next: number } {
  const raw = [lines[start]]

  const body = [lines[start].slice(indent)]
  let hadBlank = false
  let looseNext = false

  let i = start + 1
  while (i < lines.length) {
    if (!lines[i].trim()) {
      let peek = i + 1
      while (peek < lines.length && !lines[peek].trim()) {
        peek++
      }
      if (peek >= lines.length) {
        break
      }
      const nl = lines[peek]
      const nm = matchListHead(nl)
      if (nl.length - nl.trimStart().length >= indent) {
        for (let k = i; k < peek; k++) {
          raw.push(lines[k])
          body.push('')
        }
        hadBlank = true
        i = peek
        continue
      }
      if (nm && !isHrLine(nl) && sameBullet(bullet, nm.bullet)) {
        looseNext = true
        i = peek
      }
      break
    }
    if (isHrLine(lines[i])) {
      break
    }
    const curInd = lines[i].length - lines[i].trimStart().length
    const nm = matchListHead(lines[i])
    if (curInd < indent && nm && sameBullet(bullet, nm.bullet)) {
      break
    }
    if (curInd >= indent) {
      raw.push(lines[i])
      body.push(lines[i++].slice(indent))
    } else if (!isBlockStart(lines[i], lines[i + 1], opts)) {
      raw.push(lines[i])
      body.push(lines[i++].trimStart())
    } else {
      break
    }
  }
  return { raw, body, hadBlank, looseNext, next: i }
}

function buildListItem(
  rawText: string,
  bodyLines: string[],
  loose: boolean,
  opts: M.MarkedOptions,
  links: M.Links,
): M.ListItemToken {
  const work = [...bodyLines]
  const tm = opts.gfm !== false ? RE_TASK.exec(work[0] ?? '') : null

  const checked = tm ? tm[1].toLowerCase() === 'x' : undefined
  if (tm) {
    work[0] = (work[0] ?? '').slice(tm[0].length)
  }
  const tokens: M.Token[] = tm ? [{ type: 'checkbox', raw: tm[0], checked: Boolean(checked) }] : []
  for (const b of lexBlockLines(work, opts, links)) {
    if (!loose && b.type === 'paragraph') {
      tokens.push({ type: 'text', raw: b.raw, text: b.text, tokens: [] })
    } else if (b.type !== 'space') {
      tokens.push(b)
    }
  }

  const item: M.ListItemToken = {
    type: 'list_item',
    raw: rawText,
    task: Boolean(tm),
    loose,
    text: work.join('\n'),
    tokens,
  }
  if (tm) {
    item.checked = checked
  }
  return item
}

function matchList(
  lines: string[],
  start: number,
  opts: M.MarkedOptions,
  links: M.Links,
): Hit<M.ListToken> | null {
  const first = matchListHead(lines[start])
  if (!first || isHrLine(lines[start])) {
    return null
  }
  const bullet = first.bullet

  const ordered = bullet.length > 1
  const scanned: { start: number; body: string[] }[] = []
  let i = start

  let loose = false
  while (i < lines.length && !isHrLine(lines[i])) {
    const m = matchListHead(lines[i])
    if (!m || !sameBullet(bullet, m.bullet)) {
      break
    }
    const res = scanListItem(lines, i, m.indent, bullet, opts)
    if (res.hadBlank || res.looseNext) {
      loose = true
    }
    scanned.push({ start: i, body: res.body })
    i = res.next
  }
  const items = scanned.map((it, idx) => {
    const hasNext = idx + 1 < scanned.length
    const endLine = hasNext ? scanned[idx + 1].start : i
    const itemRaw = lines.slice(it.start, endLine).join('\n') + (hasNext ? '\n' : '')
    return buildListItem(itemRaw, it.body, loose, opts, links)
  })

  const startNum: number | '' = ordered ? Number.parseInt(bullet.slice(0, -1), 10) : ''
  return {
    token: {
      type: 'list',
      raw: lines.slice(start, i).join('\n'),
      ordered,
      start: startNum,
      loose,
      items,
    },
    next: i,
  }
}

function matchParaOrSetext(
  lines: string[],
  start: number,
  opts: M.MarkedOptions,
): Hit<M.HeadingToken | M.ParagraphToken> {
  let i = start + 1
  while (i < lines.length) {
    const se = matchSetext(lines[i])
    if (se) {
      const raw = lines.slice(start, i + 1).join('\n')
      const text = lines.slice(start, i).join('\n').trim()
      return { token: { type: 'heading', raw, depth: se, text, tokens: [] }, next: i + 1 }
    }
    if (isBlockStart(lines[i], lines[i + 1], opts)) {
      break
    }
    i++
  }
  const raw = lines.slice(start, i).join('\n')
  return { token: { type: 'paragraph', raw, text: raw.trim(), tokens: [] }, next: i }
}

function lexNextBlock(lines: string[], i: number, opts: M.MarkedOptions, links: M.Links): Hit {
  const line = lines[i]

  const len = line.length
  let ind = 0
  while (ind < len && line.charCodeAt(ind) === 32) {
    ind++
  }
  if (ind === len || (isWsChar(line.charCodeAt(ind)) && isBlank(line))) {
    let j = i + 1
    while (j < lines.length && isBlank(lines[j])) {
      j++
    }
    return { token: { type: 'space', raw: '\n'.repeat(j - i + 1) }, next: j }
  }
  const ch = line.charCodeAt(ind)
  if (ind < 4 && line.charCodeAt(0) !== 9) {
    if (ch === 96 || ch === 126) {
      const h = matchFenced(lines, i)
      if (h) {
        return h
      }
    } else if (ch === 62) {
      const h = matchBlockquote(lines, i, opts, links)
      if (h) {
        return h
      }
    } else if (ch === 45 || ch === 42 || ch === 95) {
      const h = matchList(lines, i, opts, links)
      if (h) {
        return h
      }
      if (isHrLine(line)) {
        return { token: { type: 'hr', raw: line }, next: i + 1 }
      }
    } else if (ch === 43 || (ch >= 48 && ch <= 57)) {
      const h = matchList(lines, i, opts, links)
      if (h) {
        return h
      }
    } else if (ch === 35) {
      const atx = matchAtx(line)
      if (atx) {
        return {
          token: { type: 'heading', raw: line, depth: atx.depth, text: atx.text, tokens: [] },
          next: i + 1,
        }
      }
    } else if (ch === 91) {
      const def = RE_DEF.exec(line)
      if (def) {
        const tag = def[1].trim().replace(RE_WS_RUN, ' ').toLowerCase()
        const href = M.unescapeBackslash(def[2])
        const title = def[3] ?? def[4] ?? def[5] ?? ''
        if (!links[tag]) {
          links[tag] = { href, title: title || null }
        }
        return { token: { type: 'def', raw: line, tag, href, title }, next: i + 1 }
      }
    }
    if (opts.gfm !== false && i + 1 < lines.length && line.indexOf('|') >= 0) {
      const tbl = matchTable(lines, i, opts)
      if (tbl) {
        return tbl
      }
    }
    if (ch === 60 && RE_HTML_BLK.test(line)) {
      let j = i + 1
      while (j < lines.length && !isBlank(lines[j])) {
        j++
      }
      const raw = lines.slice(i, j).join('\n')
      return { token: { type: 'html', raw, block: true, pre: false, text: `${raw}\n` }, next: j }
    }
  }
  return matchIndented(lines, i) ?? matchParaOrSetext(lines, i, opts)
}

function lexBlockLines(lines: string[], opts: M.MarkedOptions, links: M.Links): M.Token[] {
  const tokens: M.Token[] = []
  for (let i = 0; i < lines.length; ) {
    const hit = lexNextBlock(lines, i, opts, links)
    tokens.push(hit.token)
    i = hit.next
  }
  return tokens
}

function populateInline(tokens: M.Token[], opts: M.MarkedOptions, links: M.Links): void {
  const fill = (s: string) => M.lexInlineTokens(s, opts, links)
  for (const t of tokens) {
    if (t.type === 'heading' || t.type === 'paragraph' || (t.type === 'text' && t.tokens)) {
      t.tokens = fill(t.text)
    } else if (t.type === 'blockquote') {
      populateInline(t.tokens, opts, links)
    } else if (t.type === 'list') {
      for (const it of t.items) {
        populateInline(it.tokens, opts, links)
      }
    } else if (t.type === 'table') {
      for (const c of t.header) {
        c.tokens = fill(c.text)
      }
      for (const row of t.rows) {
        for (const c of row) {
          c.tokens = fill(c.text)
        }
      }
    }
  }
}

export class Lexer {
  options: M.MarkedOptions
  constructor(options?: M.MarkedOptions) {
    this.options = { ...getDefaults(), ...(options ?? {}) }
  }
  static lex = (s: string, o?: M.MarkedOptions) => new Lexer(o).lex(s)
  static lexInline = (s: string, o?: M.MarkedOptions) => new Lexer(o).inlineTokens(s)
  lex(src: string): M.TokensList {
    const clean = src.indexOf('\r') >= 0 ? src.replace(RE_CRLF, '\n') : src
    const links: M.Links = {}
    const list = (
      clean ? lexBlockLines(clean.split('\n'), this.options, links) : []
    ) as M.TokensList
    populateInline(list, this.options, links)
    list.links = links
    return list
  }
  inlineTokens(src: string): M.Token[] {
    return M.lexInlineTokens(
      src.indexOf('\r') >= 0 ? src.replace(RE_CRLF, '\n') : src,
      this.options,
      {},
    )
  }
}
