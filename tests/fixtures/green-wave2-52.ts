// Stage 24 Wave-2 parity test (Node 24 vs Jex, ARC):
// node:timers Timeout/Immediate, node:async_hooks AsyncResource/createHook,
// node:sqlite backup/function/aggregate/Session, Error.prepareStackTrace/CallSite,
// node:net Unix Domain Socket / Windows pipe IPC.
import {
  AsyncLocalStorage,
  AsyncResource,
  asyncWrapProviders,
  createHook,
  executionAsyncId,
  executionAsyncResource,
  triggerAsyncId,
} from 'node:async_hooks'
import { rmSync } from 'node:fs'
import net from 'node:net'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { backup, constants as sqliteConst, DatabaseSync } from 'node:sqlite'
import { setTimeout as delayPromise } from 'node:timers/promises'

function makeInnerError(msg: string): Error {
  return new Error(msg)
}

function hiddenFrame(obj: any): void {
  Error.captureStackTrace(obj, hiddenFrame)
}

function testErrorPrepareStackTrace(): string {
  const hasKey = 'prepareStackTrace' in Error
  const orig = (Error as any).prepareStackTrace
  const origOk = orig === undefined || typeof orig === 'function'
  let capturedNames = ''
  ;(Error as any).prepareStackTrace = (err: Error, sites: any[]) => {
    const top = sites[0]
    capturedNames = `${top.getFunctionName()}|${typeof top.getFileName()}|${top.getLineNumber() > 0}|${top.isEval()}|${top.isNative()}`
    return `CUSTOM:${err.message}:${top.getFunctionName()}`
  }
  const e1 = makeInnerError('boom52')
  const customStack = e1.stack

  ;(Error as any).prepareStackTrace = (_err: Error, sites: any[]) => sites
  const e2 = makeInnerError('arr52')
  const arrOk = Array.isArray(e2.stack) && (e2.stack as any[])[0].getFunctionName() === 'makeInnerError'

  const holder: any = {}
  hiddenFrame(holder)
  const capOk =
    Array.isArray(holder.stack) &&
    holder.stack.every((s: any) => s.getFunctionName() !== 'hiddenFrame')

  ;(Error as any).prepareStackTrace = orig
  const e3 = makeInnerError('plain52')
  const restored = typeof e3.stack === 'string' && e3.stack.includes('plain52')
  return `${hasKey}|${origOk}|${capturedNames}|${customStack}|${arrOk}|${capOk}|${restored}`
}

async function testTimersComplete(): Promise<string> {
  let fired = 0
  const t: any = setTimeout(() => {
    fired += 1
  }, 15)
  const r1 = t.hasRef()
  const u1 = t.unref() === t
  const r2 = t.hasRef()
  const refBack = t.ref() === t
  const r3 = t.hasRef()
  const numId = Number(t)
  const plusId = +t
  const numOk = numId > 0 && numId === plusId
  const refOk = t.refresh() === t
  await delayPromise(35)
  const imm: any = setImmediate(() => {})
  const immRef1 = imm.hasRef()
  imm.unref()
  const immRef2 = imm.hasRef()
  imm.ref()
  const immRef3 = imm.hasRef()
  clearImmediate(imm)
  clearTimeout(t)
  clearTimeout(undefined as any)
  const pVal = await delayPromise(5, 'tp-ok', { ref: true })
  return [
    r1,
    u1,
    r2,
    refBack,
    r3,
    numOk,
    refOk,
    fired,
    immRef1,
    immRef2,
    immRef3,
    pVal,
  ].join('|')
}

class TaggedResource extends AsyncResource {
  label: string
  constructor(label: string) {
    super('TAGGED_52')
    this.label = label
  }
}

async function testAsyncHooksComplete(): Promise<string> {
  const rootId = executionAsyncId()
  const rootTrig = triggerAsyncId()
  const rootResSame = executionAsyncResource() === executionAsyncResource()
  const hasProviders = typeof asyncWrapProviders.PROMISE === 'number'

  const als = new AsyncLocalStorage<string>({ defaultValue: 'def', name: 'req52' })
  const defVal = als.getStore()
  const alsName = (als as any).name

  const events: string[] = []
  let targetId = -1
  const hook = createHook({
    init(asyncId: number, type: string) {
      if (type === 'WORK_52') {
        targetId = asyncId
        events.push(`init:${type}`)
      }
    },
    before(asyncId: number) {
      if (asyncId === targetId) events.push('before')
    },
    after(asyncId: number) {
      if (asyncId === targetId) events.push('after')
    },
    destroy(asyncId: number) {
      if (asyncId === targetId) events.push('destroy')
    },
  })
  const enSame = hook.enable() === hook

  let res!: AsyncResource
  als.run('ctx-A', () => {
    res = new AsyncResource('WORK_52')
  })
  const outsideBefore = als.getStore()
  const scopeOut = res.runInAsyncScope(
    function (this: any, a: number, b: number) {
      return `${als.getStore()}:${this.tag}:${a + b}:${executionAsyncId() === res.asyncId()}:${triggerAsyncId() === res.triggerAsyncId()}`
    },
    { tag: 'T' },
    4,
    5,
  )
  const bound = res.bind((x: number) => `${als.getStore()}:${x}`)
  const boundOut = bound(7)
  const staticBound = als.run('ctx-B', () =>
    AsyncResource.bind((y: number) => `${als.getStore()}:${y}`, 'STATIC_52'),
  )
  const staticOut = staticBound(9)
  const sub = als.run('ctx-C', () => new TaggedResource('sub'))
  const subOut = sub.runInAsyncScope(() => `${sub.label}:${als.getStore()}`)
  sub.emitDestroy()
  const destroySame = res.emitDestroy() === res
  await new Promise<void>((resolve) => setImmediate(() => resolve()))
  hook.disable()
  const outsideAfter = als.getStore()

  return [
    typeof rootId === 'number' && rootId >= 0,
    rootTrig >= 0,
    rootResSame,
    hasProviders,
    defVal,
    alsName,
    enSame,
    res instanceof AsyncResource,
    outsideBefore,
    scopeOut,
    boundOut,
    staticOut,
    subOut,
    destroySame,
    outsideAfter,
    events.join(','),
  ].join('|')
}

