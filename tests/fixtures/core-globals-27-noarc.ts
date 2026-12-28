import os from 'node:os'
import util from 'node:util'

function runErrorsAndObjects() {
  const root = new Error('root')
  const te = new TypeError('bad', { cause: root })
  const agg = new AggregateError([te], 'all')
  console.log(
    te instanceof TypeError,
    te instanceof Error,
    te.cause === root,
    agg instanceof AggregateError,
    agg.errors.length,
  )

  const obj = Object.create(null, { b: { value: 2 } })
  const inherited = Object.create({ a: 1 })
  const frozen = Object.freeze({ x: 7 })
  console.log(
    inherited.a,
    obj.b,
    Object.getOwnPropertyNames(obj).join(','),
    Object.getOwnPropertyDescriptor(obj, 'b')?.value,
    Object.isFrozen(frozen),
    Object.isSealed(frozen),
    Object.isExtensible(frozen),
    Object.isFrozen(42),
  )

  const g1 = Object.groupBy([1, 2, 3], (n: number) => (n > 1 ? 'hi' : 'lo'))
  const g2 = Map.groupBy([1, 2, 3], (n: number) => n % 2)
  console.log(g1.lo.join(','), g1.hi.join(','), g2.get(1)?.join(','))

  const a = new Set([1, 2])
  const b = new Set([2, 3])
  console.log(
    [...a.union(b)].join(','),
    [...a.intersection(b)].join(','),
    [...a.difference(b)].join(','),
    [...a.symmetricDifference(b)].join(','),
    a.isSubsetOf(a.union(b)),
    a.union(b).isSupersetOf(a),
    a.isDisjointFrom(new Set([9])),
  )
  console.log(RegExp.escape('1a+b'))
}

function checkErrMap() {
  const enoent = process.platform === 'win32' ? -4058 : -2
  return util.getSystemErrorMap().get(enoent)?.[0]
}

function checkIfaces() {
  return Object.keys(os.networkInterfaces()).length > 0
}

function runProcessOsUtil() {
  process.exitCode = 0
  const enoent = process.platform === 'win32' ? -4058 : -2
  console.log(
    process.exitCode,
    typeof process.cpuUsage().user,
    Object.keys(process.resourceUsage()).length,
    process.stdout.isTTY === undefined || process.stdout.isTTY === true,
    typeof os.getPriority(),
    checkIfaces(),
  )
  console.log(
    util.getSystemErrorMessage(enoent),
    checkErrMap(),
    util.formatWithOptions({}, '%s:%d', 'k', 9),
    util.toUSVString('abc'),
    util.parseEnv('K=V\n').K,
    new util.MIMEType('application/json;charset=utf-8').toString(),
  )
}

runErrorsAndObjects()
runProcessOsUtil()
