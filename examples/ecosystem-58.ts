import crypto, { KeyObject } from 'node:crypto'

// 1. Static typeof dead-branch folding
const folded = typeof __nonexistentGlobal58 === 'function' ? __nonexistentGlobal58() : 'folded'

// 2. Bare global performance
const perfOk = typeof performance.now === 'function' && performance.now() >= 0 && performance.timeOrigin > 0

// 3. ES6 destructuring assignment (array, object, nested, rest, defaults, holes)
let a = 1
let b = 2
;[a, b] = [b, a]
let head = 0
let tail: number[] = []
let skipped = 0
;[head, , skipped = 9, ...tail] = [10, 20, undefined as unknown as number, 30, 40]
let x = 0
let y = 0
let restObj: Record<string, number> = {}
;({ a: x, b: y = 7, ...restObj } = { a: 3, c: 5 })

// 4. Error.call / Error.apply ES5 subclassing
function CustomErr(this: Record<string, unknown>, msg: string) {
  const base = Error.call(this, msg) as Error
  this.name = 'CustomErr'
  this.message = base.message
}
CustomErr.prototype = Object.create(Error.prototype)
const ce = new (CustomErr as unknown as new (m: string) => Error)('boom')
const ce2 = Error.apply({}, ['applied']) as Error

// 5. new.target meta-property
class TargetBox {
  readonly viaNew: boolean
  constructor() {
    this.viaNew = new.target === TargetBox
  }
}
function checkTarget() {
  return new.target === undefined
}

// 6. Class methods as first-class callables, instance.constructor & Class.prototype
class Greeter {
  static tag = 'G'
  readonly prefix: string
  constructor(prefix: string) {
    this.prefix = prefix
  }
  greet(who: string) {
    return `${this.prefix}:${who}`
  }
}
const g = new Greeter('hi')
const greetFn = g.greet
const protoClone = Object.create(Greeter.prototype) as Greeter & { prefix: string }
protoClone.prefix = 'clone'

// 7. Symbol keys in Object.defineProperty & Object.create(proto, getOwnPropertyDescriptors)
const SYM = Symbol.for('jex.demo58')
const symHost: Record<string | symbol, unknown> = {}
Object.defineProperty(symHost, SYM, { value: 'sym-ok' })
const symCopy = Object.create(Object.prototype, Object.getOwnPropertyDescriptors(symHost))

// 8. Dynamic Object instanceof Object & array expando
const ObjCtor = Object.getPrototypeOf({}).constructor
const arrExpando = [1, 2] as number[] & { meta?: string }
arrExpando.meta = 'tokens'

// 9. KeyObject instanceof, first-class .export & HMAC key support
const sk = crypto.createSecretKey(Buffer.from('secret-58'))
const exportFn = sk.export
const mac = crypto.createHmac('sha256', sk).update('jex').digest('hex').slice(0, 12)

// 10. Unicode RegExp categories (\p{M}, \p{Cf}, \p{Pi}, \p{Ps})
const reUni = /[\p{Pi}\p{Ps}]/u
const reMark = /[\p{L}\p{M}\p{Cf}]+/u

// 11. Nested async self-recursion (onion middleware compose pattern)
async function composeRun(steps: Array<(next: () => Promise<void>) => Promise<void>>) {
  async function dispatch(i: number): Promise<void> {
    if (i >= steps.length) return
    await steps[i](() => dispatch(i + 1))
  }
  await dispatch(0)
}
const trace: string[] = []
await composeRun([
  async (next) => {
    trace.push('a1')
    await next()
    trace.push('a2')
  },
  async (next) => {
    trace.push('b1')
    await next()
    trace.push('b2')
  },
])

console.log(folded, perfOk, a, b, head, skipped, tail.join(','), x, y, restObj.c)
console.log(ce.name, ce.message, ce2.message, new TargetBox().viaNew, checkTarget())
console.log(
  typeof greetFn,
  greetFn.call(g, 'jex'),
  g.constructor === Greeter,
  Greeter.prototype.greet === greetFn,
  Object.getPrototypeOf(g) === Greeter.prototype,
  protoClone.greet('v'),
)
console.log(
  symCopy[SYM],
  ObjCtor instanceof ObjCtor,
  Object.create(null) instanceof ObjCtor,
  arrExpando.meta,
  arrExpando.length,
)
console.log(sk instanceof KeyObject, typeof exportFn, exportFn.call(sk).toString('utf8'), mac)
console.log(reUni.test('(ok)'), reMark.test('caf\u0301e'), trace.join('>'))
