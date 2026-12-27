const k1 = { id: 1 }
const k2 = { id: 2 }
const m = new Map<any, any>()
const alias = m
console.log(m.set('a', 1).set('b', 2).set(k1, 10) === alias, alias.size)
alias.set('a', 100)
console.log(Array.from(m.keys()).length, m.get('a'), m.delete('a'), m.delete('a'))
m.set('a', 200)
m.set(NaN, 'nan')
m.set(-0, 'neg0')
m.set(0, 'pos0')
m.set()
console.log(
  m.size,
  m.get(NaN),
  m.get(-0),
  m.has(undefined),
  m.get(undefined),
  m.delete(NaN),
  m.delete(undefined),
)
const orderAfter: string[] = []
for (const [k, v] of m) orderAfter.push(`${k === k1 ? 'k1' : k}=${v}`)
console.log(orderAfter.join(','))
m.clear()
console.log(m.size, m.has('b'))

const s = new Set<any>()
const sAlias = s
console.log(s.add('x').add('y').add('x').add(NaN).add(-0).add(k1) === sAlias, sAlias.size)
console.log(s.delete('x'), s.delete('x'), s.delete(0))
s.add('x')
const sOrder: string[] = []
for (const v of s) sOrder.push(v === k1 ? 'k1' : `${v}`)
console.log(sOrder.join(','))
s.clear()
console.log(s.size)

// Live mutation during Map / Set iteration (ECMA-262 order)
const liveMap = new Map([
  ['a', 1],
  ['b', 2],
  ['c', 3],
])
const visitedMap: string[] = []
for (const [k, v] of liveMap) {
  visitedMap.push(`${k}:${v}`)
  if (k === 'a') {
    liveMap.delete('b')
    liveMap.set('c', 30)
    liveMap.set('d', 4)
  }
}
console.log(visitedMap.join('|'))

const liveSet = new Set(['a', 'b'])
const visitedSet: string[] = []
liveSet.forEach((v) => {
  visitedSet.push(v)
  if (v === 'a') {
    liveSet.clear()
    liveSet.add('fresh')
  }
})
console.log(visitedSet.join('|'))

// Single-pass stateful iterators with .next()
const iterMap = new Map([
  ['p', 1],
  ['q', 2],
  ['r', 3],
])
const it = iterMap.entries()
const step1 = it.next()
const restEntries: string[] = []
for (const [k, v] of it) restEntries.push(`${k}=${v}`)
const afterDone = it.next()
iterMap.set('late', 4)
const stillDone = it.next()
console.log(
  step1.done,
  step1.value[0],
  step1.value[1],
  restEntries.join(','),
  afterDone.done,
  afterDone.value,
  stillDone.done,
  [...it].length,
)

const sit = new Set([10, 20]).values()
const s1 = sit.next()
const s2 = sit.next()
const s3 = sit.next()
console.log(s1.value, s1.done, s2.value, s2.done, s3.value, s3.done)

const ait = ['u', 'v'].entries()
const a1 = ait.next()
console.log(a1.value[0], a1.value[1], a1.done, Array.from(ait).length)

// Object.assign mutating existing objects and class instances
class Box {
  x = 1
}
const target: any = { a: 1, b: 2 }
const targetAlias = target
const ret = Object.assign(target, { b: 20, c: 30 }, target, { a: 10 })
const box = new Box()
Object.assign(box, { x: 9, y: 8 })
console.log(
  ret === targetAlias,
  Object.keys(targetAlias).join(','),
  targetAlias.a,
  targetAlias.b,
  targetAlias.c,
  box.x,
  (box as any).y,
)

// Stress test: deletion compaction & zero leaks
const count = process.argv[2] === 'long' ? 10000 : 20
const churn = new Map<any, any>()
const churnSet = new Set<any>()
for (let i = 0; i < count; i++) {
  const key = 'k' + i
  churn.set(key, { i })
  churnSet.add(key)
  if (i >= 5) {
    churn.delete('k' + (i - 5))
    churnSet.delete('k' + (i - 5))
  }
}
console.log(churn.size, churnSet.size, churn.get('k' + (count - 1)).i)
churn.clear()
churnSet.clear()

// Cycle detection across Map, Set, iterators and Object.assign
const cm = new Map<any, any>()
const cs = new Set<any>()
if (process.argv[2] === 'map-val') cm.set('self', cm)
if (process.argv[2] === 'map-key') cm.set(cm, 1)
if (process.argv[2] === 'map-deep') {
  const wrap = [cm]
  cm.set('nested', wrap)
}
if (process.argv[2] === 'map-iter') cm.set('it', cm.keys())
if (process.argv[2] === 'map-back') {
  const node: any = { link: null }
  cm.set('node', node)
  node.link = cm
}
if (process.argv[2] === 'set-self') cs.add(cs)
if (process.argv[2] === 'set-deep') cs.add([cs])
if (process.argv[2] === 'set-iter') cs.add(cs.values())
if (process.argv[2] === 'assign-cycle') {
  const node: any = { id: 1 }
  Object.assign(node, { self: node })
}
if (process.argv[2] === 'bad-assign') {
  Object.assign(cm as any, { a: 1 })
}
console.log(k2.id)
