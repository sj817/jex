import fs from 'node:fs'
import fsp from 'node:fs/promises'
import os from 'node:os'
import path from 'node:path'
import readline from 'node:readline'
import { Readable } from 'node:stream'

function* basicGen(start: number) {
  const a: any = yield start
  const b: any = yield start + a
  return a * 10 + b
}

function* subGen() {
  yield 'x'
  yield 'y'
  return 42
}

function* delegatingGen() {
  const r = yield* subGen()
  yield `ret:${r}`
  yield* [1, 2]
}

function* finallyGen(log: string[]) {
  try {
    yield 1
    yield 2
  } catch (e: any) {
    log.push(`caught:${e.message}`)
    yield 99
  } finally {
    log.push('fin')
  }
}

class SeqBox {
  prefix: string
  constructor(prefix: string) {
    this.prefix = prefix
  }
  *items() {
    yield `${this.prefix}1`
    yield `${this.prefix}2`
  }
  async *asyncItems() {
    yield await Promise.resolve(`${this.prefix}A`)
    yield await Promise.resolve(`${this.prefix}B`)
  }
}

async function* asyncSub() {
  yield Promise.resolve(10)
  yield 20
  return 'sub-done'
}

async function* asyncMain(log: string[]) {
  try {
    const r = yield* asyncSub()
    yield r
    yield* [30, 40]
  } finally {
    log.push('afin')
  }
}

function testSyncGenerators() {
  const g = basicGen(5)
  const r0 = g.next(999)
  const r1 = g.next(3)
  const r2 = g.next(7)
  const r3 = g.next(1)

  const del = [...delegatingGen()].join(',')

  const logRet: string[] = []
  const gr = finallyGen(logRet)
  const gr1 = gr.next()
  const gr2 = gr.return(77)

  const logThrow: string[] = []
  const gt = finallyGen(logThrow)
  const gt1 = gt.next()
  const gt2 = gt.throw(new Error('oops'))
  const gt3 = gt.next()

  const genExpr = function* (n: number) {
    for (let i = 0; i < n; i++) yield i * i
  }
  const [e0, e1, e2] = genExpr(3)

  const customIter = {
    [Symbol.iterator]: function* () {
      yield 'c1'
      yield 'c2'
    },
  }
  const objGen = {
    tag: 'og',
    *make() {
      yield `${this.tag}:a`
      yield `${this.tag}:b`
    },
  }
  const box = new SeqBox('B')
  const selfEq = g[Symbol.iterator]() === g

  return [
    `${r0.value}/${r0.done}`,
    `${r1.value}/${r1.done}`,
    `${r2.value}/${r2.done}`,
    `${r3.value}/${r3.done}`,
    del,
    `${gr1.value}/${gr2.value}/${gr2.done}/${logRet.join(',')}`,
    `${gt1.value}/${gt2.value}/${gt3.done}/${logThrow.join(',')}`,
    `${e0},${e1},${e2}`,
    Array.from(customIter).join(','),
    [...objGen.make()].join(','),
    [...box.items()].join(','),
    selfEq,
  ].join('|')
}

async function testAsyncGenerators() {
  const log1: string[] = []
  const vals: any[] = []
  for await (const v of asyncMain(log1)) vals.push(v)

  const log2: string[] = []
  const partial: any[] = []
  for await (const v of asyncMain(log2)) {
    partial.push(v)
    if (partial.length === 2) break
  }

  const ag = async function* () {
    const x: any = yield 1
    return x + 5
  }()
  const p1 = ag.next()
  const p2 = ag.next(10)
  const [a1, a2] = await Promise.all([p1, p2])
  const selfEq = ag[Symbol.asyncIterator]() === ag

  const box = new SeqBox('X')
  const boxOut: string[] = []
  for await (const s of box.asyncItems()) boxOut.push(s)

  return [
    vals.join(','),
    log1.join(','),
    partial.join(','),
    log2.join(','),
    `${a1.value}/${a1.done}/${a2.value}/${a2.done}`,
    selfEq,
    boxOut.join(','),
  ].join('|')
}

async function testForAwaitAdapters() {
  // 1. Custom [Symbol.asyncIterator]
  const custom = {
    [Symbol.asyncIterator]() {
      let i = 0
      return {
        async next() {
          if (i < 3) {
            i++
            return { value: i * 10, done: false }
          }
          return { value: undefined, done: true }
        },
      }
    },
  }
  const cOut: number[] = []
  for await (const x of custom) cOut.push(x)

  // 2. Node Readable
  const rOut: string[] = []
  for await (const ch of Readable.from(['n1', 'n2', 'n3'])) rOut.push(String(ch))

  // 3. Web ReadableStream
  const ws = new ReadableStream({
    start(ctrl: any) {
      ctrl.enqueue('w1')
      ctrl.enqueue('w2')
      ctrl.close()
    },
  })
  const wOut: string[] = []
  for await (const ch of ws) wOut.push(String(ch))

  // 4. readline.Interface
  const rl = readline.createInterface({ input: Readable.from(['l1\nl2\r\nl3']) })
  const rlOut: string[] = []
  for await (const line of rl) rlOut.push(line)

  // 5. fs.promises.opendir
  const dirPath = fs.mkdtempSync(path.join(os.tmpdir(), 'jex-dir32-'))
  const dirNames: string[] = []
  try {
    fs.writeFileSync(path.join(dirPath, 'a.txt'), '1')
    fs.writeFileSync(path.join(dirPath, 'b.txt'), '2')
    const dir = await fsp.opendir(dirPath)
    for await (const ent of dir) dirNames.push(ent.name)
  } finally {
    fs.rmSync(dirPath, { recursive: true, force: true })
  }
  dirNames.sort()

  // 6. Sync iterable fallback with Promises & sync generator
  const syncFallback: number[] = []
  for await (const v of [Promise.resolve(1), 2, Promise.resolve(3)]) syncFallback.push(v)
  const syncGenOut: string[] = []
  for await (const v of subGen()) syncGenOut.push(v)

  return [
    cOut.join(','),
    rOut.join(','),
    wOut.join(','),
    rlOut.join(','),
    dirNames.join(','),
    syncFallback.join(','),
    syncGenOut.join(','),
  ].join('|')
}

async function stress(rounds: number) {
  let acc = 0
  for (let i = 0; i < rounds; i++) {
    for (const v of delegatingGen()) {
      if (typeof v === 'number') acc += v
    }
    for await (const v of asyncSub()) {
      acc += v
    }
    for await (const s of Readable.from(['ok'])) {
      if (String(s) === 'ok') acc += 1
    }
  }
  return acc
}

async function main() {
  console.log('SYNC:', testSyncGenerators())
  console.log('AGEN:', await testAsyncGenerators())
  console.log('FAWT:', await testForAwaitAdapters())
  const rounds = process.argv[2] === 'long' ? 120 : 5
  console.log('STRESS:', await stress(rounds))
}

main()
