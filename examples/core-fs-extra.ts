import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'
import util from 'node:util'

const cause = new RangeError('out of bounds')
const err = new TypeError('bad input', { cause })
console.log(err.name, err.message, err instanceof TypeError, err instanceof Error, err.cause === cause)

const agg = new AggregateError([err, cause], 'multi')
console.log(agg instanceof AggregateError, agg.errors.length)

const obj = Object.create(null)
obj.a = 1
obj.b = 2
Object.freeze(obj)
console.log(Object.isFrozen(obj), Object.isSealed(obj), Object.isExtensible(obj), Object.getOwnPropertyNames(obj).join(','))

const grouped = Object.groupBy([1, 2, 3, 4], (n: number) => (n % 2 === 0 ? 'even' : 'odd'))
console.log(grouped.even.join(','), grouped.odd.join(','))

const a = new Set([1, 2, 3])
const b = new Set([2, 3, 4])
console.log([...a.union(b)].join(','), [...a.intersection(b)].join(','), [...a.difference(b)].join(','))
console.log(RegExp.escape('a.b+c'))

const wm = new WeakMap<object, string>()
const key = { k: 1 }
wm.set(key, 'held')
console.log(wm.has(key), wm.get(key))

const env = util.parseEnv('# comment\nexport FOO=bar\nQUOTED="hello\\nworld"\n')
console.log(env.FOO, JSON.stringify(env.QUOTED))

const mime = new util.MIMEType('text/JavaScript; Charset=UTF-8')
console.log(mime.essence, mime.params.get('charset'))

const sfs = fs.statfsSync(os.tmpdir())
console.log(typeof sfs.bsize, sfs.bsize > 0, typeof os.getPriority(), typeof process.cpuUsage().user)
console.log(path.basename(os.tmpdir()).length > 0)
