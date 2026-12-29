// Stage 24 Wave-2 Jex native-only scenarios (run under piped stdio without Node TTY restrictions):
// tty.ReadStream/WriteStream, unref'd timer fast exit, detached+unref child_process, multi-FD stdio, filesystem .sock AF_UNIX.
import { spawn } from 'node:child_process'
import { existsSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import net from 'node:net'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import tty from 'node:tty'

const mode = process.argv[2] ?? 'main'

if (mode === 'unref-timer') {
  const t = setTimeout(() => {
    console.log('SHOULD_NOT_FIRE')
  }, 30000)
  t.unref()
  console.log('UNREF_TIMER_OK', t.hasRef())
} else if (mode === 'child-marker') {
  const marker = process.argv[3]
  setTimeout(() => {
    writeFileSync(marker, 'survived-52')
  }, 250)
} else if (mode === 'detached-unref') {
  const marker = process.argv[3]
  const child = spawn(process.execPath, ['child-marker', marker], {
    detached: true,
    stdio: 'ignore',
  })
  child.unref()
  console.log('DETACHED_OK', child.pid! > 0, child.stdio.length)
} else if (mode === 'tty-noarc') {
  const rs = new tty.ReadStream(0)
  const ws = new tty.WriteStream(1)
  const win = ws.getWindowSize()
  const c1 = ws.getColorDepth({ NO_COLOR: '1' })
  const c24 = ws.getColorDepth({ FORCE_COLOR: '3' })
  const h1 = ws.hasColors(16, { NO_COLOR: '1' })
  const h2 = ws.hasColors(256, { FORCE_COLOR: '2' })
  console.log(
    'TTY_NOARC_OK',
    rs instanceof tty.ReadStream,
    ws instanceof tty.WriteStream,
    rs.isRaw,
    win.length === 2 && win[0] > 0 && win[1] > 0,
    c1,
    c24,
    h1,
    h2,
  )
} else {
  // Full ARC native checks: tty ReadStream/WriteStream ANSI capture, filesystem .sock UDS, multi-FD stdio
  const rs = new tty.ReadStream(0)
  const ws = new tty.WriteStream(1)
  const ansi: string[] = []
  ;(ws as any).write = (chunk: string) => {
    ansi.push(chunk)
    return true
  }
  let cbCount = 0
  ws.cursorTo(4, 2, () => {
    cbCount += 1
  })
  ws.moveCursor(2, -1, () => {
    cbCount += 1
  })
  ws.clearLine(0, () => {
    cbCount += 1
  })
  ws.clearScreenDown(() => {
    cbCount += 1
  })
  rs.setRawMode(true)
  const rawOn = rs.isRaw
  rs.setRawMode(false)
  const rawOff = rs.isRaw
  rs.destroy()
  ws.destroy()

  // Filesystem .sock AF_UNIX socket + auto unlink on close
  const sockPath = join(tmpdir(), `jex-fs-uds-${process.pid}.sock`)
  rmSync(sockPath, { force: true })
  const srv = net.createServer((s) => {
    s.on('data', (d: Buffer) => s.end(`fs:${d.toString('utf8')}`))
  })
  await new Promise<void>((resolve) => srv.listen(sockPath, () => resolve()))
  const sockExists = existsSync(sockPath)
  const fsReply = await new Promise<string>((resolve, reject) => {
    const cli = net.connect(sockPath)
    let buf = ''
    cli.on('connect', () => cli.write('ping'))
    cli.on('data', (d: Buffer) => {
      buf += d.toString('utf8')
    })
    cli.on('end', () => resolve(buf))
    cli.on('error', reject)
  })
  await new Promise<void>((resolve) => srv.close(() => resolve()))
  const unlinked = !existsSync(sockPath)

  // Multi-FD stdio (4 entries)
  const cp = spawn(process.execPath, ['unref-timer'], {
    stdio: ['pipe', 'pipe', 'pipe', 'pipe'],
  })
  const stdioLen = cp.stdio.length
  const cpOut = await new Promise<string>((resolve) => {
    let text = ''
    cp.stdout!.on('data', (d: Buffer) => {
      text += d.toString('utf8')
    })
    cp.on('close', () => resolve(text.trim()))
  })

  // Check marker helper if passed
  if (mode === 'check-marker' && existsSync(process.argv[3])) {
    console.log(readFileSync(process.argv[3], 'utf8'))
  }

  console.log(
    'NATIVE_52_OK',
    rawOn,
    rawOff,
    cbCount,
    ansi.join('|').replaceAll('\x1b', 'ESC'),
    sockExists,
    fsReply,
    unlinked,
    stdioLen,
    cpOut,
  )
}
