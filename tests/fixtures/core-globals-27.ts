import os from 'node:os'
import util from 'node:util'

function testErrors() {
  const root = new Error('root')
  const te = new TypeError('bad type', { cause: root })
  const re = RangeError('bad range', { cause: 42 })
  const se = new SyntaxError('bad syntax')
  const refe = ReferenceError('missing ref')
  const ue = new URIError('bad uri')
  const ee = EvalError('bad eval')
  const agg = new AggregateError([te, re], 'combined', { cause: 'why' })

  console.log(
    te instanceof TypeError,
    te instanceof Error,
    te instanceof RangeError,
    te.name,
    te.message,
    te.cause === root,
  )
  console.log(re instanceof RangeError, re instanceof Error, re.cause)
  console.log(se instanceof SyntaxError, refe instanceof ReferenceError, ue instanceof URIError, ee instanceof EvalError)
  console.log(agg instanceof AggregateError, agg instanceof Error, agg.errors.length, agg.message, agg.cause)
}

function testObjectAndSet() {
  const nullProto = Object.create(null)
  nullProto.x = 10
  nullProto['y'] = 20
  console.log(nullProto.x, nullProto.y, Object.keys(nullProto).join(','))

  const withProps = Object.create({ base: 1 }, { extra: { value: 99 } })
  console.log(withProps.base, withProps.extra)

  const target: Record<string, number> = { a: 1 }
  Object.defineProperty(target, 'b', {
    value: 2,
    writable: true,
    enumerable: true,
    configurable: true,
  })
  const desc = Object.getOwnPropertyDescriptor(target, 'b')
  console.log(target.b, desc?.value, desc?.writable, desc?.configurable)

  const frozen = Object.freeze({ n: 1 })
  let frozenCaught = false
  try {
    frozen.n = 2
  } catch (e) {
    frozenCaught = e instanceof TypeError
  }
  const sealed = Object.seal({ n: 1 })
  sealed.n = 5
  let sealedAddCaught = false
  try {
    ;(sealed as Record<string, number>).m = 6
  } catch (e) {
    sealedAddCaught = e instanceof TypeError
  }
  const nonExt = Object.preventExtensions({ n: 1 })
  let nonExtCaught = false
  try {
    ;(nonExt as Record<string, number>).k = 2
  } catch (e) {
    nonExtCaught = e instanceof TypeError
  }
  console.log(
    Object.isFrozen(frozen),
    frozenCaught,
    Object.isSealed(sealed),
    sealed.n,
    sealedAddCaught,
    Object.isExtensible(nonExt),
    nonExtCaught,
    Object.isFrozen(1),
    Object.isSealed('x'),
    Object.isExtensible(null),
  )

  const names = Object.getOwnPropertyNames([10, 20])
  console.log(names.join(','), Object.getOwnPropertyDescriptor('hi', 1)?.value)

  const gObj = Object.groupBy(['ant', 'bear', 'ape'], (w: string) => w[0])
  const gMap = Map.groupBy([1, 2, 3, 4], (n: number) => n % 2)
  console.log(gObj.a.join('+'), gObj.b.join('+'), gMap.get(0)?.join(','), gMap.get(1)?.join(','))

  const s1 = new Set([1, 2, 3])
  const s2 = new Set([2, 3, 4])
  const sSub = new Set([1, 2])
  const sDis = new Set([8, 9])
  console.log(
    [...s1.union(s2)].join(','),
    [...s1.intersection(s2)].join(','),
    [...s1.difference(s2)].join(','),
    [...s1.symmetricDifference(s2)].join(','),
    sSub.isSubsetOf(s1),
    s1.isSupersetOf(sSub),
    s1.isDisjointFrom(sDis),
    s1.isDisjointFrom(s2),
  )

  const setLike = {
    size: 2,
    has: (v: number) => v === 2 || v === 5,
    keys: () => [2, 5].values(),
  }
  console.log([...s1.intersection(setLike)].join(','), [...s1.union(setLike)].join(','))
}

