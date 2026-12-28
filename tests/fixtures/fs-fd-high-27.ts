import fs from 'node:fs'
import fsp from 'node:fs/promises'
import os from 'node:os'
import path from 'node:path'

const root = fs.mkdtempSync(path.join(os.tmpdir(), 'jex-fs27-'))

async function runFdTests() {
  const filePath = path.join(root, 'fd.txt')
  const fd = fs.openSync(filePath, 'w+')
  const w1 = fs.writeSync(fd, 'hello world')
  const w2 = fs.writeSync(fd, Buffer.from('!'), 0, 1, 11)
  fs.fsyncSync(fd)
  const st1 = fs.fstatSync(fd)
  const buf = Buffer.alloc(16)
  const r1 = fs.readSync(fd, buf, 0, 5, 0)
  const r2 = fs.readSync(fd, buf, { offset: 5, length: 7, position: 5 })
  fs.ftruncateSync(fd, 5)
  fs.futimesSync(fd, 1700000000, 1700000100)
  const st2 = fs.fstatSync(fd)
  fs.closeSync(fd)

  let ebadf = ''
  try {
    fs.closeSync(fd)
  } catch (e) {
    ebadf = (e as { code?: string }).code ?? ''
  }
  console.log(w1, w2, st1.size, r1, r2, buf.subarray(0, 12).toString('utf8'), st2.size, Math.floor(st2.mtimeMs / 1000), ebadf)

  // FileHandle via fsp.open
  const fhPath = path.join(root, 'fh.txt')
  const fh = await fsp.open(fhPath, 'w+')
  const wr = await fh.write('abcdef')
  await fh.sync()
  const rbuf = Buffer.alloc(6)
  const rd = await fh.read(rbuf, 0, 6, 0)
  const fhs = await fh.stat()
  await fh.truncate(3)
  const fhs2 = await fh.stat()
  await fh.close()
  console.log(fh.fd, wr.bytesWritten, rd.bytesRead, rbuf.toString('utf8'), fhs.size, fhs2.size)

  const fh2 = await fsp.open(fhPath, 'r')
  const content = await fh2.readFile('utf8')
  await fh2.close()
  console.log(content)
}

async function runHighLevelTests() {
  const srcDir = path.join(root, 'src')
  const subDir = path.join(srcDir, 'sub')
  fs.mkdirSync(subDir, { recursive: true })
  fs.writeFileSync(path.join(srcDir, 'a.txt'), 'alpha')
  fs.writeFileSync(path.join(subDir, 'b.txt'), 'beta')
  fs.writeFileSync(path.join(subDir, 'c.log'), 'skip')

  // opendirSync + fsp.opendir
  const dir = fs.opendirSync(srcDir)
  const names1: string[] = []
  while (true) {
    const ent = dir.readSync()
    if (!ent) break
    names1.push(`${ent.name}:${ent.isDirectory() ? 'd' : 'f'}`)
  }
  dir.closeSync()
  names1.sort()

  const dir2 = await fsp.opendir(subDir)
  const names2: string[] = []
  while (true) {
    const ent = await dir2.read()
    if (!ent) break
    names2.push(ent.name)
  }
  await dir2.close()
  names2.sort()
  console.log(names1.join(','), names2.join(','))

  // cpSync + fsp.cp with filter and errorOnExist
  const dst1 = path.join(root, 'dst1')
  fs.cpSync(srcDir, dst1, {
    recursive: true,
    filter: (s: string) => !s.endsWith('.log'),
  })
  const existsSkip = fs.existsSync(path.join(dst1, 'sub', 'c.log'))
  let existErr = false
  try {
    fs.cpSync(path.join(srcDir, 'a.txt'), path.join(dst1, 'a.txt'), { force: false, errorOnExist: true })
  } catch {
    existErr = true
  }
  const dst2 = path.join(root, 'dst2')
  await fsp.cp(srcDir, dst2, { recursive: true })
  console.log(
    fs.readFileSync(path.join(dst1, 'sub', 'b.txt'), 'utf8'),
    existsSkip,
    existErr,
    fs.readFileSync(path.join(dst2, 'sub', 'c.log'), 'utf8'),
  )

  // globSync
  const g1 = fs.globSync('**/*.txt', { cwd: srcDir }).map((p: string) => p.replaceAll('\\', '/')).sort()
  const g2 = fs.globSync(['**/*.txt', '**/*.log'], { cwd: srcDir, exclude: ['**/*.log'] }).map((p: string) => p.replaceAll('\\', '/')).sort()
  console.log(g1.join(','), g2.join(','))

  // linkSync + fsp.link
  const linkTarget = path.join(root, 'link-src.txt')
  const link1 = path.join(root, 'link-1.txt')
  const link2 = path.join(root, 'link-2.txt')
  fs.writeFileSync(linkTarget, 'shared-v1')
  fs.linkSync(linkTarget, link1)
  await fsp.link(linkTarget, link2)
  fs.writeFileSync(linkTarget, 'shared-v2')
  console.log(fs.readFileSync(link1, 'utf8'), fs.readFileSync(link2, 'utf8'))

  // statfsSync + fsp.statfs
  const sf1 = fs.statfsSync(root)
  const sf2 = await fsp.statfs(root)
  console.log(
    typeof sf1.type,
    sf1.bsize > 0,
    sf1.frsize > 0,
    sf1.blocks > 0,
    sf1.bfree >= 0,
    sf1.bavail >= 0,
    typeof sf1.files,
    typeof sf1.ffree,
    sf2.bsize === sf1.bsize,
  )
}

async function main() {
  try {
    await runFdTests()
    await runHighLevelTests()
    if (process.argv[2] === 'long') {
      const p = path.join(root, 'stress.txt')
      for (let i = 0; i < 150; i++) {
        const fd = fs.openSync(p, 'w+')
        fs.writeSync(fd, 'data')
        const b = Buffer.alloc(4)
        fs.readSync(fd, b, 0, 4, 0)
        fs.closeSync(fd)
      }
      console.log('long-ok')
    }
  } finally {
    fs.rmSync(root, { recursive: true, force: true })
  }
}

main()
