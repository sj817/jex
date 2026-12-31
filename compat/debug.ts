interface DebugInstance {
  (...args: unknown[]): void
  namespace: string
  enabled: boolean
  extend(sub: string, delimiter?: string): DebugInstance
  destroy(): boolean
}

interface DebugFactory {
  (ns: string): DebugInstance
  enabled(name: string): boolean
  enable(namespaces: string): void
  disable(): string
  coerce<T>(val: T): T
  formatters: Record<string, (v: unknown) => string>
  names: RegExp[]
  skips: RegExp[]
  humanize(ms: number): string
}

let activeNamespaces = ''
const names: RegExp[] = []
const skips: RegExp[] = []

function patternToRegex(pat: string): RegExp {
  const escaped = pat.replace(/[.+?^${}()|[\]\\]/g, '\\$&').replace(/\*/g, '.*?')
  return new RegExp(`^${escaped}$`)
}

export function enable(namespaces: string): void {
  activeNamespaces = namespaces || ''
  names.length = 0
  skips.length = 0
  for (const part of activeNamespaces.split(/[\s,]+/)) {
    if (!part) {
      continue
    }
    if (part.startsWith('-')) {
      skips.push(patternToRegex(part.slice(1)))
    } else {
      names.push(patternToRegex(part))
    }
  }
}

export function disable(): string {
  const prev = activeNamespaces
  enable('')
  return prev
}

export function enabled(name: string): boolean {
  if (name.endsWith('*')) {
    return true
  }
  for (const re of skips) {
    if (re.test(name)) {
      return false
    }
  }
  for (const re of names) {
    if (re.test(name)) {
      return true
    }
  }
  return false
}

export function coerce<T>(val: T): T {
  if (val instanceof Error) {
    return (val.stack || val.message) as unknown as T
  }
  return val
}

function createDebug(ns: string): DebugInstance {
  const state = { enabled: enabled(ns) }
  function dbg(...args: unknown[]): void {
    if (!state.enabled) {
      return
    }
    console.error(ns, ...args)
  }
  const inst = dbg as unknown as DebugInstance
  inst.namespace = ns
  Object.defineProperty(inst, 'enabled', {
    configurable: true,
    enumerable: true,
    get() {
      return state.enabled
    },
    set(v: boolean) {
      state.enabled = Boolean(v)
    },
  })
  inst.extend = (sub: string, delimiter = ':'): DebugInstance =>
    createDebug(`${ns}${delimiter}${sub}`)
  inst.destroy = (): boolean => true
  return inst
}

const initDebug = process.env.DEBUG
if (initDebug) {
  enable(initDebug)
}

const factory = createDebug as unknown as DebugFactory
factory.enabled = enabled
factory.enable = enable
factory.disable = disable
factory.coerce = coerce
factory.formatters = {}
factory.names = names
factory.skips = skips
factory.humanize = (ms: number) => `${ms}ms`

export default createDebug
