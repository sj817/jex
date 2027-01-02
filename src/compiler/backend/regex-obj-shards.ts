export const DEFAULT_REGEX_AOT_SHARD_MIN_BYTES = 393216
export const DEFAULT_REGEX_AOT_SHARD_TARGET_BYTES = 262144

export type RegexShardUnit = {
  name: string
  source: string
}

const NL = String.fromCharCode(10)
const BS = String.fromCharCode(92)

function skipStringLiteral(src: string, start: number): number {
  const quote = src[start]
  let i = start + 1
  while (i < src.length) {
    if (src[i] === BS) {
      i += 2
      continue
    }
    if (src[i] === quote) {
      return i + 1
    }
    i++
  }
  return i
}

function skipLineComment(src: string, start: number): number {
  const nl = src.indexOf(NL, start)
  return nl >= 0 ? nl + 1 : src.length
}

function splitTopLevelDecls(src: string): string[] {
  const decls: string[] = []
  let start = 0
  let depth = 0
  let i = 0
  while (i < src.length) {
    const ch = src[i]
    if (ch === '/' && src[i + 1] === '/') {
      i = skipLineComment(src, i)
      continue
    }
    if (ch === '"' || ch === "'") {
      i = skipStringLiteral(src, i)
      continue
    }
    if (ch === '{') {
      depth++
      i++
      continue
    }
    if (ch === '}') {
      depth = Math.max(0, depth - 1)
      i++
      if (depth === 0) {
        let j = i
        while (j < src.length && (src[j] === ' ' || src[j] === '\t')) {
          j++
        }
        if (src[j] === ';') {
          i = j + 1
        }
        const chunk = src.slice(start, i).trim()
        if (chunk.length > 0) {
          decls.push(chunk)
        }
        start = i
      }
      continue
    }
    if (ch === ';' && depth === 0) {
      const chunk = src.slice(start, i + 1).trim()
      if (chunk.length > 0) {
        decls.push(chunk)
      }
      start = i + 1
    }
    i++
  }
  const tail = src.slice(start).trim()
  if (tail.length > 0) {
    decls.push(tail)
  }
  return decls
}

function parseRegexId(decl: string): string | null {
  const m = new RegExp(`jex_re_aot_(?:c_)?(${BS}d+)(?:_|${BS}b)`).exec(decl)
  return m ? m[1] : null
}

function isDispatchDecl(decl: string): boolean {
  return (
    decl.includes('fn jex_re_aot_dispatch(') ||
    decl.includes('fn jex_re_aot_c_dispatch(') ||
    decl.includes('fn jex_re_aot_c_lookup(') ||
    decl.includes('fn jex_re_aot_lookup(') ||
    new RegExp(`^pub${BS}s+const${BS}s+JexReAotFastFn${BS}b`).test(decl)
  )
}

function rewriteDispatchUnit(
  dispatchDecls: string[],
  exportedIds: Set<string>,
  allExecIds: Set<string>,
): string {
  const cLookup = dispatchDecls.find((d) => d.includes('fn jex_re_aot_c_lookup('))
  const dispatchDecl = dispatchDecls.find((d) => d.includes('fn jex_re_aot_dispatch(')) ?? ''
  const idRx = new RegExp(`(${BS}d+)${BS}s*=>${BS}s*jex_re_aot_(${BS}d+)_exec${BS}(`, 'g')
  const arms: string[] = []
  const needed = new Set<string>()
  for (const m of dispatchDecl.matchAll(idRx)) {
    const id = m[2]
    needed.add(id)
    arms.push(`        ${m[1]} => jex_re_aot_c_${id}_exec(p, l, f, a, cp, cl),`)
  }
  const externs: string[] = []
  for (const id of needed) {
    if (!exportedIds.has(id) && !allExecIds.has(id)) {
      continue
    }
    externs.push(
      `extern fn jex_re_aot_c_${id}_exec(p:[*]const u8,l:usize,f:usize,a:bool,cp:[*]isize,cl:usize) u8;`,
    )
  }
  const parts = [
    'const std = @import("std");',
    ...externs,
    'export fn jex_re_aot_c_dispatch(id:usize,p:[*]const u8,l:usize,f:usize,a:bool,cp:[*]isize,cl:usize) u8 {',
    '    return switch (id) {',
    ...arms,
    '        else => 2,',
    '    };',
    '}',
  ]
  if (cLookup) {
    parts.push(cLookup)
  }
  return `${parts.join(NL)}${NL}`
}

export function splitCompactedRegexIntoShards(
  compactedRe: string,
  minBytes = DEFAULT_REGEX_AOT_SHARD_MIN_BYTES,
  targetBytes = DEFAULT_REGEX_AOT_SHARD_TARGET_BYTES,
): RegexShardUnit[] | null {
  if (compactedRe.length < minBytes) {
    return null
  }
  const decls = splitTopLevelDecls(compactedRe)
  const prelude: string[] = ['const std = @import("std");']
  const groups = new Map<string, string[]>()
  const dispatchDecls: string[] = []
  const exportedExecIds = new Set<string>()
  const allExecIds = new Set<string>()

  for (const decl of decls) {
    if (new RegExp(`^const${BS}s+std${BS}s*=${BS}s*@import${BS}("std"${BS});`).test(decl)) {
      continue
    }
    if (isDispatchDecl(decl)) {
      dispatchDecls.push(decl)
      continue
    }
    const id = parseRegexId(decl)
    if (id !== null) {
      let bucket = groups.get(id)
      if (!bucket) {
        bucket = []
        groups.set(id, bucket)
      }
      bucket.push(decl)
      if (new RegExp(`export${BS}s+fn${BS}s+jex_re_aot_c_${id}_exec${BS}s*${BS}(`).test(decl)) {
        exportedExecIds.add(id)
      }
      if (new RegExp(`fn${BS}s+jex_re_aot_${id}_exec${BS}s*${BS}(`).test(decl)) {
        allExecIds.add(id)
      }
      continue
    }
    prelude.push(decl)
  }

  if (groups.size < 2) {
    return null
  }

  const preludeText = prelude.join(NL)
  const shards: RegexShardUnit[] = []
  let current: string[] = []
  let currentBytes = preludeText.length

  for (const [, bucket] of groups) {
    const chunk = bucket.join(NL)
    if (current.length > 0 && currentBytes + chunk.length + 1 > targetBytes) {
      shards.push({
        name: `re_shard_${shards.length}`,
        source: `${preludeText}${NL}${current.join(NL)}${NL}`,
      })
      current = []
      currentBytes = preludeText.length
    }
    current.push(chunk)
    currentBytes += chunk.length + 1
  }
  if (current.length > 0) {
    shards.push({
      name: `re_shard_${shards.length}`,
      source: `${preludeText}${NL}${current.join(NL)}${NL}`,
    })
  }
  if (shards.length < 2) {
    return null
  }

  shards.push({
    name: 're_dispatch',
    source: rewriteDispatchUnit(dispatchDecls, exportedExecIds, allExecIds),
  })
  return shards
}
