import { type RegexLitKind, regexAotBuiltins, regexLitBuiltins } from '../midend/ir-tables.ts'
import type { RegexAotCompiled } from './regex-aot.ts'
import { emitRegexAotLookup, emitRegexAotPrelude, emitRegexAotZig } from './regex-aot-emit.ts'

export type { RegexAotCompiled }

export type RegexAotEntry = {
  readonly id: number
  readonly pattern: string
  readonly flags: string
  compiled: RegexAotCompiled | null
}

export type RegexAotCompiler = (
  id: number,
  pattern: string,
  flags: string,
) => RegexAotCompiled | null

export type RegexLitDispatch = {
  readonly op: string
  readonly id: number
  readonly useAot: boolean
}

const entries: RegexAotEntry[] = []
const idByKey = new Map<string, number>()
let compilerHook: RegexAotCompiler | null = null
let emitterEnabled = false

function makeKey(pattern: string, flags: string): string {
  return `${flags}\0${pattern}`
}

export function setRegexAotCompiler(fn: RegexAotCompiler | null): void {
  compilerHook = fn
}

export function setRegexAotEmitterEnabled(enabled: boolean): void {
  emitterEnabled = enabled
}

export function isRegexAotEmitterEnabled(): boolean {
  return emitterEnabled
}

export function resetRegexAotRegistry(): void {
  entries.length = 0
  idByKey.clear()
}

export function getRegexAotEntries(): readonly RegexAotEntry[] {
  return entries
}

export function registerStaticRegex(pattern: string, flags: string): RegexAotEntry {
  const key = makeKey(pattern, flags)
  const existing = idByKey.get(key)
  if (existing !== undefined) {
    return entries[existing]
  }
  const id = entries.length
  const compiled = compilerHook ? compilerHook(id, pattern, flags) : null
  const entry: RegexAotEntry = { id, pattern, flags, compiled }
  entries.push(entry)
  idByKey.set(key, id)
  return entry
}

export function resolveRegexLitCall(
  kind: RegexLitKind,
  pattern: string,
  flags: string,
): RegexLitDispatch {
  const entry = registerStaticRegex(pattern, flags)
  const useAot = emitterEnabled && entry.compiled !== null
  return {
    op: useAot ? regexAotBuiltins[kind] : regexLitBuiltins[kind],
    id: entry.id,
    useAot,
  }
}

export function emitRegexAotPayload(): string {
  const compiled = entries.filter(
    (e): e is RegexAotEntry & { compiled: RegexAotCompiled } => e.compiled !== null,
  )
  if (compiled.length === 0) {
    return ''
  }

  const parts: string[] = [emitRegexAotPrelude()]

  for (const e of compiled) {
    parts.push(emitRegexAotZig(e.compiled, e.id))
  }

  const quota = Math.max(100_000, compiled.length * 1000)
  parts.push(
    'pub fn jex_re_aot_dispatch(id: usize, input: []const u8, from: usize, anchored_only: bool, caps: []isize) RegexAotResult {',
    `    @setEvalBranchQuota(${quota});`,
    '    return switch (id) {',
  )

  for (const e of compiled) {
    parts.push(`        ${e.id} => jex_re_aot_${e.id}_exec(input, from, anchored_only, caps),`)
  }

  parts.push('        else => .fallback_utf8,', '    };', '}', '')
  parts.push(emitRegexAotLookup(compiled))

  return parts.join(String.fromCharCode(10))
}
