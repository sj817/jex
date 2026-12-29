import { readFileSync } from 'node:fs'
import { resolve } from 'node:path'

export type DotenvParseOutput = Record<string, string>
export type DotenvPopulateInput = Record<string, string | undefined>

export interface DotenvConfigOptions {
  path?: string | readonly string[] | URL
  encoding?: BufferEncoding
  override?: boolean
  quiet?: boolean
  debug?: boolean
  processEnv?: DotenvPopulateInput
}

export interface DotenvPopulateOptions {
  override?: boolean
  debug?: boolean
}

export interface DotenvConfigOutput {
  error?: Error
  parsed?: DotenvParseOutput
}

function unescapeDouble(raw: string): string {
  let out = ''
  for (let i = 0; i < raw.length; i++) {
    if (raw[i] === '\\' && i + 1 < raw.length) {
      const next = raw[++i]
      if (next === 'n') out += '\n'
      else if (next === 'r') out += '\r'
      else if (next === 't') out += '\t'
      else if (next === '"' || next === '\\') out += next
      else out += `\\${next}`
    } else {
      out += raw[i]
    }
  }
  return out
}

function scanQuoted(text: string, start: number, quote: string): { value: string; next: number } {
  let i = start
  while (i < text.length) {
    if (quote === '"' && text[i] === '\\' && i + 1 < text.length) {
      i += 2
      continue
    }
    if (text[i] === quote) {
      const raw = text.slice(start, i)
      const value = quote === '"' ? unescapeDouble(raw) : raw
      let nl = text.indexOf('\n', i + 1)
      if (nl < 0) nl = text.length
      else nl++
      return { value, next: nl }
    }
    i++
  }
  const raw = text.slice(start)
  return { value: quote === '"' ? unescapeDouble(raw) : raw, next: text.length }
}

function stripInlineComment(raw: string): string {
  const hash = raw.indexOf('#')
  return (hash >= 0 ? raw.slice(0, hash) : raw).trim()
}

export function parse(src: string | Uint8Array): DotenvParseOutput {
  let text = typeof src === 'string' ? src : new TextDecoder().decode(src)
  if (text.startsWith('\uFEFF')) text = text.slice(1)
  text = text.replace(/\r\n?/g, '\n')
  const out: DotenvParseOutput = {}
  let pos = 0
  while (pos < text.length) {
    let lineEnd = text.indexOf('\n', pos)
    if (lineEnd < 0) lineEnd = text.length
    let i = pos
    while (i < lineEnd && (text[i] === ' ' || text[i] === '\t')) i++
    if (i >= lineEnd || text[i] === '#') {
      pos = lineEnd + 1
      continue
    }
    if (text.slice(i, i + 7) === 'export ' || text.slice(i, i + 7) === 'export\t') {
      i += 7
      while (i < lineEnd && (text[i] === ' ' || text[i] === '\t')) i++
    }
    const eq = text.indexOf('=', i)
    if (eq < 0 || eq >= lineEnd) {
      pos = lineEnd + 1
      continue
    }
    const key = text.slice(i, eq).trim()
    if (!key) {
      pos = lineEnd + 1
      continue
    }
    let vStart = eq + 1
    while (vStart < lineEnd && (text[vStart] === ' ' || text[vStart] === '\t')) vStart++
    const ch = vStart < lineEnd ? text[vStart] : ''
    if (ch === '"' || ch === "'" || ch === '`') {
      const scanned = scanQuoted(text, vStart + 1, ch)
      out[key] = scanned.value
      pos = scanned.next
    } else {
      out[key] = stripInlineComment(text.slice(vStart, lineEnd))
      pos = lineEnd + 1
    }
  }
  return out
}

export function populate(
  target: DotenvPopulateInput,
  parsed: DotenvPopulateInput,
  options: DotenvPopulateOptions = {},
): DotenvPopulateInput {
  if (typeof parsed !== 'object' || parsed === null) {
    const err = new Error('OBJECT_REQUIRED: Please check the parsed argument') as Error & {
      code?: string
    }
    err.code = 'OBJECT_REQUIRED'
    throw err
  }
  const override = Boolean(options.override)
  const applied: DotenvPopulateInput = {}
  for (const key of Object.keys(parsed)) {
    const val = parsed[key]
    if (val === undefined) continue
    if (override || target[key] === undefined) {
      target[key] = val
      applied[key] = val
    }
  }
  return applied
}

function resolvePaths(input?: string | readonly string[] | URL): string[] {
  if (!input) return [resolve(process.cwd(), '.env')]
  if (Array.isArray(input)) return input.map((p) => resolve(String(p)))
  if (typeof input === 'string') return [resolve(input)]
  if (input instanceof URL && input.protocol === 'file:') {
    let p = decodeURIComponent(input.pathname)
    if (process.platform === 'win32' && /^\/[A-Za-z]:/.test(p)) p = p.slice(1)
    return [resolve(p)]
  }
  return [resolve(String(input))]
}

export function config(options: DotenvConfigOptions = {}): DotenvConfigOutput {
  const encoding = options.encoding ?? 'utf8'
  const override = Boolean(options.override)
  const paths = resolvePaths(options.path)
  const combined: DotenvParseOutput = {}
  let lastError: Error | undefined
  for (const p of paths) {
    try {
      const content = readFileSync(p, encoding)
      const parsed = parse(content)
      for (const key of Object.keys(parsed)) {
        if (override || combined[key] === undefined) combined[key] = parsed[key]
      }
    } catch (err) {
      lastError = err instanceof Error ? err : new Error(String(err))
    }
  }
  if (lastError && Object.keys(combined).length === 0) return { error: lastError }
  if (options.processEnv) {
    populate(options.processEnv, combined, { override })
  } else {
    for (const key of Object.keys(combined)) {
      if (override || process.env[key] === undefined) process.env[key] = combined[key]
    }
  }
  return { parsed: combined }
}

export const configDotenv = config

export default {
  parse,
  populate,
  config,
  configDotenv,
}
