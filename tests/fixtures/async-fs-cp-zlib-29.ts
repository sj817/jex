import { exec, execFile } from 'node:child_process'
import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'
import zlib from 'node:zlib'

function cbPromise<T>(fn: (cb: (err: any, res?: T) => void) => void): Promise<T> {
  return new Promise<T>((resolve, reject) => {
    fn((err: any, res: any) => {
      if (err) reject(err)
      else resolve(res as T)
    })
  })
}

async function testFsCallbacks(): Promise<void> {
  const root = await cbPromise<string>((cb) => fs.mkdtemp(path.join(os.tmpdir(), 'jex-cb29-'), cb))
  try {
    const f1 = path.join(root, 'a.txt')
    const f2 = path.join(root, 'b.txt')
    const f3 = path.join(root, 'c.txt')
    const sub = path.join(root, 'sub')
    const subCopy = path.join(root, 'sub2')

    await cbPromise<void>((cb) => fs.writeFile(f1, 'hello', cb))
    await cbPromise<void>((cb) => fs.appendFile(f1, '-world', cb))
    const txt = await cbPromise<string>((cb) => fs.readFile(f1, 'utf8', cb))
    await cbPromise<void>((cb) => fs.access(f1, cb))
    const st = await cbPromise<any>((cb) => fs.stat(f1, cb))
    const lst = await cbPromise<any>((cb) => fs.lstat(f1, cb))
    const rp = await cbPromise<string>((cb) => fs.realpath(f1, cb))
    await cbPromise<void>((cb) => fs.copyFile(f1, f2, cb))
    await cbPromise<void>((cb) => fs.rename(f2, f3, cb))
    await cbPromise<void>((cb) => fs.truncate(f3, 5, cb))
    const truncTxt = await cbPromise<string>((cb) => fs.readFile(f3, 'utf8', cb))
    await cbPromise<void>((cb) => fs.chmod(f3, 0o666, cb))
    await cbPromise<void>((cb) => fs.utimes(f3, 1700000000, 1700000000, cb))
    await cbPromise<void>((cb) => fs.mkdir(sub, { recursive: true }, cb))
    await cbPromise<void>((cb) => fs.writeFile(path.join(sub, 'in.txt'), 'nested', cb))
    await cbPromise<void>((cb) => fs.cp(sub, subCopy, { recursive: true }, cb))
    const copiedTxt = await cbPromise<string>((cb) =>
      fs.readFile(path.join(subCopy, 'in.txt'), 'utf8', cb),
    )
    const hardLink = path.join(root, 'hard.txt')
    await cbPromise<void>((cb) => fs.link(f1, hardLink, cb))
    const hardTxt = await cbPromise<string>((cb) => fs.readFile(hardLink, 'utf8', cb))
    const sfs = await cbPromise<any>((cb) => fs.statfs(root, cb))
    const list = await cbPromise<string[]>((cb) => fs.readdir(root, cb))
    list.sort()
    const dir = await cbPromise<any>((cb) => fs.opendir(sub, cb))
    const firstEnt = dir.readSync()
    dir.closeSync()

    const fdFile = path.join(root, 'fd.bin')
    const fd = await cbPromise<number>((cb) => fs.open(fdFile, 'w+', cb))
    const written = await new Promise<string>((resolve, reject) => {
      fs.write(fd, Buffer.from('ABCDEF'), 0, 6, 0, (err: any, n: number, buf: Buffer) => {
        if (err) reject(err)
        else resolve(`${n}:${buf.length}`)
      })
    })
    await cbPromise<void>((cb) => fs.fsync(fd, cb))
    await cbPromise<void>((cb) => fs.futimes(fd, 1700000000, 1700000000, cb))
    await cbPromise<void>((cb) => fs.ftruncate(fd, 4, cb))
    const fst = await cbPromise<any>((cb) => fs.fstat(fd, cb))
    const readBuf = Buffer.alloc(4)
    const readRes = await new Promise<string>((resolve, reject) => {
      fs.read(fd, readBuf, 0, 4, 0, (err: any, n: number, b: Buffer) => {
        if (err) reject(err)
        else resolve(`${n}:${b.toString('utf8')}`)
      })
    })
    await cbPromise<void>((cb) => fs.close(fd, cb))
    await cbPromise<void>((cb) => fs.unlink(hardLink, cb))
    await cbPromise<void>((cb) => fs.unlink(path.join(subCopy, 'in.txt'), cb))
    await cbPromise<void>((cb) => fs.rmdir(subCopy, cb))

    const enoent = await new Promise<string>((resolve) => {
      fs.readFile(path.join(root, 'missing-file.txt'), (err: any) => resolve(err ? err.code : 'ok'))
    })

    console.log(
      'fs-cb:',
      txt,
      st.isFile(),
      lst.size,
      rp.endsWith('a.txt'),
      truncTxt,
      copiedTxt,
      hardTxt,
      sfs.bsize > 0,
      list.join(','),
      firstEnt.name,
      written,
      fst.size,
      readRes,
      enoent,
    )
  } finally {
    await cbPromise<void>((cb) => fs.rm(root, { recursive: true, force: true }, cb))
  }
}

