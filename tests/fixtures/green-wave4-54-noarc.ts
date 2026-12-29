import fs from 'node:fs'
import Module, { SourceMap } from 'node:module'
import os from 'node:os'
import path from 'node:path'

function runOnce(): string {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'jex-w4-na-'))
  try {
    const f = path.join(dir, 'x.txt')
    fs.writeFileSync(f, '123456')
    const miss = fs.statSync(path.join(dir, 'none.txt'), { throwIfNoEntry: false })
    let biOk = false
    {
      const bi = fs.statSync(f, { bigint: true })
      biOk = typeof bi.size === 'bigint' && bi.size === 6n
    }
    let lbiOk = false
    {
      const lbi = fs.lstatSync(f, { bigint: true })
      lbiOk = typeof lbi.size === 'bigint' && lbi.size === 6n
    }
    let fbiOk = false
    {
      const fd = fs.openSync(f, 'r')
      const fbi = fs.fstatSync(fd, { bigint: true })
      fs.closeSync(fd)
      fbiOk = typeof fbi.size === 'bigint' && fbi.size === 6n
    }

    const wrapped = Module.wrap('return 7')
    const pathsLen = (Module as any)._nodeModulePaths(dir).length
    const stripped = Module.stripTypeScriptTypes('type T = string; const a: number = 9')
    let smOk = false
    {
      const sm = new SourceMap({ version: 3, sources: ['s.ts'], names: [], mappings: 'AAAA' } as any)
      const ent = sm.findEntry(0, 0)
      smOk = sm instanceof SourceMap && ent.originalLine === 0
    }
    let uvOk = false
    {
      const uv = (process as any).binding('uv')
      uvOk = uv.UV_ENOENT < 0 && uv.errname(uv.UV_ENOENT) === 'ENOENT'
    }
    let cnstOk = false
    {
      const cnst = (process as any).binding('constants')
      cnstOk = typeof cnst.os.errno.ENOENT === 'number'
    }
    let scStr = ''
    {
      const sc: any = structuredClone({ a: [1, 2], b: 'ok' })
      scStr = `${sc.a.join(',')}:${sc.b}`
    }

    return [
      miss === undefined,
      biOk,
      lbiOk,
      fbiOk,
      wrapped.includes('return 7'),
      pathsLen > 0,
      stripped.includes('const a') && !stripped.includes('type T'),
      smOk,
      uvOk,
      cnstOk,
      scStr,
    ].join('|')
  } finally {
    fs.rmSync(dir, { recursive: true, force: true })
  }
}

const rounds = process.argv[2] === 'long' ? 5 : 1
let out = ''
for (let i = 0; i < rounds; i++) out = runOnce()
console.log('noarc54:', out)