async function testSqliteComplete(round: number): Promise<string> {
  const db = new DatabaseSync(':memory:')
  db.exec('CREATE TABLE items (id INTEGER PRIMARY KEY, name TEXT, val INTEGER)')
  db.function('dbl', (x: number) => x * 2)
  db.function('join_all', { varargs: true }, (...xs: any[]) => xs.join('-'))
  db.aggregate('ten_sum', {
    start: 0,
    step: (acc: number, v: number) => acc + v,
    result: (acc: number) => acc * 10,
  })

  const session = db.createSession()
  db.exec("INSERT INTO items VALUES (1, 'a', 3), (2, 'b', 4)")
  const cs = session.changeset()
  session.close()

  const rUdf = db.prepare("SELECT dbl(21) AS d, join_all('x', 'y', 'z') AS j").get() as any
  const rAgg = db.prepare('SELECT ten_sum(val) AS s FROM items').get() as any

  const db2 = new DatabaseSync(':memory:')
  db2.exec('CREATE TABLE items (id INTEGER PRIMARY KEY, name TEXT, val INTEGER)')
  const applied = db2.applyChangeset(cs)
  const rRep = db2.prepare('SELECT COUNT(*) AS c, SUM(val) AS s FROM items').get() as any

  const backupPath = join(tmpdir(), `jex-sqlite-bk-${process.pid}-${round}.db`)
  let progressCalls = 0
  let bkPages = 0
  let bkRows = 0
  try {
    bkPages = await backup(db, backupPath, {
      rate: 5,
      progress(info: any) {
        if (info.totalPages > 0) progressCalls += 1
      },
    })
    const db3 = new DatabaseSync(backupPath, { readOnly: true })
    const row = db3.prepare('SELECT COUNT(*) AS c FROM items').get() as any
    bkRows = row.c
    db3.close()
  } finally {
    rmSync(backupPath, { force: true })
  }

  db2.close()
  db.close()

  const constOk =
    sqliteConst.SQLITE_CHANGESET_OMIT === 0 &&
    sqliteConst.SQLITE_CHANGESET_REPLACE === 1 &&
    sqliteConst.SQLITE_CHANGESET_ABORT === 2
  return [
    rUdf.d,
    rUdf.j,
    rAgg.s,
    cs instanceof Uint8Array && cs.length > 0,
    applied,
    rRep.c,
    rRep.s,
    bkPages > 0,
    progressCalls > 0,
    bkRows,
    constOk,
  ].join('|')
}

async function testNetIpcSocket(round: number): Promise<string> {
  const ipcPath =
    process.platform === 'win32'
      ? `\\\\.\\pipe\\jex-wave2-${process.pid}-${round}`
      : join(tmpdir(), `jex-wave2-${process.pid}-${round}.sock`)
  const srv = net.createServer((sock) => {
    sock.on('data', (chunk: Buffer) => {
      sock.end(`uds:${chunk.toString('utf8')}`)
    })
  })
  await new Promise<void>((resolve) => srv.listen(ipcPath, () => resolve()))
  const addrMatch = srv.address() === ipcPath
  const reply = await new Promise<string>((resolve, reject) => {
    const client = net.connect(ipcPath)
    let out = ''
    client.on('connect', () => {
      client.write('hello-uds')
    })
    client.on('data', (c: Buffer) => {
      out += c.toString('utf8')
    })
    client.on('end', () => resolve(out))
    client.on('error', reject)
  })
  await new Promise<void>((resolve) => srv.close(() => resolve()))
  return `${addrMatch}|${reply}`
}

async function main() {
  const isLong = process.argv[2] === 'long'
  const rounds = isLong ? 5 : 1
  let errOut = ''
  let ahOut = ''
  let tmOut = ''
  let sqOut = ''
  let udsOut = ''
  for (let i = 0; i < rounds; i++) {
    errOut = testErrorPrepareStackTrace()
    ahOut = await testAsyncHooksComplete()
    tmOut = await testTimersComplete()
    sqOut = await testSqliteComplete(i)
    udsOut = await testNetIpcSocket(i)
  }
  console.log('error:', errOut)
  console.log('async_hooks:', ahOut)
  console.log('timers:', tmOut)
  console.log('sqlite:', sqOut)
  console.log('net-uds:', udsOut)
}

await main()
