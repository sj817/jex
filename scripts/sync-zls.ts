import { existsSync, mkdirSync, readdirSync, readFileSync, writeFileSync } from 'node:fs'
import { dirname, join, relative, resolve } from 'node:path'

const root = resolve(process.argv[2] ?? join(import.meta.dirname, '..'))
const rtRoot = join(root, 'src', 'runtime')
const codegenRtPath = join(root, 'src', 'compiler', 'backend', 'codegen-rt.zig')
const hubPath = join(rtRoot, 'rt-zls-hub.zig')
const ZLS_BEGIN = '// @jex-zls:begin'
const ZLS_END = '// @jex-zls:end'
const NL = String.fromCharCode(10)
const CRNL = String.fromCharCode(13, 10)

type Decl = {
  name: string
  kind: 'const' | 'var' | 'fn'
  ownerRel: string
  lineIdx: number
  isPub: boolean
  rawLine: string
}

function toPosix(p: string): string {
  return p.replaceAll(String.fromCharCode(92), '/')
}

function readLf(file: string): string {
  return readFileSync(file, 'utf8').replaceAll(CRNL, NL)
}

function stripZlsBlock(content: string): string {
  const start = content.indexOf(ZLS_BEGIN)
  if (start === -1) {
    return content
  }

  const end = content.indexOf(ZLS_END, start)
  if (end === -1) {
    return content
  }

  let after = end + ZLS_END.length
  if (content[after] === NL) {
    after++
  }
  return content.slice(0, start) + content.slice(after)
}

function walkRuntimeZig(dir: string, out: string[] = []): string[] {
  if (!existsSync(dir)) {
    return out
  }
  for (const entry of readdirSync(dir, { withFileTypes: true })) {
    const full = join(dir, entry.name)
    if (entry.isDirectory()) {
      walkRuntimeZig(full, out)
    } else if (
      entry.isFile() &&
      entry.name.endsWith('.zig') &&
      entry.name !== 'rt-zls-hub.zig' &&
      entry.name !== 'rt-embed.zig' &&
      entry.name !== 'value-nanbox.zig' &&
      entry.name !== 'value-nanbox-str.zig' &&
      entry.name !== 'value-nanbox-ops.zig'
    ) {
      out.push(full)
    }
  }
  return out.sort()
}

function stripCommentsAndStrings(src: string): string {
  const out: string[] = []
  let i = 0
  while (i < src.length) {
    const c = src[i]
    const n = src[i + 1]
    if (c === '/' && n === '/') {
      while (i < src.length && src[i] !== NL) {
        i++
      }
      continue
    }
    if (c === String.fromCharCode(92) && n === String.fromCharCode(92)) {
      while (i < src.length && src[i] !== NL) {
        i++
      }
      continue
    }
    if (c === '"') {
      i++
      while (i < src.length && src[i] !== '"') {
        if (src[i] === String.fromCharCode(92)) {
          i++
        }
        i++
      }
      i++
      out.push(' ')
      continue
    }
    if (c === "'") {
      i++
      while (i < src.length && src[i] !== "'") {
        if (src[i] === String.fromCharCode(92)) {
          i++
        }
        i++
      }
      i++
      out.push(' ')
      continue
    }
    out.push(c)
    i++
  }
  return out.join('')
}

function extractIdentifiers(src: string): Set<string> {
  const clean = stripCommentsAndStrings(src)
  const ids = new Set<string>()
  const re = /\b([A-Za-z_][A-Za-z0-9_]*)\b/g
  let m: RegExpExecArray | null = re.exec(clean)
  while (m) {
    ids.add(m[1])
    m = re.exec(clean)
  }
  return ids
}

function parseTopLevelDecls(rel: string, content: string): Decl[] {
  const decls: Decl[] = []
  const lines = content.split(NL)
  for (let i = 0; i < lines.length; i++) {
    const m = /^(pub\s+)?(?:inline\s+)?(const|var|fn)\s+([A-Za-z_][A-Za-z0-9_]*)\b/.exec(lines[i])
    if (!m) {
      continue
    }
    decls.push({
      name: m[3],
      kind: m[2] as 'const' | 'var' | 'fn',
      ownerRel: rel,
      lineIdx: i,
      isPub: Boolean(m[1]),
      rawLine: lines[i],
    })
  }
  return decls
}

