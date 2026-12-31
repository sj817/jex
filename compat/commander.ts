import {
  type CmdState,
  defErr,
  defExit,
  defFmt,
  defOut,
  execCmd,
  type HookListener,
  sliceArgv,
} from './commander-exec.ts'
import {
  Argument,
  bindSpec,
  CommanderError,
  type CommandOptions,
  type HookEvent,
  InvalidArgumentError,
  Option,
  type OutputConfiguration,
  type ParseOptions,
} from './commander-options.ts'

export type { HookListener } from './commander-exec.ts'
export {
  type ArgParserFn,
  Argument,
  CommanderError,
  type CommandOptions,
  type HookEvent,
  InvalidArgumentError,
  Option,
  type OutputConfiguration,
  type ParseOptions,
} from './commander-options.ts'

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
    if (s === undefined) {
      return this._s.name
    }

    this._s.name = s
    return this
  }
  description(s?: string): this | string {
    if (s === undefined) {
      return this._s.desc
    }

    this._s.desc = s
    return this
  }
  version(str?: string, flags?: string, desc?: string): this | string | undefined {
    if (str === undefined) {
      return this._s.ver
    }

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
    if (flags === false || typeof flags === 'string') {
      this._s.helpFlags = flags
    }
    if (desc !== undefined) {
      this._s.helpDesc = desc
    }

    return this
  }
  configureOutput(cfg?: OutputConfiguration): this | OutputConfiguration {
    if (cfg === undefined) {
      return this._s.out
    }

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
    if (opt.defaultValue !== undefined) {
      this._s.opts[a] = opt.defaultValue
    } else if (opt.negate && !this.options.some((o) => !o.negate && o.attributeName() === a)) {
      this._s.opts[a] = true
    }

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
    for (const p of names.trim().split(/\s+/).filter(Boolean)) {
      this.argument(p)
    }
    return this
  }
  addCommand(cmd: Command, opts?: CommandOptions): this {
    if (opts?.isDefault) {
      this._s.defCmd = cmd._s.name
    }

    if (opts?.hidden || opts?.noHelp) {
      cmd._s.hidden = true
    }
    Object.assign(cmd._s, { out: this._s.out, exitCb: this._s.exitCb })
    this.commands.push(cmd)
    return this
  }
  command(spec: string, descOrOpts?: string | CommandOptions, execOpts?: CommandOptions): Command {
    const t = spec.trim()
    const sp = t.indexOf(' ')
    const cmd = new Command(sp < 0 ? t : t.slice(0, sp))
    if (sp >= 0) {
      cmd.arguments(t.slice(sp + 1))
    }

    if (typeof descOrOpts === 'string') {
      return this.addCommand(cmd.description(descOrOpts) as Command, execOpts)
    }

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
    if (this._s.helpFlags !== false) {
      optRows.push([this._s.helpFlags, this._s.helpDesc])
    }
    const cmdRows: Array<[string, string]> = this.commands
      .filter((c) => !c._s.hidden)
      .map((c) => [
        [c._s.name, c.options.length ? '[options]' : '', fmtArgs(c.registeredArguments)]
          .filter(Boolean)
          .join(' '),
        c._s.desc,
      ])
    if (cmdRows.length) {
      cmdRows.push(['help [command]', 'display help for command'])
    }

    const pad =
      Math.max(0, ...optRows.map((r) => r[0].length), ...cmdRows.map((r) => r[0].length)) + 2
    if (optRows.length) {
      lines.push('', 'Options:', ...optRows.map((r) => `  ${r[0].padEnd(pad)}${r[1]}`.trimEnd()))
    }

    if (cmdRows.length) {
      lines.push('', 'Commands:', ...cmdRows.map((r) => `  ${r[0].padEnd(pad)}${r[1]}`.trimEnd()))
    }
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
