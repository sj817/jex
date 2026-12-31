interface ProxyRequest {
  socket?: { remoteAddress?: string }
  connection?: { remoteAddress?: string }
  headers?: Record<string, string | string[] | undefined>
}

type TrustFn = (addr: string, hopIndex: number) => boolean
type TrustInput = boolean | number | string | readonly string[] | TrustFn

interface ProxyAddrFn {
  (req: ProxyRequest, trust?: TrustInput): string
  all: typeof all
  compile: typeof compile
}

function normalizeIp(addr: string): string {
  const trimmed = addr.trim()
  return trimmed.startsWith('::ffff:') ? trimmed.slice(7) : trimmed
}

function isLoopback(addr: string): boolean {
  const ip = normalizeIp(addr)
  return ip === '::1' || ip === '127.0.0.1' || ip.startsWith('127.')
}

function isLinkLocal(addr: string): boolean {
  const ip = normalizeIp(addr).toLowerCase()
  return ip.startsWith('169.254.') || ip.startsWith('fe80:')
}

function isUniqueLocal(addr: string): boolean {
  const ip = normalizeIp(addr).toLowerCase()
  if (
    ip.startsWith('10.') ||
    ip.startsWith('192.168.') ||
    ip.startsWith('fc') ||
    ip.startsWith('fd')
  ) {
    return true
  }
  if (ip.startsWith('172.')) {
    const second = Number(ip.split('.')[1])
    return second >= 16 && second <= 31
  }
  return false
}

function matchRule(addr: string, rule: string): boolean {
  const low = rule.trim().toLowerCase()
  if (low === 'loopback') {
    return isLoopback(addr)
  }
  if (low === 'linklocal') {
    return isLinkLocal(addr)
  }
  if (low === 'uniquelocal') {
    return isUniqueLocal(addr)
  }
  return normalizeIp(addr).toLowerCase() === normalizeIp(low)
}

export function compile(val: TrustInput): TrustFn {
  if (typeof val === 'function') {
    return val
  }
  if (val === true) {
    return () => true
  }
  if (val === false || val === undefined) {
    return () => false
  }
  if (typeof val === 'number') {
    return (_addr: string, i: number) => i < val
  }
  const rules = Array.isArray(val)
    ? [...val]
    : String(val)
        .split(',')
        .map((s) => s.trim())
  return (addr: string) => rules.some((r) => Boolean(r) && matchRule(addr, r))
}

function forwardedAddrs(req: ProxyRequest): string[] {
  const raw = req?.headers?.['x-forwarded-for']
  const str = Array.isArray(raw) ? raw.join(',') : raw
  if (!str) {
    return []
  }
  return str
    .split(',')
    .map((s) => s.trim())
    .filter(Boolean)
    .reverse()
}

export function all(req: ProxyRequest, trust?: TrustInput): string[] {
  const remote = req?.socket?.remoteAddress || req?.connection?.remoteAddress || '127.0.0.1'
  const chain = [remote, ...forwardedAddrs(req)]
  if (trust === undefined) {
    return chain
  }
  const check = compile(trust)
  const out: string[] = [chain[0]]
  for (let i = 0; i < chain.length - 1; i++) {
    if (!check(chain[i], i)) {
      break
    }
    out.push(chain[i + 1])
  }
  return out
}

function proxyaddr(req: ProxyRequest, trust?: TrustInput): string {
  const addrs = all(req, trust)
  return addrs[addrs.length - 1]
}

const fn = proxyaddr as unknown as ProxyAddrFn
fn.all = all
fn.compile = compile

export default proxyaddr
