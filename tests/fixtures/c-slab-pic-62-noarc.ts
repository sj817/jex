type ReadShape = {
  x: number
  tag: string
  calc: (d: number) => number
}

function noThrowCalc(a: number, b: number): number {
  return a * 5 + b
}

function leafFail(v: number): number {
  if (v < 0) throw new Error('neg62')
  return v
}

function midFail(v: number): number {
  return leafFail(v) + 10
}

function inspectShape(s: ReadShape, d: number): string {
  return `${s.tag}:${s.x}:${s.calc(d)}`
}

const rounds = process.argv[2] === 'long' ? 500 : 4
let out = ''

for (let r = 0; r < rounds; r++) {
  const a0: number[] = []
  const a4 = [1, 2, 3, 4]
  const a8 = [1, 2, 3, 4, 5, 6, 7, 8]
  const a12 = [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12]
  const o0 = {}
  const o4 = { a: 1, b: 2, c: 3, d: 4 }
  const o8 = { a: 1, b: 2, c: 3, d: 4, e: 5, f: 6, g: 7, h: 8 }
  const o10 = { a: 1, b: 2, c: 3, d: 4, e: 5, f: 6, g: 7, h: 8, i: 9, j: 10 }

  const shapes: ReadShape[] = [
    { x: r, tag: 's0', k0: 1, calc: (d: number) => d + 1 } as ReadShape,
    { tag: 's1', x: r + 1, k1: 2, calc: (d: number) => d + 2 } as ReadShape,
    { k2: 3, x: r + 2, tag: 's2', calc: (d: number) => d + 3 } as ReadShape,
    { k3: 4, tag: 's3', x: r + 3, calc: (d: number) => d + 4 } as ReadShape,
    { k4: 5, x: r + 4, tag: 's4', calc: (d: number) => d + 5 } as ReadShape,
    { tag: 's5', k5: 6, x: r + 5, calc: (d: number) => d + 6 } as ReadShape,
  ]
  const picOut = inspectShape(shapes[r % 6], 3)

  let errOk = ''
  try {
    midFail(-1)
  } catch (e: unknown) {
    const err = e as Error
    const st = err.stack ?? ''
    errOk = `${err.message}:${st.includes('leafFail') && st.includes('midFail')}`
  }

  let helperOk = 0
  try {
    helperOk = noThrowCalc(r, 7)
  } catch {
    helperOk = -1
  }

  out = [
    a0.length,
    a4.length,
    a8.length,
    a12.length,
    Object.keys(o0).length,
    Object.keys(o4).length,
    Object.keys(o8).length,
    Object.keys(o10).length,
    picOut,
    errOk,
    helperOk,
  ].join('|')
}

console.log(out)
