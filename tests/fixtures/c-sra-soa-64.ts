function vec2(x: number, y: number) {
  return { x, y }
}

function addVec(a: { x: number; y: number }, b: { x: number; y: number }) {
  return { x: a.x + b.x, y: a.y + b.y }
}

function lenSq(v: { x: number; y: number }): number {
  return v.x * v.x + v.y * v.y
}

function runSraArc(): string {
  let acc = vec2(2, 3)
  for (let i = 0; i < 6; i++) {
    acc = addVec(acc, vec2(i, i + 1))
  }
  const box = { min: vec2(1, 2), max: vec2(5, 9) }
  let p = { x: 4, y: 9 }
  p = { x: p.y + 1, y: p.x }
  p.x += 2
  p.y++

  let a = 5
  let b = 8
  ;[a, b] = [b, a + 1]

  const t = [10, 20]
  t[1]++

  return `${lenSq(acc)}|${box.max.x - box.min.x}:${box.max.y - box.min.y}|${p.x},${p.y}|${a},${b}|${t[0]},${t[1]}`
}

function runSoaArc(): string {
  const pts: { x: number; y: number; mass: number }[] = []
  for (let i = 0; i < 12; i++) {
    pts.push({ x: i + 1, y: i + 2, mass: (i % 4) + 1 })
  }
  let total = 0
  for (let i = 0; i < pts.length; i++) {
    const p = pts[i]
    p.x = p.x * 1.25
    p.y = p.y + p.mass * 2
    total += p.x + p.y
  }
  return `${pts.length}|${total.toFixed(2)}`
}

class Point4D {
  x: number
  y: number
  z: number
  w: number
  constructor(x: number, y: number, z: number, w: number) {
    this.x = x
    this.y = y
    this.z = z
    this.w = w
  }
}

class NamedPoint4D extends Point4D {
  tag: string
  constructor(x: number, y: number, z: number, w: number, tag: string) {
    super(x, y, z, w)
    this.tag = tag
  }
}

class ChainNode {
  val: number
  next: unknown
  constructor(val: number, next: unknown, mode: string) {
    this.val = val
    const target = mode === 'self' ? this : mode === 'indirect' ? { back: this } : next
    this.next = target
  }
}

function runSlabAndJson(): string {
  const o5 = { a: 1, b: 2, c: 3, d: 4, e: 5 }
  const o8 = { a: 1, b: 2, c: 3, d: 4, e: 5, f: 6, g: 7, h: 8 }
  const np = new NamedPoint4D(1, 2, 3, 4, 'ok')
  const small = JSON.parse('{"a":1,"b":2,"c":3,"d":4,"e":5,"f":6,"g":7,"h":8}') as Record<
    string,
    number
  >
  const large = JSON.parse(
    '{"k1":1,"k2":2,"k3":3,"k4":4,"k5":5,"k6":6,"k7":7,"k8":8,"k9":9}',
  ) as Record<string, number>
  const dup = JSON.parse('{"a":1,"b":2,"a":7}') as { a: number; b: number }
  const protoObj = JSON.parse('{"__proto__":77,"k":1}') as Record<string, unknown>
  let errName = ''
  try {
    JSON.parse('{bad')
  } catch (e: unknown) {
    errName = (e as Error).name
  }
  return [
    o5.e + o8.h,
    `${np.x}:${np.w}:${np.tag}`,
    small.h + large.k9,
    `${dup.a},${dup.b}`,
    `${Object.prototype.hasOwnProperty.call(protoObj, '__proto__')}:${String(Object.getOwnPropertyDescriptor(protoObj, '__proto__')?.value)}`,
    errName,
  ].join('|')
}

let warmSum = 0
for (let i = 0; i < 5; i++) {
  const node = new ChainNode(i, null, 'none')
  warmSum += node.val
}

const arg = process.argv[2] ?? ''
if (arg === 'self-cycle') {
  const bad = new ChainNode(99, null, 'self')
  console.log(bad.val)
} else if (arg === 'indirect-cycle') {
  const bad = new ChainNode(100, null, 'indirect')
  console.log(bad.val)
}

console.log([runSraArc(), runSoaArc(), runSlabAndJson(), warmSum].join('||'))
