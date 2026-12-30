import crypto, { KeyObject } from 'node:crypto'

const mode = process.argv[2] ?? ''
const folded = typeof __missingNoArc58 === 'function' ? __missingNoArc58() : 'folded'
const perfOk = typeof performance.now === 'function' && performance.now() >= 0

let a = 1
let b = 2
;[a, b] = [b, a]
let x = 0
let y = 0
;({ x, y = 9 } = { x: 4 })

class Item {
  readonly v: number
  constructor(v: number) {
    this.v = v
  }
  fmt() {
    return `v=${this.v}`
  }
}

class CheckNew {
  readonly ok: boolean
  constructor() {
    this.ok = new.target === CheckNew
  }
}

const n = mode === 'long' ? 400 : 2
let lastFmt = ''
const sk = crypto.createSecretKey(Buffer.from('noarc58'))
for (let i = 0; i < n; i++) {
  const it = new Item(i)
  const fn = it.fmt
  lastFmt = fn.call(it)
}

const ObjCtor = Object.getPrototypeOf({}).constructor
const e = Error.call(null, 'noarc-err') as Error
console.log(
  folded,
  perfOk,
  a,
  b,
  x,
  y,
  new CheckNew().ok,
  lastFmt,
  sk instanceof KeyObject,
  sk.export().toString('utf8'),
  ObjCtor instanceof ObjCtor,
  e.message,
  /[\p{Ps}]/u.test('('),
  /[\p{M}]/u.test('\u0301'),
)
