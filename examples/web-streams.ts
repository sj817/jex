import fs from 'node:fs'
import mod from 'node:module'
import os from 'node:os'
import path from 'node:path'
import readline from 'node:readline'
import { pipeline } from 'node:stream/promises'
import zlib from 'node:zlib'

async function main() {
  const label = process.argv[2] ?? 'Jex'
  const dir = path.join(os.tmpdir(), `jex-a22-ex-${process.pid}-${Date.now()}`)
  fs.mkdirSync(dir, { recursive: true })
  try {
    const rawPath = path.join(dir, 'in.txt')
    const gzPath = path.join(dir, 'in.txt.gz')
    const ws = fs.createWriteStream(rawPath)
    await new Promise<void>((resolve, reject) => {
      ws.on('error', reject)
      ws.on('finish', () => resolve())
      ws.write(`alpha:${label}\r\n`)
      ws.end('beta:stream')
    })

    await pipeline(fs.createReadStream(rawPath), zlib.createGzip(), fs.createWriteStream(gzPath))

    const lines: string[] = []
    const gunzip = zlib.createGunzip()
    fs.createReadStream(gzPath).pipe(gunzip)
    const rl = readline.createInterface({ input: gunzip })
    await new Promise<void>((resolve) => {
      rl.on('line', (line: string) => lines.push(line))
      rl.on('close', () => resolve())
    })

    const rs = new ReadableStream({
      start: (ctrl) => {
        ctrl.enqueue('web-')
        ctrl.enqueue(label)
        ctrl.close()
      },
    })
    const ts = new TransformStream({
      transform: (chunk: string, ctrl) => {
        ctrl.enqueue(chunk.toUpperCase())
      },
    })
    const reader = rs.pipeThrough(ts).getReader()
    let webOut = ''
    while (true) {
      const step = await reader.read()
      if (step.done) break
      webOut += step.value
    }

    const fd = new FormData()
    fd.append('tag', label)
    fd.append('doc', new Blob([`file:${label}`], { type: 'text/plain' }), 'demo.txt')
    const res = new Response(fd)
    const parsed = await res.formData()
    const gotFile = parsed.get('doc') as File

    console.log(
      lines.join('|'),
      webOut,
      parsed.get('tag'),
      gotFile.name,
      await gotFile.text(),
      mod.isBuiltin('node:fs'),
      mod.isBuiltin('not-a-builtin'),
    )
  } finally {
    fs.rmSync(dir, { recursive: true, force: true })
  }
}

main()
