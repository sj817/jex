export type ArgParserFn = (value: string, previous: unknown) => unknown

export type HookEvent = 'preAction' | 'postAction' | 'preSubcommand'

export type ParseOptions = { from?: 'node' | 'electron' | 'user' }

export type CommandOptions = { hidden?: boolean; noHelp?: boolean; isDefault?: boolean }

export type OutputConfiguration = {
  writeOut?: (str: string) => void
  writeErr?: (str: string) => void
  outputError?: (str: string, write: (str: string) => void) => void
}

export class CommanderError extends Error {
  code: string
  exitCode: number
  constructor(exitCode: number, code: string, message: string) {
    super(message)
    this.name = 'CommanderError'
    this.code = code
    this.exitCode = exitCode
  }
}

export class InvalidArgumentError extends CommanderError {
  constructor(message = '') {
    super(1, 'commander.invalidArgument', message)
    this.name = 'InvalidArgumentError'
  }
}

export const camel = (s: string) =>
  s.split('-').reduce((a, w) => (w ? a + w[0].toUpperCase() + w.slice(1) : a))

export function splitFlags(flags: string): { short?: string; long?: string } {
  let short: string | undefined
  let long: string | undefined
  for (const p of flags.trim().split(/[ |,]+/)) {
    if (!p.startsWith('-')) {
      break
    }
    if (/^-[^-]$/.test(p) && !short) {
      short = p
    } else if (/^--[^-]/.test(p)) {
      if (!long) {
        long = p
      } else if (!short) {
        short = long
        long = p
      }
    }
  }
  if (!short && !long) {
    throw new Error(`option creation failed due to no flags found in '${flags}'`)
  }
  return { short, long }
}

export function bindSpec<T extends { default(v: unknown): T; argParser(fn: ArgParserFn): T }>(
  item: T,
  fnOrDef: unknown,
  defVal: unknown,
): T {
  if (typeof fnOrDef === 'function') {
    return item.default(defVal).argParser(fnOrDef as ArgParserFn)
  }
  return fnOrDef !== undefined ? item.default(fnOrDef) : item
}

export class Option {
  flags: string
  description: string
  required: boolean
  optional: boolean
  variadic: boolean
  mandatory = false
  short?: string
  long?: string
  negate: boolean
  defaultValue?: unknown
  presetArg?: unknown
  envVar?: string
  parseArg?: ArgParserFn
  hidden = false
  argChoices?: string[]
  constructor(flags: string, description = '') {
    this.flags = flags
    this.description = description
    this.required = flags.includes('<')
    this.optional = flags.includes('[')
    this.variadic = /\w\.\.\.[>\]]$/.test(flags.trim())
    const p = splitFlags(flags)
    this.short = p.short
    this.long = p.long
    this.negate = Boolean(this.long?.startsWith('--no-'))
  }
  name(): string {
    return this.long ? this.long.replace(/^--/, '') : (this.short ?? '').replace(/^-/, '')
  }
  attributeName(): string {
    return camel(this.negate ? this.name().replace(/^no-/, '') : this.name())
  }
  default(v: unknown): this {
    return Object.assign(this, { defaultValue: v })
  }
  preset(arg: unknown): this {
    return Object.assign(this, { presetArg: arg })
  }
  env(name: string): this {
    return Object.assign(this, { envVar: name })
  }
  argParser(fn: ArgParserFn): this {
    return Object.assign(this, { parseArg: fn })
  }
  makeOptionMandatory(m = true): this {
    return Object.assign(this, { mandatory: Boolean(m) })
  }
  hideHelp(h = true): this {
    return Object.assign(this, { hidden: Boolean(h) })
  }
  choices(v: readonly string[]): this {
    return Object.assign(this, { argChoices: [...v] })
  }
  is(arg: string): boolean {
    return this.short === arg || this.long === arg
  }
  isBoolean(): boolean {
    return !this.required && !this.optional && !this.negate
  }
}

export class Argument {
  description: string
  required: boolean
  variadic: boolean
  _name: string
  defaultValue?: unknown
  parseArg?: ArgParserFn
  argChoices?: string[]
  constructor(spec: string, description = '') {
    this.description = description
    const b =
      (spec.startsWith('<') && spec.endsWith('>')) || (spec.startsWith('[') && spec.endsWith(']'))
    this.required = !spec.startsWith('[')
    const raw = b ? spec.slice(1, -1) : spec
    this.variadic = raw.endsWith('...')
    this._name = this.variadic ? raw.slice(0, -3) : raw
  }
  name(): string {
    return this._name
  }
  default(v: unknown): this {
    return Object.assign(this, { defaultValue: v })
  }
  argParser(fn: ArgParserFn): this {
    return Object.assign(this, { parseArg: fn })
  }
  choices(v: readonly string[]): this {
    return Object.assign(this, { argChoices: [...v] })
  }
}