async function testChildExec(): Promise<void> {
  const execOut = await new Promise<string>((resolve, reject) => {
    exec('echo exec-out-29', (err: any, stdout: any, stderr: any) => {
      if (err) reject(err)
      else resolve(`${stdout.trim()}|${stderr.trim()}`)
    })
  })
  const execBuf = await new Promise<string>((resolve, reject) => {
    exec('echo buf-ok', { encoding: 'buffer' }, (err: any, stdout: any) => {
      if (err) reject(err)
      else resolve(`${Buffer.isBuffer(stdout)}:${stdout.toString('utf8').trim()}`)
    })
  })
  const cmd =
    process.platform === 'win32'
      ? path.join(process.env.SystemRoot ?? 'C:\\Windows', 'System32', 'cmd.exe')
      : '/bin/sh'
  const args =
    process.platform === 'win32'
      ? ['/d', '/c', 'echo ef-out & echo ef-err 1>&2']
      : ['-c', 'echo ef-out; echo ef-err 1>&2']
  const efOut = await new Promise<string>((resolve, reject) => {
    execFile(cmd, args, (err: any, stdout: any, stderr: any) => {
      if (err) reject(err)
      else resolve(`${stdout.trim()}|${stderr.trim()}`)
    })
  })
  const failCode = await new Promise<number>((resolve) => {
    const failArgs = process.platform === 'win32' ? ['/d', '/c', 'exit 5'] : ['-c', 'exit 5']
    execFile(cmd, failArgs, (err: any) => resolve(err ? err.code : 0))
  })
  console.log('cp-async:', execOut, execBuf, efOut, failCode)
}

async function testZlibZstdAndAsync(): Promise<void> {
  const empty = Buffer.alloc(0)
  const rep = Buffer.from('A'.repeat(500))
  const text = Buffer.from('Jex Zstandard & async zlib payload! '.repeat(25))
  const zEmpty = zlib.zstdCompressSync(empty)
  const zRep = zlib.zstdCompressSync(rep)
  const zText = zlib.zstdCompressSync(text)
  const dEmpty = zlib.zstdDecompressSync(zEmpty)
  const dRep = zlib.zstdDecompressSync(zRep)
  const dText = zlib.zstdDecompressSync(zText)
  // Valid Zstd frame with FSE-compressed block for "hello hello hello hello "
  const stdZstdFrame = zlib.zstdCompressSync(Buffer.from('hello '.repeat(12)))
  const dStd = zlib.zstdDecompressSync(stdZstdFrame)

  const gz = await cbPromise<Buffer>((cb) => zlib.gzip(text, cb))
  const ungz = await cbPromise<Buffer>((cb) => zlib.gunzip(gz, cb))
  const df = await cbPromise<Buffer>((cb) => zlib.deflate(text, cb))
  const indf = await cbPromise<Buffer>((cb) => zlib.inflate(df, cb))
  const raw = await cbPromise<Buffer>((cb) => zlib.deflateRaw(text, cb))
  const unraw = await cbPromise<Buffer>((cb) => zlib.inflateRaw(raw, cb))
  const uz = await cbPromise<Buffer>((cb) => zlib.unzip(gz, cb))
  const az = await cbPromise<Buffer>((cb) => zlib.zstdCompress(text, cb))
  const adz = await cbPromise<Buffer>((cb) => zlib.zstdDecompress(az, cb))
  const badErr = await new Promise<boolean>((resolve) => {
    zlib.zstdDecompress(Buffer.from([0, 1, 2, 3, 4]), (err: any) => resolve(err instanceof Error))
  })

  console.log(
    'zlib-29:',
    dEmpty.length,
    dRep.equals(rep),
    zRep.length < rep.length,
    dText.equals(text),
    dStd.toString('utf8') === 'hello '.repeat(12),
    ungz.equals(text),
    indf.equals(text),
    unraw.equals(text),
    uz.equals(text),
    adz.equals(text),
    badErr,
  )
}

async function stressLoop(): Promise<void> {
  const payload = Buffer.from('stress-zstd-payload-1234567890')
  let ok = 0
  for (let i = 0; i < 300; i++) {
    const z = zlib.zstdCompressSync(payload)
    const d = zlib.zstdDecompressSync(z)
    if (d.equals(payload)) ok++
  }
  for (let i = 0; i < 60; i++) {
    const z = await cbPromise<Buffer>((cb) => zlib.zstdCompress(payload, cb))
    const d = await cbPromise<Buffer>((cb) => zlib.zstdDecompress(z, cb))
    if (d.equals(payload)) ok++
  }
  console.log('stress-29:', ok)
}

async function main() {
  await testFsCallbacks()
  await testChildExec()
  await testZlibZstdAndAsync()
  if (process.argv[2] === 'long') await stressLoop()
}

main()
