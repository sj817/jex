function vec2(x: number, y: number) {
  return { x, y }
}

function addVec(a: { x: number; y: number }, b: { x: number; y: number }) {
  return { x: a.x + b.x, y: a.y + b.y }
}

function lenSq(v: { x: number; y: number }): number {
  return v.x * v.x + v.y * v.y
}

function runNoArcSra(): string {
  let acc = vec2(1, 1)
  for (let i = 0; i < 5; i++) {
    acc = addVec(acc, vec2(i, i * 3))
  }
  let p = { x: 7, y: 11 }
  p = { x: p.y, y: p.x }

  let a = 3
  let b = 9
  ;[a, b] = [b, a]

  return `${lenSq(acc)}|${p.x},${p.y}|${a},${b}`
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
  sum(): number {
    return this.x + this.y + this.z + this.w
  }
}

function runNoArcObjectsAndJson(): string {
  const o6 = { a: 1, b: 2, c: 3, d: 4, e: 5, f: 6 }
  const pt = new Point4D(2, 4, 6, 8)
  const small = JSON.parse('{"a":1,"b":2,"c":3,"d":4,"e":5,"f":6}') as Record<string, number>
  const large = JSON.parse(
    '{"k1":1,"k2":2,"k3":3,"k4":4,"k5":5,"k6":6,"k7":7,"k8":8,"k9":9,"k10":10}',
  ) as Record<string, number>
  const dup = JSON.parse('{"x":1,"y":2,"x":5}') as { x: number; y: number }
  const protoObj = JSON.parse('{"__proto__":19,"v":2}') as Record<string, unknown>
  let errName = ''
  try {
    JSON.parse('{"bad":')
  } catch (e: unknown) {
    errName = (e as Error).name
  }
  return [
    o6.a + o6.f,
    pt.sum(),
    small.f + large.k10,
    `${dup.x},${dup.y}`,
    `${Object.prototype.hasOwnProperty.call(protoObj, '__proto__')}:${String(Object.getOwnPropertyDescriptor(protoObj, '__proto__')?.value)}`,
    errName,
  ].join('|')
}

console.log(`${runNoArcSra()}||${runNoArcObjectsAndJson()}`)
