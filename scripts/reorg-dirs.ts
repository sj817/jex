import {
  existsSync,
  mkdirSync,
  readdirSync,
  readFileSync,
  renameSync,
  writeFileSync,
} from 'node:fs'
import { dirname, join, relative, resolve } from 'node:path'

const root = resolve(process.argv[2] ?? join(import.meta.dirname, '..'))
const IGNORED = new Set(['.git', '.jex', '.zig-cache', 'zig-out', 'dist', 'node_modules'])

function toPosix(p: string): string {
  return p.replaceAll('\\', '/')
}

function relImport(fromFile: string, toFile: string): string {
  const raw = toPosix(relative(dirname(fromFile), toFile))
  return raw.startsWith('.') ? raw : `./${raw}`
}

function relEmbed(fromFile: string, toFile: string): string {
  return toPosix(relative(dirname(fromFile), toFile))
}

function startsAny(name: string, prefixes: string[]): boolean {
  return prefixes.some((p) => name.startsWith(p))
}

function classifySrcTs(name: string): string {
  if (startsAny(name, ['ir', 'tree-shake', 'shake', 'inline', 'sra', 'soa'])) {
    return 'src/compiler/midend'
  }
  if (startsAny(name, ['zig-compact', 'build', 'native-deps'])) {
    return 'src/compiler/backend'
  }
  return 'src/compiler/frontend'
}

function classifySrcZig(name: string): string {
  if (name.startsWith('codegen')) {
    return 'src/compiler/backend'
  }

  if (name.startsWith('node-') || name === 'dns-wire.zig') {
    return 'src/runtime/node'
  }

  if (name.startsWith('regex')) {
    return 'src/runtime/regex'
  }

  if (startsAny(name, ['promise', 'generator', 'async-iter', 'io-pool', 'timers'])) {
    return 'src/runtime/async'
  }
  if (
    startsAny(name, [
      'web-',
      'url',
      'http-',
      'form-data',
      'abort-signal',
      'message-channel',
      'broadcast-channel',
      'stream-backpressure',
      'stream-web-interop',
    ])
  ) {
    return 'src/runtime/web'
  }
  if (
    startsAny(name, [
      'collections',
      'weak-collections',
      'array-extra',
      'iter-pack',
      'iterator-helpers',
      'disposable-stack',
    ])
  ) {
    return 'src/runtime/collections'
  }
  if (
    startsAny(name, [
      'container',
      'prop-',
      'class',
      'objects',
      'object-extra',
      'fn-props',
      'reflect',
      'symbol',
    ])
  ) {
    return 'src/runtime/objects'
  }
  if (
    startsAny(name, [
      'builtins',
      'string-extra',
      'json',
      'bigint',
      'buffer',
      'math',
      'date',
      'intl',
      'icu-loader',
      'es2025',
      'process',
      'number',
      'typed-arrays',
      'binary-es2025',
      'text-codec',
      'blob-decoder',
      'console-extra',
      'perf-',
    ])
  ) {
    return 'src/runtime/builtins'
  }
  return 'src/runtime/core'
}

function classifyTestTs(name: string): string {
  if (name === 'run.ts' || name === 'runner.ts' || name === 'parallel-runner.ts') {
    return 'tests/runner'
  }
  if (name.startsWith('c-') || name.startsWith('ecosystem-') || name === 'node-stdlib-stages.ts') {
    return 'tests/stages'
  }
  return 'tests/core'
}

function buildMoveMap(): Map<string, string> {
  const moves = new Map<string, string>()
  const srcDir = join(root, 'src')
  if (existsSync(srcDir)) {
    for (const entry of readdirSync(srcDir, { withFileTypes: true })) {
      if (!entry.isFile()) {
        continue
      }
      const name = entry.name
      const oldRel = `src/${name}`
      let targetDir: string | null = null
      if (name.endsWith('.ts')) {
        targetDir = classifySrcTs(name)
      } else if (name.endsWith('.zig') && name !== 'rt-zls-hub.zig') {
        targetDir = classifySrcZig(name)
      } else if (name.endsWith('.c')) {
        targetDir = 'src/runtime/node'
      }
      if (targetDir) {
        moves.set(oldRel, `${targetDir}/${name}`)
      }
    }
  }
  const testsDir = join(root, 'tests')

  if (existsSync(testsDir)) {
    for (const entry of readdirSync(testsDir, { withFileTypes: true })) {
      if (!entry.isFile() || !entry.name.endsWith('.ts')) {
        continue
      }
      const oldRel = `tests/${entry.name}`
      moves.set(oldRel, `${classifyTestTs(entry.name)}/${entry.name}`)
    }
  }

  return moves
}

