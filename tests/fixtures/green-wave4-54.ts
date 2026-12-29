import fs from 'node:fs'
import fsp from 'node:fs/promises'
import Module, { createRequire, registerHooks, SourceMap } from 'node:module'
import os from 'node:os'
import path from 'node:path'
import {
  getEnvironmentData,
  isMainThread,
  MessageChannel,
  markAsUntransferable,
  parentPort,
  resourceLimits,
  setEnvironmentData,
  threadId,
  Worker,
  workerData,
} from 'node:worker_threads'

if (!isMainThread && parentPort) {
  const wd: any = workerData
  const sum = wd.n * 2 + wd.u8[0] + wd.u8[1] + wd.u8[2] + wd.u8[3]
  const envVal = getEnvironmentData('k54')
  const outBuf = new ArrayBuffer(4)
  const outView = new Uint8Array(outBuf)
  outView[0] = 9
  outView[1] = 8
  outView[2] = 7
  outView[3] = 6
  const hasLimit = typeof resourceLimits === 'object' && resourceLimits !== null
  parentPort.on('message', (msg: any) => {
    if (msg.cmd === 'ping') {
      parentPort!.postMessage(
        {
          tid: threadId > 0,
          sum,
          envVal,
          hasLimit,
          echo: msg.val + 1,
          outBuf,
        },
        [outBuf],
      )
      if (outBuf.byteLength === 0 && outBuf.detached) {
        parentPort!.close()
      }
    }
  })
} else {
  async function testFsComplete(): Promise<string> {
    const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'jex-w4-fs-'))
    try {
      const f1 = path.join(dir, 'a.txt')
      fs.writeFileSync(f1, 'hello')
      const miss = fs.statSync(path.join(dir, 'nope.txt'), { throwIfNoEntry: false })
      let biOk = false
      {
        const bi = fs.statSync(f1, { bigint: true })
        biOk = typeof bi.size === 'bigint' && bi.size === 5n
      }
      let lbiOk = false
      {
        const lbi = fs.lstatSync(f1, { bigint: true })
        lbiOk = typeof lbi.mtimeNs === 'bigint'
      }
      let fbiOk = false
      {
        const fd0 = fs.openSync(f1, 'r')
        const fbi = fs.fstatSync(fd0, { bigint: true })
        fs.closeSync(fd0)
        fbiOk = typeof fbi.size === 'bigint' && fbi.size === 5n
      }

      let fhOut = ''
      {
        await using fh = await fsp.open(path.join(dir, 'b.txt'), 'w+')
        const wv = await fh.writev([Buffer.from('ab'), Buffer.from('cd')])
        await fh.appendFile('ef\nghi')
        await fh.utimes(1700000000, 1700000000)
        const b1 = Buffer.alloc(2)
        const b2 = Buffer.alloc(2)
        const rv = await fh.readv([b1, b2], 0)
        const hst = await fh.stat({ bigint: true })
        fhOut = `${wv.bytesWritten}/${rv.bytesRead}/${b1.toString()}${b2.toString()}/${typeof hst.size}/${hst.size}`
      }

      let wsOut = ''
      {
        await using fh = await fsp.open(path.join(dir, 'b.txt'), 'r')
        const rdr = fh.readableWebStream().getReader()
        const chunks: Uint8Array[] = []
        while (true) {
          const { value, done } = await rdr.read()
          if (done) break
          chunks.push(value)
        }
        wsOut = Buffer.concat(chunks).toString('utf8').replace(/\n/g, '|')
      }

      let rlOut = ''
      {
        await using fh = await fsp.open(path.join(dir, 'b.txt'), 'r')
        const lines: string[] = []
        for await (const line of fh.readLines()) lines.push(line)
        rlOut = lines.join('+')
      }

      const dirNames: string[] = []
      const d = await fsp.opendir(dir)
      for await (const ent of d) dirNames.push(ent.name)
      dirNames.sort()

      const sub = path.join(dir, 'sub')
      fs.mkdirSync(sub)
      const watchHit = await new Promise<boolean>((resolve) => {
        const w = fs.watch(dir, { recursive: true }, (_ev, fname) => {
          if (fname && String(fname).includes('deep.txt')) {
            w.close()
            resolve(true)
          }
        })
        const t = setTimeout(() => {
          w.close()
          resolve(false)
        }, 2500)
        setTimeout(() => {
          fs.writeFileSync(path.join(sub, 'deep.txt'), 'nested')
        }, 60)
        w.on('close', () => clearTimeout(t))
      })

      return [
        miss === undefined,
        biOk,
        lbiOk,
        fbiOk,
        fhOut,
        wsOut,
        rlOut,
        dirNames.join(','),
        watchHit,
      ].join('|')
    } finally {
      fs.rmSync(dir, { recursive: true, force: true })
    }
  }

  function testModuleComplete(): string {
    const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'jex-w4-mod-'))
    try {
      const jsonFile = path.join(dir, 'cfg.json')
      fs.writeFileSync(jsonFile, '{"name":"jex54","v":54}')
      const txtFile = path.join(dir, 'note.txt')
      fs.writeFileSync(txtFile, 'hello-ext')

      const wrapped = Module.wrap('return 1')
      const paths = (Module as any)._nodeModulePaths(dir)
      const stripped = Module.stripTypeScriptTypes(
        'interface Foo { a: number }\nconst n: number = 42 as number',
      )
      const sm = new SourceMap({
        version: 3,
        sources: ['a.ts'],
        names: [],
        mappings: 'AAAA',
      } as any)
      const entry = sm.findEntry(0, 0)
      Module.syncBuiltinESMExports()

      const baseUrl = path.join(dir, 'entry.js')
      const req = createRequire(baseUrl)
      const cfg = req('./cfg.json')
      const pathMod = req('node:path')
      const resolved = req.resolve('./cfg.json')

      ;(Module as any)._extensions['.txt'] = (m: any, fn: string) => {
        m.exports = fs.readFileSync(fn, 'utf8').toUpperCase()
      }
      const txtVal = req('./note.txt')
      delete (Module as any)._extensions['.txt']
      delete req.cache[resolved]
      delete req.cache[req.resolve('./note.txt')]

      const hook = registerHooks({
        resolve(spec: string, ctx: any, next: any) {
          if (spec === 'virtual:w4')
            return { url: 'virtual:w4.json', format: 'json', shortCircuit: true }
          return next(spec, ctx)
        },
        load(url: string, ctx: any, next: any) {
          if (url === 'virtual:w4.json') {
            return { format: 'json', source: '{"hooked":true,"n":54}', shortCircuit: true }
          }
          return next(url, ctx)
        },
      })
      const virt = req('virtual:w4')
      hook.deregister()

      let afterDereg = ''
      try {
        req('virtual:w4-after')
      } catch (e: any) {
        afterDereg = e.code
      }

      return [
        wrapped.includes('return 1'),
        Array.isArray(paths) && paths.length > 0,
        stripped.includes('const n') && stripped.includes('42') && !stripped.includes('interface'),
        sm instanceof SourceMap,
        entry.originalLine,
        cfg.name,
        cfg.v,
        typeof pathMod.join === 'function',
        resolved.endsWith('cfg.json'),
        txtVal,
        virt.hooked,
        virt.n,
        afterDereg,
      ].join('|')
    } finally {
      fs.rmSync(dir, { recursive: true, force: true })
    }
  }

  function testProcessBinding(): string {
    let enoentNeg = false
    let enoentName = ''
    let hasErrMapFn = false
    {
      const uv = (process as any).binding('uv')
      const enoentCode = uv.UV_ENOENT
      enoentNeg = enoentCode < 0
      enoentName = uv.errname(enoentCode)
      hasErrMapFn = typeof uv.getErrorMap === 'function'
    }
    let hasCnst = false
    {
      const cnst = (process as any).binding('constants')
      hasCnst = typeof cnst.os.errno.ENOENT === 'number'
    }
    let hasCfg = false
    {
      const cfg = (process as any).binding('config')
      hasCfg = typeof cfg.hasOpenSSL === 'boolean' && cfg.bits === 64
    }
    let utU8 = false
    let utMap = false
    {
      const ut = (process as any).binding('util')
      utU8 = ut.isUint8Array(new Uint8Array(1))
      utMap = ut.isMap(new Map())
    }
    let missingMsg = false
    try {
      ;(process as any).binding('nonexistent_binding_54')
    } catch (e: any) {
      missingMsg = String(e.message).includes('No such module')
    }
    const prevSm = process.sourceMapsEnabled
    process.setSourceMapsEnabled(true)
    const nextSm = process.sourceMapsEnabled
    process.setSourceMapsEnabled(prevSm)
    return [
      enoentNeg,
      enoentName,
      hasErrMapFn,
      hasCnst,
      hasCfg,
      utU8,
      utMap,
      missingMsg,
      prevSm,
      nextSm,
    ].join('|')
  }

  async function testWorkerAndTransfer(): Promise<string> {
    // 1. Same-thread transferList (ArrayBuffer detach + MessagePort transfer)
    const ab1 = new ArrayBuffer(4)
    const v1 = new Uint8Array(ab1)
    v1[0] = 11
    v1[1] = 22
    v1[2] = 33
    v1[3] = 44
    const cloned: any = structuredClone({ ab: ab1 }, { transfer: [ab1] })
    const scDetached = ab1.detached && ab1.byteLength === 0 && v1.byteLength === 0
    const scVals = Array.from(new Uint8Array(cloned.ab)).join(',')

    const mc1 = new MessageChannel()
    const mc2 = new MessageChannel()
    const ab2 = new ArrayBuffer(2)
    new Uint8Array(ab2).set([7, 9])
    const portRecv = new Promise<string>((resolve) => {
      mc1.port2.on('message', (msg: any) => {
        const bytes = Array.from(new Uint8Array(msg.buf)).join(',')
        msg.port.postMessage('from-transferred')
        msg.port.close()
        mc1.port2.close()
        resolve(bytes)
      })
    })
    const backRecv = new Promise<string>((resolve) => {
      mc2.port2.on('message', (s: any) => {
        mc2.port2.close()
        resolve(String(s))
      })
    })
    mc1.port1.postMessage({ buf: ab2, port: mc2.port1 }, [ab2, mc2.port1])
    mc1.port1.close()
    const [pBytes, pBack] = await Promise.all([portRecv, backRecv])
    const ab2Det = ab2.detached && ab2.byteLength === 0

    const utObj = new ArrayBuffer(2)
    markAsUntransferable(utObj)
    let utErr = ''
    try {
      structuredClone({ x: utObj }, { transfer: [utObj] })
    } catch (e: any) {
      utErr = e.name
    }

    // 2. Real native Worker with workerData + transferList + environmentData + online/message/exit
    setEnvironmentData('k54', 'v54')
    const wBuf = new ArrayBuffer(4)
    const wView = new Uint8Array(wBuf)
    wView.set([1, 2, 3, 4])
    const w = new Worker(import.meta.filename, {
      workerData: { n: 21, u8: wView },
      transferList: [wBuf],
      resourceLimits: { maxOldGenerationSizeMb: 128 },
    })
    const isW = w instanceof Worker
    const wBufDet = wBuf.detached && wBuf.byteLength === 0
    let sawOnline = false
    const workerRes = await new Promise<string>((resolve, reject) => {
      let msgSummary = ''
      w.on('online', () => {
        sawOnline = true
        w.postMessage({ cmd: 'ping', val: 99 })
      })
      w.on('message', (m: any) => {
        const rb = Array.from(new Uint8Array(m.outBuf)).join(',')
        msgSummary = `${m.tid}/${m.sum}/${m.envVal}/${m.hasLimit}/${m.echo}/${rb}`
      })
      w.on('error', (err: any) => reject(err))
      w.on('exit', (code: number) => resolve(`${msgSummary}/${code}`))
    })
    setEnvironmentData('k54', undefined)

    return [scDetached, scVals, ab2Det, pBytes, pBack, utErr, isW, wBufDet, sawOnline, workerRes].join(
      '|',
    )
  }

  async function main() {
    const rounds = process.argv[2] === 'long' ? 2 : 1
    let fOut = ''
    let mOut = ''
    let pOut = ''
    let wOut = ''
    for (let i = 0; i < rounds; i++) {
      pOut = testProcessBinding()
      fOut = await testFsComplete()
      mOut = testModuleComplete()
      wOut = await testWorkerAndTransfer()
    }
    console.log('fs:', fOut)
    console.log('mod:', mOut)
    console.log('proc:', pOut)
    console.log('wt:', wOut)
  }

  await main()
}
