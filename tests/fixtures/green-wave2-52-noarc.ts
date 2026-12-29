// Stage 24 Wave-2 --no-arc parity test (runs identically in ARC, --no-arc, and Node 24):
// Error.prepareStackTrace + CallSite, async_hooks read-only APIs, sqlite UDF/aggregate/Session/constants.
import {
  asyncWrapProviders,
  executionAsyncId,
  executionAsyncResource,
  triggerAsyncId,
} from 'node:async_hooks'
import { constants as sqliteConst, DatabaseSync } from 'node:sqlite'

function makeErrNoArc(): Error {
  return new Error('noarc-52')
}

function testErrorNoArc(): string {
  const orig = (Error as any).prepareStackTrace
  ;(Error as any).prepareStackTrace = (err: Error, sites: any[]) =>
    `${err.message}@${sites[0].getFunctionName()}:${sites[0].getLineNumber() > 0}`
  const s1 = makeErrNoArc().stack
  ;(Error as any).prepareStackTrace = orig
  const s2 = makeErrNoArc().stack
  return `${s1}|${typeof s2 === 'string' && s2.includes('noarc-52')}`
}

function testAsyncHooksNoArc(): string {
  const same = executionAsyncResource() === executionAsyncResource()
  return `${executionAsyncId() >= 0}|${triggerAsyncId() >= 0}|${same}|${typeof asyncWrapProviders.PROMISE === 'number'}`
}

function testSqliteNoArc(): string {
  const db = new DatabaseSync(':memory:')
  db.exec('CREATE TABLE t (id INTEGER PRIMARY KEY, n INTEGER)')
  db.function('triple', (x: number) => x * 3)
  db.aggregate('sum_plus', {
    start: 10,
    step: (a: number, b: number) => a + b,
  })
  const ses = db.createSession()
  db.exec('INSERT INTO t VALUES (1, 5), (2, 7)')
  const cs = ses.changeset()
  ses.close()
  const r1 = db.prepare('SELECT triple(6) AS v, sum_plus(n) AS s FROM t').get() as any

  const db2 = new DatabaseSync(':memory:')
  db2.exec('CREATE TABLE t (id INTEGER PRIMARY KEY, n INTEGER)')
  const ok = db2.applyChangeset(cs)
  const r2 = db2.prepare('SELECT SUM(n) AS s FROM t').get() as any
  db2.close()
  db.close()
  return `${r1.v}|${r1.s}|${ok}|${r2.s}|${sqliteConst.SQLITE_CHANGESET_REPLACE}`
}

const rounds = process.argv[2] === 'long' ? 10 : 1
let a = ''
let b = ''
let c = ''
for (let i = 0; i < rounds; i++) {
  a = testErrorNoArc()
  b = testAsyncHooksNoArc()
  c = testSqliteNoArc()
}
console.log('err:', a)
console.log('ah:', b)
console.log('sq:', c)