function walkFiles(dir: string, out: string[] = []): string[] {
  if (!existsSync(dir)) {
    return out
  }
  for (const entry of readdirSync(dir, { withFileTypes: true })) {
    if (entry.isDirectory()) {
      if (IGNORED.has(entry.name)) {
        continue
      }
      const rel = toPosix(relative(root, join(dir, entry.name)))
      if (rel === 'tests/fixtures') {
        continue
      }
      walkFiles(join(dir, entry.name), out)
    } else if (entry.isFile()) {
      out.push(join(dir, entry.name))
    }
  }
  return out
}

function rewriteTsSpecifiers(
  content: string,
  oldAbs: string,
  newAbs: string,
  absMap: Map<string, string>,
): string {
  const rewrite = (spec: string): string => {
    if (!spec.startsWith('.')) {
      return spec
    }
    const resolvedOld = resolve(dirname(oldAbs), spec)
    const mapped = absMap.get(resolvedOld) ?? resolvedOld
    return relImport(newAbs, mapped)
  }

  let out = content.replace(
    /(\bfrom\s+['"])(\.{1,2}\/[^'"]+)(['"])/g,
    (_, pre: string, spec: string, post: string) => `${pre}${rewrite(spec)}${post}`,
  )
  out = out.replace(
    /(\bimport\s*\(\s*['"])(\.{1,2}\/[^'"]+)(['"]\s*\))/g,
    (_, pre: string, spec: string, post: string) => `${pre}${rewrite(spec)}${post}`,
  )
  out = out.replace(
    /(\bimport\s+['"])(\.{1,2}\/[^'"]+)(['"])/g,
    (_, pre: string, spec: string, post: string) => `${pre}${rewrite(spec)}${post}`,
  )
  return out
}

function rewriteDirnameRefs(content: string, oldAbs: string, newAbs: string): string {
  const oldDir = dirname(oldAbs)
  const newDir = dirname(newAbs)
  if (oldDir === newDir) {
    return content
  }
  return content.replace(
    /(resolve\s*\(\s*import\.meta\.dirname\s*,\s*['"])([^'"]+)(['"]\s*\))/g,
    (_, pre: string, relTarget: string, post: string) => {
      const targetAbs = resolve(oldDir, relTarget)
      const nextRel = toPosix(relative(newDir, targetAbs)) || '.'
      return `${pre}${nextRel}${post}`
    },
  )
}

