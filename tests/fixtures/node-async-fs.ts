// Async node:fs/promises + process.env mutation + process.chdir + process.exit (ARC only).
import fs from 'node:fs'
import * as fsp from 'node:fs/promises'
import os from 'node:os'
import path from 'node:path'

const mode = process.argv[2]
if (mode === 'exit42') {
  console.log('exiting')
  process.exit(42)
}

async function main() {
  // process.env mutation + readback.
  process.env.JEX_ALPHA16_KEY = 'native-val'
  console.log('env', process.env.JEX_ALPHA16_KEY, process.env['JEX_ALPHA16_KEY'])

  const origCwd = process.cwd()
  const work = path.join(os.tmpdir(), `jex-fsp-${process.pid}-${mode ?? 'def'}`)
  await fsp.rm(work, { recursive: true, force: true })
  try {
    const sub = path.join(work, 'a', 'b')
    await fsp.mkdir(sub, { recursive: true })
    process.chdir(sub)
    const insideCwd = path.basename(process.cwd())
    process.chdir(origCwd)

    const p1 = path.join(sub, 'msg.txt')
    const p2 = path.join(sub, 'msg2.txt')
    await fsp.writeFile(p1, 'async hello')
    await fs.promises.appendFile(p1, ' world')
    await fsp.copyFile(p1, p2)

    const s1 = await fsp.readFile(p1, 'utf8')
    const buf = await fs.promises.readFile(p2)
    const st = await fsp.stat(p1)
    const list = (await fsp.readdir(sub)).sort()
    const rp = await fsp.realpath(p1)
    await fsp.access(p1)
    await fsp.unlink(p2)

    const missCode = await fsp.readFile(p2, 'utf8').catch((e: any) => e.code)
    const chdirErr = (() => {
      try {
        process.chdir(path.join(work, 'nonexistent-dir'))
        return 'ok'
      } catch (e: any) {
        return e.code
      }
    })()

    console.log(
      'fsp',
      insideCwd,
      s1,
      Buffer.isBuffer(buf),
      buf.length,
      st.isFile(),
      st.size,
      list.join(','),
      path.basename(rp),
      missCode,
      chdirErr,
    )
  } finally {
    process.chdir(origCwd)
    await fsp.rm(work, { recursive: true, force: true })
  }

  // Async stress loop.
  const rounds = mode === 'long' ? 2000 : 20
  let total = 0
  for (let i = 0; i < rounds; i++) {
    const code = await fsp.access(path.join(work, 'missing-' + i)).catch((e: any) => e.code)
    if (code === 'ENOENT') total += 1
  }
  console.log('stress', total)
}

main()
