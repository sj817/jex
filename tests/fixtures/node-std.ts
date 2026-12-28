// Comprehensive node:path, node:os, node:fs (sync), and process test (ARC & --no-arc).
import fs from 'node:fs'
import * as os from 'node:os'
import path, { basename, join as pjoin, posix, sep, win32 } from 'path'
import { arch as procArch, platform as procPlatform } from 'node:process'

const mode = process.argv[2]

function catchCode(fn: () => any): string {
  try {
    fn()
    return 'ok'
  } catch (e: any) {
    return e.code ?? e.name
  }
}

// process & os metadata (deterministic comparisons against Node.js).
const extraArgs = process.argv.slice(2)
process.stdout.write('hdr:')
console.log(
  process.platform,
  procPlatform,
  process.arch,
  procArch,
  process.pid > 0,
  process.cwd().length > 0,
  extraArgs.join('|'),
  Object.keys(process.env).length > 0,
  os.platform() === process.platform,
  os.arch() === process.arch,
  os.type(),
  os.endianness(),
  os.EOL.length >= 1,
  os.availableParallelism() >= 1,
  os.cpus().length === os.availableParallelism(),
  os.tmpdir().length > 0,
  os.hostname().length > 0,
  typeof os.homedir(),
)

// node:path POSIX & Win32 parity + first-class function values.
const posixDirs = ['/a/b/c.ts', '/x/y.js'].map(posix.dirname)
console.log(
  'posix',
  posix.sep,
  posix.delimiter,
  posix.isAbsolute('/a/b'),
  posix.isAbsolute('a/b'),
  posix.normalize('/a/b/../c/./d/'),
  posix.normalize(''),
  posix.join('a', 'b/', '../c', 'file.txt'),
  posix.resolve('/foo/bar', './baz', '../qux'),
  posix.dirname('/a/b/c.txt'),
  posix.dirname('/'),
  posix.dirname('abc'),
  posix.basename('/a/b/c.txt'),
  posix.basename('/a/b/c.txt', '.txt'),
  posix.extname('file.tar.gz'),
  posix.extname('.gitignore'),
  posix.extname('..'),
  posix.extname('a.'),
  posix.extname('..a'),
  JSON.stringify(posix.parse('/home/user/dir/file.txt')),
  posix.format({ dir: '/home/user', name: 'file', ext: '.txt' }),
  posix.format({ root: '/', base: 'a.js' }),
  posix.relative('/data/orandea/test/aaa', '/data/orandea/impl/bbb'),
  posix.relative('/a/b', '/a/b'),
  posixDirs.join(','),
)
console.log(
  'win32',
  win32.sep,
  win32.delimiter,
  win32.isAbsolute('C:\\a\\b'),
  win32.isAbsolute('C:a\\b'),
  win32.normalize('C:\\a\\b\\..\\c\\.\\d\\'),
  win32.join('C:\\foo', 'bar', '..', 'baz.txt'),
  win32.resolve('C:\\foo', '/bar/baz'),
  win32.dirname('C:\\a\\b.txt'),
  win32.dirname('C:\\'),
  win32.basename('C:\\a\\b.txt', '.txt'),
  JSON.stringify(win32.parse('C:\\path\\dir\\file.txt')),
  win32.format({ dir: 'C:\\path\\dir', base: 'file.txt' }),
  win32.relative('C:\\orandea\\test\\aaa', 'C:\\orandea\\impl\\bbb'),
  win32.relative('C:\\a', 'D:\\b'),
  sep === path.sep,
  basename(pjoin('foo', 'bar.ts')),
  catchCode(() => path.join(123 as any)),
  catchCode(() => path.parse(null as any)),
)

// node:fs sync operations in an isolated temporary directory (works in ARC and --no-arc).
const dir = path.join(os.tmpdir(), `jex-fs-std-${process.pid}-${mode ?? 'def'}`)
fs.rmSync(dir, { recursive: true, force: true })
try {
  const sub = path.join(dir, 'nested', 'leaf')
  fs.mkdirSync(sub, { recursive: true })
  const f1 = path.join(sub, 'hello.txt')
  const f2 = path.join(sub, 'copy.txt')
  const f3 = path.join(sub, 'moved.txt')
  const fb = path.join(sub, 'bytes.bin')

  fs.writeFileSync(f1, 'Hello 世界')
  fs.appendFileSync(f1, ' 42')
  fs.writeFileSync(fb, Buffer.from([1, 2, 3, 255]))
  fs.copyFileSync(f1, f2)
  fs.renameSync(f2, f3)

  const txt = fs.readFileSync(f1, 'utf8')
  const hex = fs.readFileSync(fb, { encoding: 'hex' })
  const raw = fs.readFileSync(fb)
  const stFile = fs.statSync(f1)
  const stDir = fs.statSync(sub)
  const names = fs.readdirSync(sub).toSorted()
  const dirents = fs
    .readdirSync(dir, { withFileTypes: true })
    .map((d) => `${d.name}:${d.isDirectory()}:${d.isFile()}`)
    .toSorted()
  const rp = fs.realpathSync(f1)

  console.log(
    'fs',
    fs.existsSync(f1),
    fs.existsSync(f2),
    fs.existsSync(f3),
    txt,
    hex,
    Buffer.isBuffer(raw),
    raw.length,
    stFile.isFile(),
    stFile.isDirectory(),
    stFile.isSymbolicLink(),
    stFile.size,
    stFile.mtimeMs > 0,
    stDir.isDirectory(),
    names.join(','),
    dirents.join(','),
    path.basename(rp),
  )

  fs.unlinkSync(f3)
  console.log(
    'fserr',
    fs.existsSync(f3),
    catchCode(() => fs.readFileSync(f3, 'utf8')),
    catchCode(() => fs.accessSync(f3)),
    catchCode(() => fs.mkdirSync(sub)),
    catchCode(() => fs.rmSync(sub)),
    catchCode(() => fs.rmSync(f3, { force: true })),
  )
} finally {
  fs.rmSync(dir, { recursive: true, force: true })
}
console.log('cleaned', fs.existsSync(dir))

// Memory stress loop for both ARC and --no-arc.
const rounds = mode === 'long' ? 10000 : 25
let acc = 0
for (let i = 0; i < rounds; i++) {
  const p = posix.join('/root', 'dir' + (i % 5), '..', 'file-' + i + '.ts')
  const parsed = posix.parse(p)
  acc += parsed.base.length + posix.relative('/root', p).length
}
console.log('stress', acc)
