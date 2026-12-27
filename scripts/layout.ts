import { readdirSync } from 'node:fs'
import { extname, join } from 'node:path'

const root = join(import.meta.dirname, '..')
const ignored = new Set(['.git', '.jex', '.zig-cache', 'zig-out', 'dist', 'node_modules'])
const sourceDirs = new Set(['src', 'tests', 'scripts'])
const failures: string[] = []

function visit(dir: string) {
  for (const entry of readdirSync(join(root, dir), { withFileTypes: true })) {
    const file = dir ? `${dir}/${entry.name}` : entry.name
    if (entry.isDirectory()) {
      if (entry.name !== 'node_modules' && !ignored.has(file)) visit(file)
      continue
    }
    const ext = extname(entry.name).toLowerCase()
    const area = file.split('/')[0]
    const sample = area === 'examples' || file.startsWith('tests/fixtures/')
    if (['.exe', '.obj', '.pdb', '.tmp', '.log', '.tsbuildinfo'].includes(ext)) {
      failures.push(`${file} belongs in .jex/tmp or dist`)
    } else if (
      !(sample && ['.js', '.mjs', '.cjs', '.mts', '.cts', '.tsx', '.jsx'].includes(ext)) &&
      [
        '.js',
        '.mjs',
        '.cjs',
        '.mts',
        '.cts',
        '.tsx',
        '.jsx',
        '.py',
        '.sh',
        '.ps1',
        '.bat',
        '.cmd',
      ].includes(ext)
    ) {
      failures.push(`${file} must be a native Node .ts script`)
    } else if (ext === '.ts' && !sample && file !== 'jex.ts' && !sourceDirs.has(area)) {
      failures.push(`${file} belongs in src, scripts or tests`)
    } else if (ext === '.zig' && area !== 'src') {
      failures.push(`${file} belongs in src or dist`)
    }
  }
}
visit('')
if (failures.length) {
  console.error(failures.join('\n'))
  process.exitCode = 1
}
