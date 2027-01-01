import {
  findTagEnd,
  isWs,
  NAME_RE,
  skipWs,
  type ValidationError,
  type ValidationOptions,
} from './fast-xml-parser-utils.ts'

function lineCol(xml: string, idx: number): { line: number; col: number } {
  let [line, col] = [1, 1]
  for (let i = 0; i < idx && i < xml.length; i++) {
    ;[line, col] = xml[i] === '\n' ? [line + 1, 1] : [line, col + 1]
  }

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
    while (i < s.length && !isWs(s[i]) && s[i] !== '=') {
      i++
    }
    const name = s.slice(st, i)
    if (!NAME_RE.test(name)) {
      return err(st, `Attribute '${name}' is an invalid name.`)
    }
    if (seen.includes(name)) {
      return err(st, `Attribute '${name}' is repeated.`)
    }
    seen = [...seen, name]
    i = skipWs(s, i)
    if (s[i] !== '=') {
      if (!allowBool) {
        return err(st, `boolean attribute '${name}' is not allowed.`)
      }
      continue
    }
    i = skipWs(s, i + 1)
    const q = s[i]
    if (q !== '"' && q !== "'") {
      return err(i, `Attribute '${name}' value must be quoted.`)
    }
    const end = s.indexOf(q, i + 1)
    if (end < 0) {
      return err(i, `Attribute '${name}' has open quote.`)
    }
    i = end + 1
    if (i < s.length && !isWs(s[i])) {
      return err(i, `Attribute '${name}' missing whitespace after quote.`)
    }
  }
  return true as const
}

function skipSpec(xml: string, i: number): number | ValidationError {
  let c = ''
  if (xml[i + 1] === '?') {
    c = '?>'
  } else if (xml.startsWith('<!--', i)) {
    c = '-->'
  } else if (xml.startsWith('<![CDATA[', i)) {
    c = ']]>'
  }
  if (c) {
    let off = 9
    if (c === '?>') {
      off = 2
    } else if (c === '-->') {
      off = 4
    }
    const end = xml.indexOf(c, i + off)
    return end >= 0 ? end + c.length : mkErr(xml, i, 'InvalidTag', 'Unclosed special tag.')
  }

  const gt = findTagEnd(xml, i + 2)
  return gt >= 0 ? gt + 1 : mkErr(xml, i, 'InvalidTag', 'Unclosed declaration.')
}

export function validateXml(xmlInput: string, options?: ValidationOptions): true | ValidationError {
  const xml = xmlInput.startsWith('\uFEFF') ? xmlInput.slice(1) : xmlInput
  const allowBool = Boolean(options?.allowBooleanAttributes)

  const unpaired = options?.unpairedTags ?? []

  const err = (pos: number, code: string, msg: string) => mkErr(xml, pos, code, msg)
  let stack: { name: string; pos: number }[] = []

  let [found, closedRoot] = [false, false]
  for (let i = 0; i < xml.length; ) {
    if (xml[i] !== '<') {
      if (stack.length === 0 && !isWs(xml[i])) {
        return err(i, 'InvalidChar', `char '${xml[i]}' is not expected.`)
      }
      i++
      continue
    }
    if (xml[i + 1] === '?' || xml[i + 1] === '!') {
      const nx = skipSpec(xml, i)
      if (typeof nx !== 'number') {
        return nx
      }
      i = nx
      continue
    }
    const [tagStart, closing] = [i, xml[i + 1] === '/']
    let cur = closing ? i + 2 : i + 1
    const ns = cur
    while (cur < xml.length && !isWs(xml[cur]) && xml[cur] !== '>' && xml[cur] !== '/') {
      cur++
    }
    const tag = xml.slice(ns, cur)
    if (!tag || !NAME_RE.test(tag)) {
      const m = tag ? `Tag '${tag}' is an invalid name.` : "Invalid space after '<'."
      return err(cur, 'InvalidTag', m)
    }

    const gt = findTagEnd(xml, cur)
    if (gt < 0) {
      return err(tagStart, 'InvalidTag', `Tag '${tag}' is not closed.`)
    }
    const rawAttr = xml.slice(cur, gt)
    const selfClose = !closing && rawAttr.endsWith('/')
    const attrPart = selfClose ? rawAttr.slice(0, -1) : rawAttr
    if (closing) {
      if (attrPart.trim()) {
        return err(
          tagStart,
          'InvalidTag',
          `Closing tag '${tag}' can't have attributes or invalid starting.`,
        )
      }
      if (!stack.length) {
        return err(tagStart, 'InvalidTag', `Closing tag '${tag}' has not been opened.`)
      }
      const open = stack[stack.length - 1]
      stack = stack.slice(0, -1)
      if (open.name !== tag) {
        const op = lineCol(xml, open.pos)
        const m = `Expected closing tag '${open.name}' (opened in line ${op.line}, col ${op.col}) instead of closing tag '${tag}'.`
        return err(tagStart, 'InvalidTag', m)
      }
      if (!stack.length) {
        closedRoot = true
      }
    } else {
      if (closedRoot) {
        return err(tagStart, 'InvalidXml', 'Multiple possible root nodes found.')
      }
      const chk = validAttrs(xml, attrPart, cur, allowBool)
      if (chk !== true) {
        return chk
      }
      found = true
      if (selfClose || unpaired.includes(tag)) {
        if (!stack.length) {
          closedRoot = true
        }
      } else {
        stack = [...stack, { name: tag, pos: tagStart }]
      }
    }
    i = gt + 1
  }
  if (!found) {
    return { err: { code: 'InvalidXml', msg: 'Start tag expected.', line: 1 } }
  }
  const open = stack[stack.length - 1]
  return open ? err(open.pos, 'InvalidTag', `Unclosed tag '${open.name}'.`) : true
}

export const XMLValidator = { validate: validateXml }
