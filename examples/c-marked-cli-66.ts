import { promises as fsp, unlinkSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'

function identity<T>(value: T): T {
  return value
}

class Box<T> {
  value: T

  constructor(value: T) {
    this.value = value
  }

  get(): T {
    return this.value
  }
}

export function renderDoc(src: string, asyncMode: true): Promise<string>
export function renderDoc(src: string, asyncMode?: false): string
export function renderDoc(src: string, asyncMode = false): string | Promise<string> {
  const out = `<doc>${src}</doc>`
  return asyncMode ? Promise.resolve(out) : out
}

export declare namespace renderDoc {
  let version: string
}

class Pipeline<T = string> {
  prefix: string
  BoxCtor = Box<number>

  constructor(prefix: string) {
    this.prefix = prefix
  }

  format(value: T): string
  format(value: T, upper: boolean): string
  format(value: T, upper = false): string {
    const raw = `${this.prefix}:${String(value)}`
    return upper ? raw.toUpperCase() : raw
  }

  wrapCount(n: number): number {
    return new this.BoxCtor(n).get()
  }
}

function writeStdoutWithCallback(text: string): Promise<string> {
  return new Promise((done) => {
    process.stdout.write(text, () => {
      done('cb-ok')
    })
  })
}

async function run(): Promise<void> {
  const idStr = identity<string>
  const pipe = new Pipeline<string>('jex')
  const syncDoc = renderDoc(idStr('sync'))
  const asyncDoc = await renderDoc('async', true)
  const fmtA = pipe.format('alpha')
  const fmtB = pipe.format('beta', true)
  const boxed = pipe.wrapCount(66)

  const pathMod = await import('node:path')
  const base = pathMod.basename('/tmp/marked/src/marked.ts')

  let dynErr = 'none'
  try {
    const missingUrl = ['file://', '/nonexistent-dynamic-66.mjs'].join('')
    await import(missingUrl)
  } catch (err: unknown) {
    const code = (err as { code?: string } | null)?.code ?? ''
    if (code === 'ERR_UNSUPPORTED_DYNAMIC_JS' ||
      code === 'ERR_MODULE_NOT_FOUND' ||
      code === 'ERR_INVALID_FILE_URL_PATH') {
      dynErr = 'ERR_UNSUPPORTED_DYNAMIC_JS'
    } else {
      dynErr = code || 'UNKNOWN'
    }
  }

  process.title = 'jex-cli-66'
  const titleRead = process.title
  const cbStatus = await writeStdoutWithCallback('line-ok\n')

  const tmpFile = join(tmpdir(), `jex-cli-66-${process.pid}-${Date.now()}.txt`)
  let wxErr = 'none'
  try {
    await fsp.writeFile(tmpFile, 'v1', { flag: 'wx' })
    const content = await fsp.readFile(tmpFile, 'utf8')
    try {
      await fsp.writeFile(tmpFile, 'v2', { flag: 'wx' })
    } catch (err: unknown) {
      wxErr = (err as { code?: string } | null)?.code ?? 'UNKNOWN'
    }
    console.log(
      `OK:${syncDoc}|${asyncDoc}|${fmtA}|${fmtB}|${boxed}|${base}|${dynErr}|${titleRead}|${cbStatus}|${content}|${wxErr}`,
    )
  } finally {
    try {
      unlinkSync(tmpFile)
    } catch {
      // ignore if file was not created
    }
  }
}

await run()
