function boom(i: number) {
  throw new Error('bad' + i)
}
function fallback(x: any = boom(5), y: any = null) {
  return [x, y]
}
function run(i: number) {
  try {
    try {
      if (i === 0) return ['return', i].join()
      if (i === 1) throw { msg: 'object' + i }
      if (i === 2) throw undefined
      return 'ok' + i
    } catch (e: any) {
      if (e === undefined) throw 'again'
      return e.msg
    } finally {
      if (i === 1) return 'override'
      if (i === 3) throw Error('final')
    }
  } catch (e: any) {
    if (e instanceof Error) return e.name + ':' + e.message
    return e
  }
}
console.log([0, 1, 2, 3, 4].map(run).join('|'))
let calls = 0
try {
  console.log('skip' + 1, [1, 2], boom(1), ++calls)
} catch (e: any) {
  console.log(e.message, calls)
}
try {
  fallback(undefined, [1, 2])
} catch ({ message }: any) {
  console.log(message)
}
try {
  console.log(
    [1, 2, 3].map((x) => {
      if (x === 2) boom(2)
      return { x }
    }),
  )
} catch (e: any) {
  console.log(e.message)
}
try {
  console.log(['x'].reduce((s, x) => boom(3), ['sum']))
} catch {
  console.log('caught')
}
try {
  throw ['a', 'b']
} catch ([a, b]: any) {
  console.log(a, b)
}
class Broken {
  bad = boom(4)
}
try {
  new Broken()
} catch (e: any) {
  console.log(e.message)
}
function recover() {
  try {
    throw ['lost']
  } finally {
    return 'saved'
  }
}
console.log(recover())
function override() {
  try {
    return [1, 2]
  } finally {
    throw Error('replacement')
  }
}
try {
  override()
} catch (e: any) {
  console.log(e.message)
}
let finalCount = 0
for (let i = 0; i < 3; i++) {
  try {
    throw [i]
  } finally {
    finalCount++
    if (i === 1) break
    continue
  }
}
console.log(finalCount)
try {
  console.log(...[1, 2], boom(8))
} catch (e: any) {
  console.log(e.message)
}
try {
  throw null
} catch (e) {
  console.log(e === null)
}
const count = process.argv[2] === 'long' ? 10000 : 2
let last = ''
for (let i = 0; i < count; i++) {
  try {
    last = 'temp' + i + boom(i)
  } catch (e: any) {
    last = e.message
  } finally {
    void [i]
  }
}
console.log(last)
if (process.argv[2] === 'uncaught') boom(9)
