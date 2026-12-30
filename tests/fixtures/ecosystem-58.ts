import crypto, { KeyObject } from 'node:crypto'

const mode = process.argv[2] ?? ''
if (mode === 'method-xray') {
  const undef: any = undefined
  undef.resolve()
}
if (mode === 'array-cycle') {
  const a: any = [1]
  a.self = a
}

const folded =
  typeof __missingGlobal58 === 'function' && __missingGlobal58.run() ? 'bad' : 'folded'
const perfOk = typeof performance.now === 'function' && performance.now() >= 0

let p = 10
let q = 20
;[p, q] = [q, p]
let r1 = 0
let r2 = 0
;({ k: r1, m: r2 = 5 } = { k: 4 })

function SubErr(this: any, msg: string) {
  const base = Error.call(this, msg)
  this.name = 'SubErr'
  this.message = base.message
}
SubErr.prototype = Object.create(Error.prototype)
const se = new (SubErr as any)('err58')

class NodeBox {
  static kind = 'box'
  val: string
  constructor(val: string) {
    this.val = val
  }
  read() {
    return `${NodeBox.kind}:${this.val}`
  }
}

const SYM = Symbol.for('jex.fix58')
const sk = crypto.createSecretKey(Buffer.from('k58'))
const n = mode === 'long' ? 400 : 2
let lastMac = ''
let lastRead = ''
let lastSym = ''
for (let i = 0; i < n; i++) {
  const box = new NodeBox(String(i))
  const m = box.read
  lastRead = m.call(box)
  const src: any = {}
  Object.defineProperty(src, SYM, { value: `s${i}` })
  const clone = Object.create(NodeBox.prototype, Object.getOwnPropertyDescriptors(src))
  clone.val = String(i)
  lastSym = `${clone[SYM]}:${clone.read()}`
  const arr: any = [i]
  arr.tag = `t${i}`
  if (arr.tag !== `t${i}`) throw new Error('expando')
  lastMac = crypto.createHmac('sha256', sk).update(`m${i}`).digest('hex').slice(0, 8)
}

// Callable Object.defineProperties with owner-closure self-reference detach
function makeFn() {
  const fn: any = () => fn.label
  Object.defineProperties(fn, {
    label: { value: 'fn58', writable: true, enumerable: true, configurable: true },
    getLabel: { value: () => fn.label, writable: true, enumerable: true, configurable: true },
  })
  return fn
}
const f = makeFn()

async function runOnion() {
  const out: string[] = []
  const mws = [
    async (next: () => Promise<void>) => {
      out.push('1')
      await next()
      out.push('4')
    },
    async (next: () => Promise<void>) => {
      out.push('2')
      await next()
      out.push('3')
    },
  ]
  async function step(idx: number): Promise<void> {
    if (idx >= mws.length) return
    await mws[idx](() => step(idx + 1))
  }
  await step(0)
  return out.join('-')
}

const ObjCtor = Object.getPrototypeOf({}).constructor
console.log(
  folded,
  perfOk,
  p,
  q,
  r1,
  r2,
  se.name,
  se.message,
  lastRead,
  lastSym,
  lastMac,
  sk instanceof KeyObject,
  typeof sk.export,
  ObjCtor instanceof ObjCtor,
  Object.create(null) instanceof ObjCtor,
  f(),
  f.getLabel(),
  /[\p{Pi}\p{Ps}]/u.test('«'),
  /[\p{M}\p{Cf}]/u.test('\u200B'),
  await runOnion(),
)
