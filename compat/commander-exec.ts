import { basename } from 'node:path'
import type { Command } from './commander.ts'
import {
  type Argument,
  CommanderError,
  type Option,
  type OutputConfiguration,
  type ParseOptions,
  splitFlags,
} from './commander-options.ts'

export type HookListener = (thisCommand: Command, actionCommand: Command) => unknown

export const defOut = (s: string) => void process.stdout.write(s)
export const defErr = (s: string) => void process.stderr.write(s)

export const defFmt = (s: string, w: (x: string) => void) => w(s)
export const defExit = (err: CommanderError): never => {
  throw err
}

export type CmdState = {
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
  if (c._s.exitCb) {
    c._s.exitCb(new CommanderError(code, id, msg))
  }
  process.exit(code)
  throw new CommanderError(code, id, msg)
}

function fail(c: Command, id: string, msg: string): never {
  c._s.out.outputError(`${msg}\n`, c._s.out.writeErr)
  return exitCmd(c, 1, id, msg)
}

function coerce(c: Command, raw: string, prev: unknown, spec: Option | Argument, pre: string) {
  if (spec.argChoices && !spec.argChoices.includes(raw)) {
    fail(
      c,
      'commander.invalidArgument',
      `${pre} Allowed choices are ${spec.argChoices.join(', ')}.`,
    )
  }

  if (!spec.parseArg) {
    return raw
  }
  try {
    return spec.parseArg(raw, prev)
  } catch (e) {
    if (e instanceof CommanderError) {
      fail(c, e.code, `${pre} ${e.message}`)
    }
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
    if (!opt.parseArg && opt.variadic) {
      v = prev === opt.defaultValue || !Array.isArray(prev) ? [v] : [...prev, v]
    }
    c._s.opts[attr] = v
  } else {
    if (opt.negate) {
      c._s.opts[attr] = false
    } else if (opt.isBoolean() || opt.optional) {
      c._s.opts[attr] = true
    } else {
      c._s.opts[attr] = ''
    }
  }
}

function takeOpt(c: Command, opt: Option, inl: string | null, toks: readonly string[], i: number) {
  if (inl !== null) {
    applyOpt(c, opt, inl)
    return i
  }
  if (opt.required && i + 1 >= toks.length) {
    fail(c, 'commander.optionMissingArgument', `error: option '${opt.flags}' argument missing`)
  }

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
      if (opt) {
        i = takeOpt(c, opt, eq >= 0 ? t.slice(eq + 1) : null, toks, i)
      } else if (c._s.allowUnknown) {
        ops.push(t)
      } else {
        fail(c, 'commander.unknownOption', `error: unknown option '${flag}'`)
      }
    } else if (t.startsWith('-') && t.length > 1) {
      for (let j = 1; j < t.length; j++) {
        chkHelp(`-${t[j]}`)
        const opt = c.options.find((o) => o.is(`-${t[j]}`))
        if (!opt) {
          if (!c._s.allowUnknown) {
            fail(c, 'commander.unknownOption', `error: unknown option '${t}'`)
          }
          ops.push(t)
          break
        }
        if (opt.required || opt.optional) {
          let inl: string | null = null
          if (j + 1 < t.length) {
            inl = t[j + 1] === '=' ? t.slice(j + 2) : t.slice(j + 1)
          }
          i = takeOpt(c, opt, inl, toks, i)
          break
        }
        applyOpt(c, opt, null)
      }
    } else {
      const sub = !ops.length ? c.commands.find((x) => x._s.name === t) : undefined
      if (sub) {
        return { sub, subArgs: toks.slice(i + 1) }
      }
      ops.push(t)
    }
  }
  c.args = ops
  return null
}

export function execCmd(
  c: Command,
  toks: readonly string[],
  globals: Record<string, unknown>,
): unknown {
  Object.assign(c, { args: [], processedArgs: [] })
  Object.assign(c._s, { globals, opts: {} })
  for (const o of c.options) {
    const a = o.attributeName()
    if (o.defaultValue !== undefined) {
      c._s.opts[a] = o.defaultValue
    } else if (o.negate && !c.options.some((x) => !x.negate && x.attributeName() === a)) {
      c._s.opts[a] = true
    }
    if (o.envVar && process.env[o.envVar] !== undefined) {
      applyOpt(c, o, process.env[o.envVar] ?? null)
    }
  }
  const hit = scanCmd(c, toks)

  const sub =
    hit?.sub ??
    (c._s.defCmd && !c.args.length ? c.commands.find((x) => x._s.name === c._s.defCmd) : undefined)
  for (const o of c.options) {
    if (o.mandatory && c._s.opts[o.attributeName()] === undefined) {
      fail(
        c,
        'commander.missingMandatoryOptionValue',
        `error: required option '${o.flags}' not specified`,
      )
    }
  }
  if (sub) {
    Object.assign(sub._s, { out: c._s.out, exitCb: c._s.exitCb })
    for (const h of c._s.hooks.preSubcommand ?? []) {
      h(c, sub)
    }
    return execCmd(sub, hit ? hit.subArgs : c.args, c.optsWithGlobals())
  }
  if (c.commands.length && c.args.length && !c._s.action) {
    fail(c, 'commander.unknownCommand', `error: unknown command '${c.args[0]}'`)
  }

  const decls = c.registeredArguments
  for (let i = 0; i < decls.length; i++) {
    if (decls[i].required && c.args[i] === undefined) {
      fail(c, 'commander.missingArgument', `error: missing required argument '${decls[i]._name}'`)
    }
  }
  if (
    !c._s.allowExcess &&
    !decls[decls.length - 1]?.variadic &&
    (decls.length > 0 || c._s.action !== null) &&
    c.args.length > decls.length
  ) {
    fail(c, 'commander.excessArguments', 'error: too many arguments')
  }
  c.processedArgs = decls.map((d, idx) => {
    const step = (v: string, p: unknown) =>
      coerce(
        c,
        v,
        p,
        d,
        `error: command-argument value '${v}' is invalid for argument '${d._name}'.`,
      )
    if (!d.variadic) {
      return idx < c.args.length ? step(c.args[idx], d.defaultValue) : d.defaultValue
    }
    if (idx >= c.args.length) {
      return d.defaultValue ?? []
    }
    const rest = c.args.slice(idx)
    return d.parseArg
      ? rest.reduce<unknown>((a, v) => step(v, a), d.defaultValue)
      : rest.map((v) => step(v, undefined))
  })
  if (!c._s.action) {
    return undefined
  }
  for (const h of c._s.hooks.preAction ?? []) {
    h(c, c)
  }

  const res = c._s.action(...c.processedArgs, c.opts(), c)
  if (res && typeof (res as Promise<unknown>).then === 'function') {
    return (res as Promise<unknown>).then(async () => {
      for (const h of c._s.hooks.postAction ?? []) {
        await h(c, c)
      }
    })
  }
  for (const h of c._s.hooks.postAction ?? []) {
    h(c, c)
  }
  return res
}

export function sliceArgv(c: Command, argv?: readonly string[], opts?: ParseOptions): string[] {
  const raw = argv ? [...argv] : [...process.argv]
  c.rawArgs = raw
  const from = opts?.from ?? 'node'
  if (from === 'user') {
    return raw
  }
  if (from === 'electron') {
    return raw.slice((process as unknown as { defaultApp?: boolean }).defaultApp ? 2 : 1)
  }
  if (!c._s.name && raw[1]) {
    c._s.name = basename(raw[1]).replace(/\.[cm]?[jt]s$/i, '')
  }
  return raw.slice(2)
}
