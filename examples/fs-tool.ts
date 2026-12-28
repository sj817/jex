// Native Node.js built-in modules example: path, os, fs, fs/promises, process.
import fs from 'node:fs'
import { mkdir, readFile, rm, writeFile } from 'node:fs/promises'
import os from 'node:os'
import path from 'node:path'

async function main() {
  const tag = process.argv[2] ?? 'demo'
  const work = path.join(process.cwd(), `.jex-fs-tool-${process.pid}-${tag}`)
  const nested = path.join(work, 'sub')
  const file = path.join(nested, 'note.txt')
  const binFile = path.join(nested, 'raw.bin')

  try {
    await mkdir(nested, { recursive: true })
    await writeFile(file, `hello ${tag} 世界`)
    fs.appendFileSync(file, '!')
    await writeFile(binFile, Buffer.from([0xde, 0xad, 0xbe, 0xef]))

    const text = await readFile(file, 'utf8')
    const raw = await readFile(binFile)
    const st = fs.statSync(file)
    const names = fs.readdirSync(nested).sort()
    const parsed = path.parse(file)

    console.log(
      'fs',
      os.platform(),
      os.arch(),
      text,
      raw.toString('hex'),
      st.isFile(),
      st.isDirectory(),
      st.size,
      names.join(','),
      parsed.base,
      parsed.ext,
    )
  } finally {
    await rm(work, { recursive: true, force: true })
  }
}

main()
