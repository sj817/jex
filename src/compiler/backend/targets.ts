export type TargetOs = 'windows' | 'linux' | 'darwin' | 'other'

export type ResolvedTarget = {
  raw: string
  triple: string
  os: TargetOs
  arch: string
  suffix: string
  isNative: boolean
}

const TARGET_ALIASES: Record<string, string> = {
  'windows-x64': 'x86_64-windows-gnu',
  'win32-x64': 'x86_64-windows-gnu',
  'win-x64': 'x86_64-windows-gnu',
  'linux-x64': 'x86_64-linux-musl',
  'linux-arm64': 'aarch64-linux-musl',
  'macos-arm64': 'aarch64-macos',
  'darwin-arm64': 'aarch64-macos',
}

const HOST_OS_MAP: Record<string, TargetOs> = {
  win32: 'windows',
  linux: 'linux',
  darwin: 'darwin',
}

const HOST_ARCH_MAP: Record<string, string> = {
  x64: 'x86_64',
  arm64: 'aarch64',
  ia32: 'x86',
}

function hostTriple(): string {
  const arch = HOST_ARCH_MAP[process.arch] ?? process.arch
  if (process.platform === 'win32') {
    return `${arch}-windows-gnu`
  }
  if (process.platform === 'linux') {
    return `${arch}-linux-musl`
  }
  if (process.platform === 'darwin') {
    return `${arch}-macos`
  }
  return `${arch}-${process.platform}`
}

function detectOs(osPart: string): TargetOs {
  const low = osPart.toLowerCase()
  if (low === 'windows' || low === 'win32' || low === 'win') {
    return 'windows'
  }
  if (low === 'linux') {
    return 'linux'
  }
  if (low === 'macos' || low === 'darwin') {
    return 'darwin'
  }
  return 'other'
}

export function resolveTarget(spec?: string): ResolvedTarget {
  const raw = (spec ?? 'native').trim()
  const host = hostTriple()
  const hostOs: TargetOs = HOST_OS_MAP[process.platform] ?? 'other'
  const hostArch = HOST_ARCH_MAP[process.arch] ?? process.arch

  if (!raw || raw.toLowerCase() === 'native') {
    return {
      raw: raw || 'native',
      triple: host,
      os: hostOs,
      arch: hostArch,
      suffix: hostOs === 'windows' ? '.exe' : '',
      isNative: true,
    }
  }

  const normalized = raw.toLowerCase()
  const triple = TARGET_ALIASES[normalized] ?? raw
  if (!/^[a-zA-Z0-9_]+-[a-zA-Z0-9_]+(?:-[a-zA-Z0-9_.]+)?$/.test(triple)) {
    throw Error(
      `invalid target "${raw}". Expected native, windows-x64, linux-x64, linux-arm64, macos-arm64, or a Zig target triple (e.g. x86_64-linux-gnu)`,
    )
  }

  const [arch, osPart] = triple.split('-')
  const os = detectOs(osPart)
  const suffix = os === 'windows' ? '.exe' : ''
  const isNative = triple.toLowerCase() === host.toLowerCase()

  return {
    raw,
    triple,
    os,
    arch,
    suffix,
    isNative,
  }
}