function testRegexAndWeak() {
  console.log(
    RegExp.escape(''),
    RegExp.escape('foo'),
    RegExp.escape('123'),
    RegExp.escape('_ok'),
    RegExp.escape('a.b*c+d?^$()[]{}|/\\'),
    RegExp.escape('a-b,c=d:e;f'),
    RegExp.escape('hi\t\n\r world'),
  )
  let escTypeErr = false
  const badNum: unknown = 123
  const badStr: unknown = 'nope'
  try {
    RegExp.escape(badNum as string)
  } catch (e) {
    escTypeErr = e instanceof TypeError
  }
  console.log(escTypeErr)

  const wm = new WeakMap<object, { tag: string }>()
  const ws = new WeakSet<object>()
  const k1 = { id: 1 }
  const k2 = { id: 2 }
  wm.set(k1, { tag: 'one' }).set(k2, { tag: 'two' })
  ws.add(k1).add(k2)
  console.log(wm.has(k1), wm.get(k1)?.tag, wm.delete(k2), wm.has(k2), wm.get(badNum as object))
  console.log(ws.has(k1), ws.delete(k2), ws.has(k2), ws.has(badStr as object))

  let badWmKey = false
  try {
    wm.set(badNum as object, { tag: 'x' })
  } catch (e) {
    badWmKey = e instanceof TypeError
  }
  let badWsKey = false
  try {
    ws.add(badStr as object)
  } catch (e) {
    badWsKey = e instanceof TypeError
  }
  console.log(badWmKey, badWsKey)

  // Deterministic drop when temporary key leaves scope
  const attachTemp = (map: WeakMap<object, number[]>, set: WeakSet<object>) => {
    const temp = { ephemeral: true }
    map.set(temp, [1, 2, 3, 4])
    set.add(temp)
    return map.has(temp) && set.has(temp)
  }
  console.log(attachTemp(wm, ws))
}

function testOsIfaces() {
  const ifaces = os.networkInterfaces()
  const names = Object.keys(ifaces)
  let hasLoopback = false
  for (const name of names) {
    const list = ifaces[name]
    if (!list) continue
    for (const item of list) {
      if (item.internal && (item.address === '127.0.0.1' || item.address === '::1')) {
        hasLoopback = true
      }
    }
  }
  const prio = os.getPriority()
  os.setPriority(prio)
  console.log(names.length > 0, hasLoopback, typeof prio, os.getPriority() === prio)
}

function testErrMap() {
  const enoent = process.platform === 'win32' ? -4058 : -2
  const errMap = util.getSystemErrorMap()
  const ent = errMap.get(enoent)
  console.log(
    util.getSystemErrorMessage(enoent),
    errMap.size > 20,
    ent ? ent[0] : '',
    ent ? ent[1] : '',
    util.formatWithOptions({ colors: false }, '%s=%d', 'n', 7),
    util.toUSVString('plain-ok'),
  )
}

function testProcessOsUtil() {
  console.log(process.exitCode)
  process.exitCode = 5
  console.log(process.exitCode)
  process.exitCode = 0
  console.log(process.exitCode)

  const c1 = process.cpuUsage()
  const c2 = process.cpuUsage(c1)
  const ru = process.resourceUsage()
  console.log(
    typeof c1.user,
    typeof c1.system,
    c2.user >= 0,
    c2.system >= 0,
    typeof ru.maxRSS,
    typeof ru.userCPUTime,
    Object.keys(ru).length,
    process.stdin.isTTY === undefined || process.stdin.isTTY === true,
    process.stdout.isTTY === undefined || process.stdout.isTTY === true,
    process.stderr.isTTY === undefined || process.stderr.isTTY === true,
  )

  testOsIfaces()
  testErrMap()

  const parsed = util.parseEnv(
    '# header\nA=1 # inline\nexport B=two\nC="line1\\nline2"\nD=\'raw\\nval\'\nA=override\n',
  )
  console.log(parsed.A, parsed.B, JSON.stringify(parsed.C), parsed.D)

  const mime = new util.MIMEType('Text/JavaScript; Charset=UTF-8; Foo=Bar')
  console.log(
    mime instanceof util.MIMEType,
    mime.type,
    mime.subtype,
    mime.essence,
    mime.params.get('charset'),
    mime.params.has('foo'),
    mime.toString(),
  )
  mime.subtype = 'plain'
  mime.params.set('v', '1')
  mime.params.delete('foo')
  const pairs: string[] = []
  for (const [k, v] of mime.params) pairs.push(`${k}:${v}`)
  console.log(mime.toString(), mime.toJSON(), pairs.join('|'))
}

testErrors()
testObjectAndSet()
testRegexAndWeak()
testProcessOsUtil()

if (process.argv[2] === 'long') {
  const wm = new WeakMap<object, object>()
  const ws = new WeakSet<object>()
  for (let i = 0; i < 2000; i++) {
    const k = { i }
    wm.set(k, { nested: [i, i + 1] })
    ws.add(k)
    const e = new TypeError('e', { cause: k })
    const s = new Set([1, 2]).union(new Set([2, 3]))
    const m = new util.MIMEType('text/plain;a=1')
    if (e.name.length === 0 || s.size !== 3 || m.essence !== 'text/plain') throw new Error('bad')
  }
  console.log('long-ok')
}
