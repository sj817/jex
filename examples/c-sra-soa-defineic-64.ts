// 1. Cross-function inlining + SRA (vec2, addVec, lenSq, nested objects, whole-record & tuple swaps)
function vec2(x: number, y: number) {
  return { x, y }
}

function addVec(a: { x: number; y: number }, b: { x: number; y: number }) {
  return { x: a.x + b.x, y: a.y + b.y }
}

function lenSq(v: { x: number; y: number }): number {
  return v.x * v.x + v.y * v.y
}

function testInliningAndSra(): string {
  let acc = vec2(1, 2)
  for (let i = 0; i < 10; i++) {
    acc = addVec(acc, vec2(i, i * 2))
  }
  const box = { min: vec2(2, 3), max: vec2(10, 15) }
  const span = (box.max.x - box.min.x) * (box.max.y - box.min.y)

  let p = { x: 3, y: 7 }
  p = { x: p.y + 1, y: p.x }

  let a = 10
  let b = 20
  ;[a, b] = [b, a + 1]

  return `${lenSq(acc)}|${span}|${p.x},${p.y}|${a},${b}`
}

// 2. SoA array-of-objects decomposition
function testSoaParticles(): string {
  const pts: { x: number; y: number; mass: number }[] = []
  for (let i = 0; i < 8; i++) {
    pts.push({ x: i + 1, y: i * 2 + 1, mass: (i % 3) + 1 })
  }
  let energy = 0
  for (let i = 0; i < pts.length; i++) {
    const p = pts[i]
    p.x = p.x * 1.25
    p.y = p.y + p.mass * 0.5
    energy += p.x * p.mass + p.y
  }
  return `${pts.length}|${energy.toFixed(2)}`
}

// 3. 5..8-property object literals (b16 slab pool) & DefineIC + inst_cap_hint classes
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
  normSq(): number {
    return this.x * this.x + this.y * this.y + this.z * this.z + this.w * this.w
  }
}

class LabeledPoint4D extends Point4D {
  label: string
  tag: number
  constructor(x: number, y: number, z: number, w: number, label: string, tag: number) {
    super(x, y, z, w)
    this.label = label
    this.tag = tag
  }
  summary(): string {
    return `${this.label}:${this.tag}:${this.normSq()}`
  }
}

function testSlab16AndDefineIc(): string {
  const o5 = { a: 1, b: 2, c: 3, d: 4, e: 5 }
  const o6 = { a: 1, b: 2, c: 3, d: 4, e: 5, f: 6 }
  const o7 = { a: 1, b: 2, c: 3, d: 4, e: 5, f: 6, g: 7 }
  const o8 = { a: 1, b: 2, c: 3, d: 4, e: 5, f: 6, g: 7, h: 8 }
  const litSum =
    o5.a + o5.e + (o6.a + o6.f) + (o7.a + o7.g) + (o8.a + o8.h)

  let acc = 0
  let last = ''
  for (let i = 0; i < 8; i++) {
    const pt = new LabeledPoint4D(i, i + 1, i + 2, i + 3, `p${i}`, i * 10)
    acc += pt.normSq()
    last = pt.summary()
  }
  return `${litSum}|${acc}|${last}`
}

// 4. JSON.parse (<=8 keys, >8 keys, duplicate keys, __proto__, SyntaxError)
function testJsonParse64(): string {
  const small = JSON.parse('{"a":1,"b":2,"c":3,"d":4,"e":5,"f":6,"g":7,"h":8}') as Record<
    string,
    number
  >
  const large = JSON.parse(
    '{"k1":1,"k2":2,"k3":3,"k4":4,"k5":5,"k6":6,"k7":7,"k8":8,"k9":9,"k10":10}',
  ) as Record<string, number>
  const dup = JSON.parse('{"x":1,"y":2,"x":9,"z":3}') as { x: number; y: number; z: number }
  const protoObj = JSON.parse('{"__proto__":42,"ok":true}') as Record<string, unknown>
  const hasOwnProto = Object.prototype.hasOwnProperty.call(protoObj, '__proto__')
  const protoVal = Object.getOwnPropertyDescriptor(protoObj, '__proto__')?.value

  let badKind = ''
  try {
    JSON.parse('{"broken": [1, 2,]}')
  } catch (e: unknown) {
    badKind = (e as Error).name
  }

  return [
    small.a + small.h,
    large.k1 + large.k10,
    `${dup.x},${dup.y},${dup.z},${Object.keys(dup).join('')}`,
    `${hasOwnProto}:${String(protoVal)}:${String(protoObj.ok)}`,
    badKind,
  ].join('|')
}

console.log('SRA64:', testInliningAndSra())
console.log('SOA64:', testSoaParticles())
console.log('IC64:', testSlab16AndDefineIc())
console.log('JSON64:', testJsonParse64())
