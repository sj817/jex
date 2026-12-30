type ShapeObj = {
  x: number
  tag: string
  score: (d: number) => number
}

function noThrowAdd(a: number, b: number): number {
  return a * 2 + b
}

function throwLeaf(flag: boolean): number {
  if (flag) throw new Error('leaf62')
  return 1
}

function throwOuter(flag: boolean): number {
  return throwLeaf(flag) + 1
}

async function fastAwait(n: number): Promise<number> {
  const x = await 42
  return x + n
}

async function nestedAwait(n: number): Promise<number> {
  const a = await fastAwait(n)
  const b = await (n + 1)
  return a + b
}

const rounds = process.argv[2] === 'long' ? 500 : 4
let summary = ''

for (let r = 0; r < rounds; r++) {
  const a0: number[] = []
  const a4 = [1, 2, 3, 4]
  const a8 = [1, 2, 3, 4, 5, 6, 7, 8]
  const aGrow = [1, 2]
  for (let i = 2; i < 30; i++) aGrow.push(i)
  const head = aGrow.shift()
  const cut = aGrow.splice(1, 2, 99)

  const o: Record<string, number> = { k0: r }
  for (let i = 1; i < 12; i++) o[`k${i}`] = i
  delete o.k4
  delete o.k10

  const poly: ShapeObj[] = [
    { x: r, tag: 'a', p0: 1, score: (d: number) => d + 1 } as ShapeObj,
    { tag: 'b', x: r + 1, p1: 2, score: (d: number) => d + 2 } as ShapeObj,
    { p2: 3, x: r + 2, tag: 'c', score: (d: number) => d + 3 } as ShapeObj,
    { p3: 4, tag: 'd', x: r + 3, score: (d: number) => d + 4 } as ShapeObj,
  ]
  let picAcc = 0
  for (let i = 0; i < 4; i++) {
    poly[i].x += 1
    picAcc += poly[i].x + poly[i].score(1)
  }

  let caught = ''
  try {
    throwOuter(true)
  } catch (e: unknown) {
    const err = e as Error
    const st = err.stack ?? ''
    caught = `${err.message}:${st.includes('throwLeaf') && st.includes('throwOuter')}`
  }

  const badPrim = {
    [Symbol.toPrimitive]() {
      throw new TypeError('prim62')
    },
  }
  let primErr = ''
  try {
    primErr = String((badPrim as unknown as number) - 0)
  } catch (e: unknown) {
    primErr = (e as Error).name
  }

  summary = [
    a0.length,
    a4.length,
    a8.length,
    head,
    cut.length,
    aGrow.length,
    Object.keys(o).length,
    picAcc,
    noThrowAdd(r, 3),
    caught,
    primErr,
  ].join(':')
}

const asyncSum = await nestedAwait(5)
console.log(summary, asyncSum)