function rewriteZigRefs(
  content: string,
  oldAbs: string,
  newAbs: string,
  absMap: Map<string, string>,
): string {
  const isCodegenRt = toPosix(relative(root, newAbs)) === 'src/compiler/backend/codegen-rt.zig'
  const rtRoot = resolve(root, 'src/runtime')
  const re = /(@(?:embedFile|import)\(\s*")([^"]+\.zig)("\s*\))/g
  let out = content.replace(re, (_, pre: string, spec: string, post: string) => {
    const resolvedOld = resolve(dirname(oldAbs), spec)
    const mapped = absMap.get(resolvedOld)
    if (!mapped) {
      return `${pre}${spec}${post}`
    }
    if (isCodegenRt && pre.includes('@embedFile')) {
      return `rt_embed.read("${toPosix(relative(rtRoot, mapped))}")`
    }
    return `${pre}${relEmbed(newAbs, mapped)}${post}`
  })

  if (isCodegenRt && !out.includes('const rt_embed = @import("rt_embed");')) {
    out = `const rt_embed = @import("rt_embed");\n${out}`
  }
  return out
}

function rewriteSpecialStrings(
  content: string,
  newRel: string,
  moves: Map<string, string>,
): string {
  let out = content
  if (newRel === 'jex.ts') {
    out = out.replace(
      "const src = join(srcDir, 'codegen.zig')",
      "const src = join(srcDir, 'compiler', 'backend', 'codegen.zig')",
    )
    out = out.replace(
      "zigBuildExe(src, staged, 'ReleaseSmall', [], [], getZigLocalCacheDir(cache), true)",
      [
        "const rtEmbed = join(srcDir, 'runtime', 'rt-embed.zig')",
        "    run('zig', [",
        "      'build-exe', '--dep', 'rt_embed',",
        // biome-ignore lint/suspicious/noTemplateCurlyInString: generated code for jex.ts
        '      `-Mroot=${src}`, `-Mrt_embed=${rtEmbed}`,',
        // biome-ignore lint/suspicious/noTemplateCurlyInString: generated code for jex.ts
        "      '-O', 'ReleaseSmall', '-fstrip', `-femit-bin=${staged}`,",
        '    ], { ...process.env, ZIG_LOCAL_CACHE_DIR: getZigLocalCacheDir(cache), ZIG_GLOBAL_CACHE_DIR: getZigGlobalCacheDir(cache) })',
      ].join('\n'),
    )
  }
  if (newRel === 'src/compiler/backend/native-deps.ts') {
    for (const [oldRel, targetRel] of moves) {
      if (oldRel.endsWith('.c')) {
        out = out.replaceAll(oldRel, targetRel)
      }
    }
  }
  if (newRel === 'package.json') {
    out = out.replace('"test": "node tests/run.ts"', '"test": "node tests/runner/run.ts"')
  }
  return out
}

function main(): void {
  const moves = buildMoveMap()
  if (moves.size === 0) {
    console.log('reorg-dirs: already organized (0 files to move)')
    return
  }
  const absMap = new Map<string, string>()
  const reverseAbsMap = new Map<string, string>()
  for (const [oldRel, newRel] of moves) {
    const oldAbs = resolve(root, oldRel)
    const newAbs = resolve(root, newRel)
    absMap.set(oldAbs, newAbs)
    reverseAbsMap.set(newAbs, oldAbs)
  }

  let moved = 0
  for (const [oldRel, newRel] of moves) {
    const oldAbs = resolve(root, oldRel)
    const newAbs = resolve(root, newRel)
    mkdirSync(dirname(newAbs), { recursive: true })
    renameSync(oldAbs, newAbs)
    moved++
  }

  const allFiles: string[] = []
  for (const top of ['jex.ts', 'package.json']) {
    const p = join(root, top)
    if (existsSync(p)) {
      allFiles.push(p)
    }
  }
  for (const dir of ['src', 'scripts', 'tests', 'compat']) {
    walkFiles(join(root, dir), allFiles)
  }

  let rewritten = 0
  for (const fileAbs of allFiles) {
    const newRel = toPosix(relative(root, fileAbs))
    const oldAbs = reverseAbsMap.get(fileAbs) ?? fileAbs
    const orig = readFileSync(fileAbs, 'utf8').replaceAll(
      String.fromCharCode(13, 10),
      String.fromCharCode(10),
    )
    let next = orig
    if (fileAbs.endsWith('.ts')) {
      next = rewriteTsSpecifiers(next, oldAbs, fileAbs, absMap)
      next = rewriteDirnameRefs(next, oldAbs, fileAbs)
    } else if (fileAbs.endsWith('.zig')) {
      next = rewriteZigRefs(next, oldAbs, fileAbs, absMap)
    }
    next = rewriteSpecialStrings(next, newRel, moves)
    if (next !== orig) {
      writeFileSync(fileAbs, next, 'utf8')
      rewritten++
    }
  }

  const rtEmbedPath = join(root, 'src', 'runtime', 'rt-embed.zig')
  if (!existsSync(rtEmbedPath)) {
    mkdirSync(dirname(rtEmbedPath), { recursive: true })
    writeFileSync(
      rtEmbedPath,
      'pub fn read(comptime rel: []const u8) []const u8 {\n    return @embedFile(rel);\n}\n',
      'utf8',
    )
  }
  console.log(`reorg-dirs: moved ${moved} files, rewritten ${rewritten} files`)
}

main()
