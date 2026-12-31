import { basename } from 'node:path'

export type ArgParserFn = (value: string, previous: unknown) => unknown
export type HookEvent = 'preAction' | 'postAction' | 'preSubcommand'
export type HookListener = (thisCommand: Command, actionCommand: Command) => unknown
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

const camel = (s: string) =>
  s.split('-').reduce((a, w) => (w ? a + w[0].toUpperCase() + w.slice(1) : a))

function splitFlags(flags: string): { short?: string; long?: string } {
  let short: string | undefined
  let long: string | undefined
  for (const p of flags.trim().split(/[ |,]+/)) {
    if (!p.startsWith('-')) break
    if (/^-[^-]$/.test(p) && !short) short = p
    else if (/^--[^-]/.test(p)) {
      if (!long) long = p
      else if (!short) {
        short = long
        long = p
      }
    }
  }
  if (!short && !long) throw new Error(`option creation failed due to no flags found in '${flags}'`)
  return { short, long }
}

function bindSpec<T extends { default(v: unknown): T; argParser(fn: ArgParserFn): T }>(
  item: T,
  fnOrDef: unknown,
  defVal: unknown,
): T {
  if (typeof fnOrDef === 'function') return item.default(defVal).argParser(fnOrDef as ArgParserFn)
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

const defOut = (s: string) => void process.stdout.write(s)
const defErr = (s: string) => void process.stderr.write(s)
const defFmt = (s: string, w: (x: string) => void) => w(s)
const defExit = (err: CommanderError): never => {
  throw err
}

type CmdState = {
  name: string
  desc: string
  ver?: string
  verAttr?: string
  allowUnknown: boolean
  allowExcess: boolean
  hidden: boolean
  defCmd: string | null
  helpFlags: string | false
  helpDesc: string
  opts: Record<string, unknown>
  globals: Record<string, unknown>
  action: ((...args: unknown[]) => unknown) | null
  exitCb: ((err: CommanderError) => void) | null
  hooks: Record<string, HookListener[]>
  out: Required<OutputConfiguration>
}

function exitCmd(c: Command, code: number, id: string, msg: string): never {
  if (c._s.exitCb) c._s.exitCb(new CommanderError(code, id, msg))
  process.exit(code)
}
function fail(c: Command, id: string, msg: string): never {
  c._s.out.outputError(`${msg}\n`, c._s.out.writeErr)
  return exitCmd(c, 1, id, msg)
}
function coerce(c: Command, raw: string, prev: unknown, spec: Option | Argument, pre: string) {
  if (spec.argChoices && !spec.argChoices.includes(raw))
    fail(
      c,
      'commander.invalidArgument',
      `${pre} Allowed choices are ${spec.argChoices.join(', ')}.`,
    )
  if (!spec.parseArg) return raw
  try {
    return spec.parseArg(raw, prev)
  } catch (e) {
    if (e instanceof CommanderError) fail(c, e.code, `${pre} ${e.message}`)
    throw e
  }
}

function applyOpt(c: Command, opt: Option, raw: string | null): void {
  const attr = opt.attributeName()
  if (attr === c._s.verAttr && c._s.ver !== undefined) {
    c._s.out.writeOut(`${c._s.ver}\n`)
    exitCmd(c, 0, 'commander.version', c._s.ver)
  }
  const input = raw === null && opt.presetArg !== undefined ? String(opt.presetArg) : raw
  const prev = c._s.opts[attr]
  if (input !== null) {
    let v = coerce(
      c,
      input,
      prev,
      opt,
      `error: option '${opt.flags}' argument '${input}' is invalid.`,
    )
    if (!opt.parseArg && opt.variadic)
      v = prev === opt.defaultValue || !Array.isArray(prev) ? [v] : [...prev, v]
    c._s.opts[attr] = v
  } else c._s.opts[attr] = opt.negate ? false : opt.isBoolean() || opt.optional ? true : ''
}

function takeOpt(c: Command, opt: Option, inl: string | null, toks: readonly string[], i: number) {
  if (inl !== null) {
    applyOpt(c, opt, inl)
    return i
  }
  if (opt.required && i + 1 >= toks.length)
    fail(c, 'commander.optionMissingArgument', `error: option '${opt.flags}' argument missing`)
  const take = opt.required || (opt.optional && i + 1 < toks.length && !toks[i + 1].startsWith('-'))
  applyOpt(c, opt, take ? toks[i + 1] : null)
  return take ? i + 1 : i
}

function scanCmd(c: Command, toks: readonly string[]) {
  const ops: string[] = []
  const hp = c._s.helpFlags !== false ? splitFlags(c._s.helpFlags) : null
  const chkHelp = (f: string) => {
    if (hp && (f === hp.short || f === hp.long)) {
      c._s.out.writeOut(c.helpInformation())
      exitCmd(c, 0, 'commander.helpDisplayed', '(outputHelp)')
    }
  }
  for (let i = 0; i < toks.length; i++) {
    const t = toks[i]
    if (t === '--') {
      ops.push(...toks.slice(i + 1))
      break
    }
    chkHelp(t)
    if (t.startsWith('--')) {
      const eq = t.indexOf('=')
      const flag = eq >= 0 ? t.slice(0, eq) : t
      const opt = c.options.find((o) => o.is(flag))
      if (opt) i = takeOpt(c, opt, eq >= 0 ? t.slice(eq + 1) : null, toks, i)
      else if (c._s.allowUnknown) ops.push(t)
      else fail(c, 'commander.unknownOption', `error: unknown option '${flag}'`)
    } else if (t.startsWith('-') && t.length > 1) {
      for (let j = 1; j < t.length; j++) {
        chkHelp(`-${t[j]}`)
        const opt = c.options.find((o) => o.is(`-${t[j]}`))
        if (!opt) {
          if (!c._s.allowUnknown) fail(c, 'commander.unknownOption', `error: unknown option '${t}'`)
          ops.push(t)
          break
        }
        if (opt.required || opt.optional) {
          const inl = j + 1 < t.length ? (t[j + 1] === '=' ? t.slice(j + 2) : t.slice(j + 1)) : null
          i = takeOpt(c, opt, inl, toks, i)
          break
        }
        applyOpt(c, opt, null)
      }
    } else {
      const sub = !ops.length ? c.commands.find((x) => x._s.name === t) : undefined
      if (sub) return { sub, subArgs: toks.slice(i + 1) }
      ops.push(t)
    }
  }
  c.args = ops
  return null
}

function execCmd(c: Command, toks: readonly string[], globals: Record<string, unknown>): unknown {
  Object.assign(c, { args: [], processedArgs: [] })
  Object.assign(c._s, { globals, opts: {} })
  for (const o of c.options) {
    const a = o.attributeName()
    if (o.defaultValue !== undefined) c._s.opts[a] = o.defaultValue
    else if (o.negate && !c.options.some((x) => !x.negate && x.attributeName() === a))
      c._s.opts[a] = true
    if (o.envVar && process.env[o.envVar] !== undefined)
      applyOpt(c, o, process.env[o.envVar] ?? null)
  }
  const hit = scanCmd(c, toks)
  const sub =
    hit?.sub ??
    (c._s.defCmd && !c.args.length ? c.commands.find((x) => x._s.name === c._s.defCmd) : undefined)
  for (const o of c.options)
    if (o.mandatory && c._s.opts[o.attributeName()] === undefined)
      fail(
        c,
        'commander.missingMandatoryOptionValue',
        `error: required option '${o.flags}' not specified`,
      )
  if (sub) {
    Object.assign(sub._s, { out: c._s.out, exitCb: c._s.exitCb })
    for (const h of c._s.hooks.preSubcommand ?? []) h(c, sub)
    return execCmd(sub, hit ? hit.subArgs : c.args, c.optsWithGlobals())
  }
  if (c.commands.length && c.args.length && !c._s.action)
    fail(c, 'commander.unknownCommand', `error: unknown command '${c.args[0]}'`)
  const decls = c.registeredArguments
  for (let i = 0; i < decls.length; i++)
    if (decls[i].required && c.args[i] === undefined)
      fail(c, 'commander.missingArgument', `error: missing required argument '${decls[i]._name}'`)
  if (
    !c._s.allowExcess &&
    !decls[decls.length - 1]?.variadic &&
    (decls.length > 0 || c._s.action !== null) &&
    c.args.length > decls.length
  )
    fail(c, 'commander.excessArguments', 'error: too many arguments')
  c.processedArgs = decls.map((d, idx) => {
    const step = (v: string, p: unknown) =>
      coerce(
        c,
        v,
        p,
        d,
        `error: command-argument value '${v}' is invalid for argument '${d._name}'.`,
      )
    if (!d.variadic) return idx < c.args.length ? step(c.args[idx], d.defaultValue) : d.defaultValue
    if (idx >= c.args.length) return d.defaultValue ?? []
    const rest = c.args.slice(idx)
    return d.parseArg
      ? rest.reduce<unknown>((a, v) => step(v, a), d.defaultValue)
      : rest.map((v) => step(v, undefined))
  })
  if (!c._s.action) return undefined
  for (const h of c._s.hooks.preAction ?? []) h(c, c)
  const res = c._s.action(...c.processedArgs, c.opts(), c)
  if (res && typeof (res as Promise<unknown>).then === 'function')
    return (res as Promise<unknown>).then(async () => {
      for (const h of c._s.hooks.postAction ?? []) await h(c, c)
    })
  for (const h of c._s.hooks.postAction ?? []) h(c, c)
  return res
}

function sliceArgv(c: Command, argv?: readonly string[], opts?: ParseOptions): string[] {
  const raw = argv ? [...argv] : [...process.argv]
  c.rawArgs = raw
  const from = opts?.from ?? 'node'
  if (from === 'user') return raw
  if (from === 'electron')
    return raw.slice((process as unknown as { defaultApp?: boolean }).defaultApp ? 2 : 1)
  if (!c._s.name && raw[1]) c._s.name = basename(raw[1]).replace(/\.[cm]?[jt]s$/i, '')
  return raw.slice(2)
}

export class Command {
  commands: Command[] = []
  options: Option[] = []
  registeredArguments: Argument[] = []
  args: string[] = []
  rawArgs: string[] = []
  processedArgs: unknown[] = []
  parent: null = null
  _s: CmdState
  constructor(name = '') {
    const base = { name, desc: '', allowUnknown: false, allowExcess: false, hidden: false }
    const help = {
      defCmd: null,
      helpFlags: '-h, --help' as string | false,
      helpDesc: 'display help for command',
    }
    const out = { writeOut: defOut, writeErr: defErr, outputError: defFmt }
    this._s = {
      ...base,
      ...help,
      opts: {},
      globals: {},
      action: null,
      exitCb: null,
      hooks: {},
      out,
    }
  }
  name(s?: string): this | string {
    if (s === undefined) return this._s.name
    this._s.name = s
    return this
  }
  description(s?: string): this | string {
    if (s === undefined) return this._s.desc
    this._s.desc = s
    return this
  }
  version(str?: string, flags?: string, desc?: string): this | string | undefined {
    if (str === undefined) return this._s.ver
    const opt = new Option(flags ?? '-V, --version', desc ?? 'output the version number')
    this._s.ver = str
    this._s.verAttr = opt.attributeName()
    return this.addOption(opt)
  }
  allowUnknownOption(allow = true): this {
    this._s.allowUnknown = Boolean(allow)
    return this
  }
  allowExcessArguments(allow = true): this {
    this._s.allowExcess = Boolean(allow)
    return this
  }
  helpOption(flags?: string | boolean, desc?: string): this {
    if (flags === false || typeof flags === 'string') this._s.helpFlags = flags
    if (desc !== undefined) this._s.helpDesc = desc
    return this
  }
  configureOutput(cfg?: OutputConfiguration): this | OutputConfiguration {
    if (cfg === undefined) return this._s.out
    this._s.out = { ...this._s.out, ...cfg }
    return this
  }
  exitOverride(fn?: (err: CommanderError) => void): this {
    this._s.exitCb = fn ?? defExit
    return this
  }
  hook(ev: HookEvent, fn: HookListener): this {
    this._s.hooks[ev] = [...(this._s.hooks[ev] ?? []), fn]
    return this
  }
  addOption(opt: Option): this {
    this.options.push(opt)
    const a = opt.attributeName()
    if (opt.defaultValue !== undefined) this._s.opts[a] = opt.defaultValue
    else if (opt.negate && !this.options.some((o) => !o.negate && o.attributeName() === a))
      this._s.opts[a] = true
    return this
  }
  option(flags: string, desc?: string, fnOrDef?: unknown, defVal?: unknown): this {
    return this.addOption(bindSpec(new Option(flags, desc), fnOrDef, defVal))
  }
  requiredOption(flags: string, desc?: string, fnOrDef?: unknown, defVal?: unknown): this {
    return this.addOption(bindSpec(new Option(flags, desc).makeOptionMandatory(), fnOrDef, defVal))
  }
  argument(name: string, desc?: string, fnOrDef?: unknown, defVal?: unknown): this {
    this.registeredArguments.push(bindSpec(new Argument(name, desc), fnOrDef, defVal))
    return this
  }
  arguments(names: string): this {
    for (const p of names.trim().split(/\s+/).filter(Boolean)) this.argument(p)
    return this
  }
  addCommand(cmd: Command, opts?: CommandOptions): this {
    if (opts?.isDefault) this._s.defCmd = cmd._s.name
    if (opts?.hidden || opts?.noHelp) cmd._s.hidden = true
    Object.assign(cmd._s, { out: this._s.out, exitCb: this._s.exitCb })
    this.commands.push(cmd)
    return this
  }
  command(spec: string, descOrOpts?: string | CommandOptions, execOpts?: CommandOptions): Command {
    const t = spec.trim()
    const sp = t.indexOf(' ')
    const cmd = new Command(sp < 0 ? t : t.slice(0, sp))
    if (sp >= 0) cmd.arguments(t.slice(sp + 1))
    if (typeof descOrOpts === 'string')
      return this.addCommand(cmd.description(descOrOpts) as Command, execOpts)
    this.addCommand(cmd, descOrOpts)
    return cmd
  }
  action(fn: (...args: unknown[]) => unknown): this {
    this._s.action = fn
    return this
  }
  opts(): Record<string, unknown> {
    return { ...this._s.opts }
  }
  optsWithGlobals(): Record<string, unknown> {
    return { ...this._s.globals, ...this._s.opts }
  }
  getOptionValue(key: string): unknown {
    return this._s.opts[key]
  }
  setOptionValue(key: string, val: unknown): this {
    this._s.opts[key] = val
    return this
  }
  helpInformation(): string {
    const fmtArgs = (list: Argument[]) =>
      list
        .map(
          (a) =>
            `${a.required ? '<' : '['}${a._name}${a.variadic ? '...' : ''}${a.required ? '>' : ']'}`,
        )
        .join(' ')
    const head = [
      `Usage: ${this._s.name || 'program'}`,
      this.options.length || this._s.helpFlags !== false ? '[options]' : '',
      this.commands.length ? '[command]' : '',
      fmtArgs(this.registeredArguments),
    ].filter(Boolean)
    const lines = [head.join(' '), ...(this._s.desc ? ['', this._s.desc] : [])]
    const optRows: Array<[string, string]> = this.options
      .filter((o) => !o.hidden)
      .map((o) => [
        o.flags,
        o.defaultValue !== undefined
          ? `${o.description} (default: ${JSON.stringify(o.defaultValue)})`
          : o.description,
      ])
    if (this._s.helpFlags !== false) optRows.push([this._s.helpFlags, this._s.helpDesc])
    const cmdRows: Array<[string, string]> = this.commands
      .filter((c) => !c._s.hidden)
      .map((c) => [
        [c._s.name, c.options.length ? '[options]' : '', fmtArgs(c.registeredArguments)]
          .filter(Boolean)
          .join(' '),
        c._s.desc,
      ])
    if (cmdRows.length) cmdRows.push(['help [command]', 'display help for command'])
    const pad =
      Math.max(0, ...optRows.map((r) => r[0].length), ...cmdRows.map((r) => r[0].length)) + 2
    if (optRows.length)
      lines.push('', 'Options:', ...optRows.map((r) => `  ${r[0].padEnd(pad)}${r[1]}`.trimEnd()))
    if (cmdRows.length)
      lines.push('', 'Commands:', ...cmdRows.map((r) => `  ${r[0].padEnd(pad)}${r[1]}`.trimEnd()))
    return `${lines.join('\n')}\n`
  }
  parse(argv?: readonly string[], opts?: ParseOptions): this {
    execCmd(this, sliceArgv(this, argv, opts), {})
    return this
  }
  async parseAsync(argv?: readonly string[], opts?: ParseOptions): Promise<this> {
    await execCmd(this, sliceArgv(this, argv, opts), {})
    return this
  }
}

export const createCommand = (name?: string): Command => new Command(name)
export const createOption = (flags: string, desc?: string): Option => new Option(flags, desc)
export const createArgument = (name: string, desc?: string): Argument => new Argument(name, desc)
export const program = new Command()
export default Object.assign(
  { program, Command, Option, Argument, CommanderError, InvalidArgumentError },
  { createCommand, createOption, createArgument },
)