function extractFeatureNames(): string[] {
  if (!existsSync(codegenRtPath)) {
    return []
  }
  const text = readLf(codegenRtPath)
  const m = /pub const Features = struct \{([\s\S]*?)\n\s*pub fn fromJson/.exec(text)
  if (!m) {
    return []
  }
  const names: string[] = []
  for (const line of m[1].split(NL)) {
    const fm = /^\s*([A-Za-z_][A-Za-z0-9_]*)\s*:\s*bool/.exec(line)
    if (fm) {
      names.push(fm[1])
    }
  }
  return names
}

function patchCodegenRt(): void {
  if (!existsSync(codegenRtPath)) {
    return
  }
  let text = readLf(codegenRtPath)
  const helper = [
    'fn emitFragment(out: *std.Io.Writer, raw: []const u8) WriteError!void {',
    '    const begin = std.mem.indexOf(u8, raw, "// @jex-zls:begin") orelse return out.writeAll(raw);',
    '    const end_marker = std.mem.indexOfPos(u8, raw, begin, "// @jex-zls:end") orelse return out.writeAll(raw);',
    '    var after = end_marker + "// @jex-zls:end".len;',
    '    if (after < raw.len and raw[after] == 10) after += 1;',
    '    try out.writeAll(raw[0..begin]);',
    '    try out.writeAll(raw[after..]);',
    '}',
  ].join(NL)

  if (!text.includes('fn emitFragment(')) {
    text = text.replace('pub fn emitRuntime(', `${helper}${NL}${NL}pub fn emitRuntime(`)
  }
  text = text.replaceAll('out.writeAll(rt_embed.read(', 'emitFragment(out, rt_embed.read(')
  text = text
    .split(NL)
    .map((line) =>
      line.includes('out.writeAll(') && line.includes('rt_embed.read(')
        ? line.replace('out.writeAll(', 'emitFragment(out, ')
        : line,
    )
    .join(NL)
  writeFileSync(codegenRtPath, text, 'utf8')
}

function varStubLine(decl: Decl): string {
  const clean = decl.rawLine.replace(/^pub\s+/, '').trim()
  return clean
}

function buildHubContent(
  crossDecls: Decl[],
  featureNames: string[],
  hasCoreRuntime: boolean,
): string {
  const lines: string[] = [
    '// Auto-generated by scripts/sync-zls.ts for VS Code ZLS and `zig build check`.',
    'pub const std = @import("std");',
    'pub const use_arc: bool = true;',
    'pub const report_memory: bool = true;',
    hasCoreRuntime ? 'pub const globals: []?@import("core/runtime.zig").V = &.{};' : '',
    'pub const FnMeta = struct { name: []const u8, file: []const u8, line: u32 };',
    'pub const fn_meta: []const FnMeta = &.{};',
    hasCoreRuntime ? 'pub fn entry() @import("core/runtime.zig").V { return .undef; }' : '',
    'pub const RegexAotResult = enum { matched, missed, fallback_utf8 };',
    'pub fn jex_re_aot_dispatch(_: usize, _: []const u8, _: usize, _: bool, _: []isize) RegexAotResult { return .fallback_utf8; }',
    `pub const feat = struct { ${featureNames.map((n) => `pub const ${n} = true;`).join(' ')} };`,
  ].filter(Boolean)

  const exported = new Set<string>([
    'std',
    'use_arc',
    'report_memory',
    'globals',
    'feat',
    'fn_meta',
    'entry',
    'FnMeta',
    'RegexAotResult',
    'jex_re_aot_dispatch',
  ])

  for (const d of crossDecls) {
    if (d.kind === 'var' || exported.has(d.name)) {
      continue
    }
    exported.add(d.name)
    lines.push(`pub const ${d.name} = @import("${d.ownerRel}").${d.name};`)
  }
  return `${lines.join(NL)}${NL}`
}

function injectZlsBlock(
  fileAbs: string,
  stripped: string,
  neededConsts: string[],
  neededVars: Decl[],
  needsStd: boolean,
  needsAppGlobals: boolean,
): string {
  const hubRel = toPosix(relative(dirname(fileAbs), hubPath))
  const block: string[] = [ZLS_BEGIN, `const _zls = @import("${hubRel}");`]
  if (needsStd) {
    block.push('const std = _zls.std;')
  }

  if (needsAppGlobals) {
    for (const g of [
      'use_arc',
      'report_memory',
      'feat',
      'globals',
      'fn_meta',
      'entry',
      'RegexAotResult',
      'jex_re_aot_dispatch',
    ]) {
      if (neededConsts.includes(g)) {
        block.push(`const ${g} = _zls.${g};`)
      }
    }
  }

  for (const name of neededConsts) {
    if (
      [
        'std',
        'use_arc',
        'report_memory',
        'feat',
        'globals',
        'fn_meta',
        'entry',
        'RegexAotResult',
        'jex_re_aot_dispatch',
      ].includes(name)
    ) {
      continue
    }
    block.push(`const ${name} = _zls.${name};`)
  }

  const varText = neededVars.map((v) => varStubLine(v)).join(' ')
  const hasStd = needsStd || block.some((l) => l.startsWith('const std ='))
  if (!hasStd && /\bstd\b/.test(varText) && !/^(?:pub\s+)?const\s+std\s*=/m.test(stripped)) {
    block.push('const std = _zls.std;')
  }
  const hasV = neededConsts.includes('V') || block.some((l) => l.startsWith('const V ='))
  if (!hasV && /\bV\b/.test(varText) && !/^(?:pub\s+)?const\s+V\b/m.test(stripped)) {
    block.push('const V = _zls.V;')
  }
  for (const vd of neededVars) {
    block.push(varStubLine(vd))
  }
  block.push(ZLS_END)

  const blockText = `${block.join(NL)}${NL}`
  const lines = stripped.split(NL)
  let insertAt = 0
  while (insertAt < lines.length && lines[insertAt].startsWith('//')) {
    insertAt++
  }
  if (insertAt < lines.length && /^const std = @import\("std"\);/.test(lines[insertAt])) {
    insertAt++
  }
  lines.splice(insertAt, 0, blockText.trimEnd())
  return lines.join(NL)
}

function main(): void {
  const files = walkRuntimeZig(rtRoot)
  if (files.length === 0) {
    console.log('sync-zls: no runtime .zig files found under src/runtime/')
    return
  }
  patchCodegenRt()
  const rawMap = new Map<string, string>()
  const relMap = new Map<string, string>()
  const declByName = new Map<string, Decl>()
  const fileDecls = new Map<string, Decl[]>()
  const fileIds = new Map<string, Set<string>>()
  const localNames = new Map<string, Set<string>>()

  for (const f of files) {
    const rel = toPosix(relative(rtRoot, f))
    const stripped = stripZlsBlock(readLf(f))
    rawMap.set(f, stripped)
    relMap.set(f, rel)
    const decls = parseTopLevelDecls(rel, stripped)
    fileDecls.set(f, decls)
    const locals = new Set<string>()
    for (const d of decls) {
      locals.add(d.name)
      if (!declByName.has(d.name)) {
        declByName.set(d.name, d)
      }
    }
    localNames.set(f, locals)
    fileIds.set(f, extractIdentifiers(stripped))
  }

  if (!declByName.has('ValueNanbox')) {
    declByName.set('ValueNanbox', {
      name: 'ValueNanbox',
      kind: 'const',
      ownerRel: 'core/value-nanbox.zig',
      lineIdx: 0,
      isPub: true,
      rawLine: '',
    })
  }

  const crossNames = new Set<string>()
  const appGlobals = [
    'use_arc',
    'report_memory',
    'feat',
    'globals',
    'fn_meta',
    'entry',
    'RegexAotResult',
    'jex_re_aot_dispatch',
  ]
  for (const f of files) {
    const locals = localNames.get(f) ?? new Set<string>()
    const ids = fileIds.get(f) ?? new Set<string>()
    for (const id of ids) {
      if (locals.has(id)) {
        continue
      }
      if (declByName.has(id)) {
        crossNames.add(id)
      }
    }
  }

  const crossDecls = [...crossNames]
    .map((n) => declByName.get(n) as Decl)
    .sort((a, b) => a.ownerRel.localeCompare(b.ownerRel) || a.name.localeCompare(b.name))
  const featureNames = extractFeatureNames()
  const hasCoreRuntime = files.some((f) => relMap.get(f) === 'core/runtime.zig')
  mkdirSync(rtRoot, { recursive: true })
  writeFileSync(hubPath, buildHubContent(crossDecls, featureNames, hasCoreRuntime), 'utf8')

  let updated = 0
  for (const f of files) {
    const rel = relMap.get(f) ?? ''
    const orig = rawMap.get(f) ?? ''
    const lines = orig.split(NL)
    for (const d of fileDecls.get(f) ?? []) {
      if (crossNames.has(d.name) && !d.isPub) {
        lines[d.lineIdx] = `pub ${lines[d.lineIdx]}`
      }
    }
    const pubFixed = lines.join(NL)
    const locals = localNames.get(f) ?? new Set<string>()
    const ids = fileIds.get(f) ?? new Set<string>()
    const neededConsts: string[] = []
    const neededVars: Decl[] = []
    const needsStd =
      ids.has('std') && !locals.has('std') && !/^(?:pub\s+)?const\s+std\s*=/m.test(pubFixed)
    let needsAppGlobals = false
    for (const id of [...ids].sort()) {
      if (locals.has(id) || id === 'std') {
        continue
      }
      if (appGlobals.includes(id)) {
        neededConsts.push(id)
        needsAppGlobals = true
        continue
      }
      const d = declByName.get(id)
      const hasNestedConst = new RegExp(`^    (?:pub )?const ${id}[ =:]`, 'm').test(pubFixed)
      if (!d || d.ownerRel === rel || (d.kind !== 'var' && hasNestedConst)) {
        continue
      }
      if (d.kind === 'var') {
        const strippedBody = stripCommentsAndStrings(pubFixed)
        const inFnParam = new RegExp(`fn\\s+\\w+\\s*\\([^)]*\\b${id}\\s*:`).test(strippedBody)
        if (inFnParam) {
          continue
        }
        neededVars.push(d)
      } else {
        neededConsts.push(id)
      }
    }
    const finalText = injectZlsBlock(
      f,
      pubFixed,
      neededConsts,
      neededVars,
      needsStd,
      needsAppGlobals,
    )
    if (finalText !== readLf(f)) {
      writeFileSync(f, finalText, 'utf8')
      updated++
    }
  }

  console.log(
    `sync-zls: indexed ${files.length} files, ${crossDecls.length} cross-file symbols, updated ${updated} files`,
  )
}

main()
