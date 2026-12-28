class AppError extends Error {
  code: number
  constructor(msg: string, code: number, cause: any = undefined) {
    super(msg, cause !== undefined ? { cause } : undefined)
    this.name = 'AppError'
    this.code = code
  }
}

class SubAppError extends AppError {
  detail: string
  constructor(msg: string, code: number, detail: string) {
    super(msg, code)
    this.name = 'SubAppError'
    this.detail = detail
  }
}

class CustomTypeError extends TypeError {
  constructor(msg: string) {
    super(msg)
    this.name = 'CustomTypeError'
  }
}

class BareRangeError extends RangeError {}

class MultiError extends AggregateError {
  tag = 'multi'
}

class BaseBox {
  static order: string[] = []
  static a = BaseBox.order.push('a')
  static {
    BaseBox.order.push('blk1')
  }
  static b = BaseBox.order.push('b')
  static {
    BaseBox.order.push('blk2')
  }

  static #instances = 0
  #val: number
  label: string

  constructor(v: number, label: string) {
    this.#val = v
    this.label = label
    BaseBox.#instances++
  }

  get val() {
    return this.#val
  }

  set val(v: number) {
    this.#val = v
  }

  get readonlyTag() {
    return `tag:${this.label}`
  }

  get #doubled() {
    return this.#val * 2
  }

  set #doubled(v: number) {
    this.#val = v / 2
  }

  #addSecret(n: number) {
    this.#val += n
    return this.#val
  }

  bump(n: number) {
    this.#val++
    const res = this.#addSecret(n)
    const reader = (other: any) => other.#val
    return `${res}/${this.#doubled}/${reader(this)}`
  }

  setDoubled(v: number) {
    this.#doubled = v
  }

  readOther(other: any) {
    return other.#val
  }

  static hasPriv(x: any) {
    return #val in x
  }

  static get count() {
    return BaseBox.#instances
  }

  static #secretStat() {
    return BaseBox.#instances * 10
  }

  static statScore() {
    return BaseBox.#secretStat()
  }
}

class ChildBox extends BaseBox {
  extra = 99
  override get val() {
    return super.bump(0).length > 0 ? this.extra : 0
  }
}

function testLooseEq() {
  const a: any = {}
  const b: any = {}
  const s1: any = '42'
  const n1: any = 42
  const t: any = true
  const f: any = false
  const empty: any = ''
  const nul: any = null
  const und: any = undefined
  const big: any = 10n
  const ten: any = 10
  const tenStr: any = '10'
  const half: any = 10.5
  return [
    nul == und,
    nul != und,
    nul == 0,
    und == false,
    s1 == n1,
    s1 != n1,
    t == 1,
    f == empty,
    f == 0,
    big == ten,
    big == tenStr,
    big == half,
    NaN == NaN,
    a == a,
    a == b,
  ].join('|')
}

function testInAndDelete() {
  const sym = Symbol('k')
  const o: any = { b: 1, a: 2, 2: 'two', 0: 'zero', [sym]: 7 }
  const pre = ['a' in o, 'c' in o, sym in o, 0 in o, 'length' in [10, 20], 1 in [10, 20], 5 in [10, 20]]
  const delA = delete o.a
  const delMiss = delete o.missing
  const delSym = delete o[sym]
  const optNil: any = null
  const delOpt = delete optNil?.x
  const frozen: any = Object.freeze({ x: 1 })
  let frzErr = ''
  try {
    delete frozen.x
  } catch (e: any) {
    frzErr = e.name
  }
  const sealed: any = Object.seal({ y: 2 })
  let sealErr = ''
  try {
    delete sealed.y
  } catch (e: any) {
    sealErr = e.name
  }
  let inErr = ''
  try {
    const prim: any = 123
    console.log('a' in prim)
  } catch (e: any) {
    inErr = e.name
  }
  const keys: string[] = []
  for (const k in o) keys.push(k)
  const strKeys: string[] = []
  for (const k in 'hi') strKeys.push(k)
  let nilLoop = 0
  for (const _k in null as any) nilLoop++
  for (const _k in undefined as any) nilLoop++
  return [
    pre.join(','),
    delA,
    delMiss,
    delSym,
    delOpt,
    'a' in o,
    sym in o,
    frzErr,
    sealErr,
    inErr,
    keys.join(','),
    strKeys.join(','),
    nilLoop,
  ].join('|')
}

function testObjectMethodsAndAccessors() {
  const obj: any = {
    _x: 5,
    get x() {
      return this._x * 2
    },
    set x(v: number) {
      this._x = v
    },
    get only() {
      return this._x + 1
    },
    get boom() {
      throw new Error('getter-boom')
    },
    add(n: number) {
      return this.x + n
    },
  }
  const r0 = obj.add(3)
  obj.x = 10
  const postInc = obj.x++
  const preInc = ++obj.x
  let roErr = ''
  try {
    obj.only = 99
  } catch (e: any) {
    roErr = e.name
  }
  let boomMsg = ''
  try {
    const _v = obj.boom
    console.log(_v)
  } catch (e: any) {
    boomMsg = e.message
  }
  delete obj.boom
  const desc = Object.getOwnPropertyDescriptor(obj, 'x')
  const spread = { ...obj }
  const assigned = Object.assign({}, obj)
  const forKeys: string[] = []
  for (const k in obj) forKeys.push(k)
  return [
    r0,
    postInc,
    preInc,
    obj._x,
    roErr,
    boomMsg,
    'x' in obj,
    Object.hasOwn(obj, 'x'),
    typeof desc?.get,
    typeof desc?.set,
    Object.keys(obj).join(','),
    forKeys.join(','),
    spread.x,
    assigned.only,
    JSON.stringify({ _x: obj._x, get doubled() { return this._x * 2 } }),
  ].join('|')
}

function testClassesAndPrivates() {
  const b1 = new BaseBox(10, 'one')
  const bumpRes = b1.bump(4)
  b1.setDoubled(40)
  b1.val = 25
  const vInc = b1.val++
  let roErr = ''
  try {
    ;(b1 as any).readonlyTag = 'x'
  } catch (e: any) {
    roErr = e.name
  }
  let brandErr = ''
  try {
    b1.readOther({})
  } catch (e: any) {
    brandErr = e.name
  }
  const child = new ChildBox(1, 'ch')
  const keys = Object.keys(b1).join(',')
  const ownNames = Object.getOwnPropertyNames(b1).join(',')
  const fk: string[] = []
  for (const k in b1) fk.push(k)
  return [
    BaseBox.order.join(','),
    bumpRes,
    vInc,
    b1.val,
    b1.readonlyTag,
    roErr,
    brandErr,
    BaseBox.hasPriv(b1),
    BaseBox.hasPriv(child),
    BaseBox.hasPriv({}),
    'bump' in b1,
    'val' in b1,
    'count' in BaseBox,
    'statScore' in BaseBox,
    BaseBox.count,
    BaseBox.statScore(),
    child.val,
    keys,
    ownNames,
    fk.join(','),
    JSON.stringify(b1),
  ].join('|')
}

function testCustomErrors() {
  const e1 = new AppError('bad req', 400, { field: 'id' })
  const e2 = new SubAppError('sub', 422, 'invalid')
  const e3 = new CustomTypeError('wrong type')
  const e4 = new BareRangeError('out')
  const e5 = new MultiError([1, 2], 'many')
  let caught = ''
  try {
    throw e2
  } catch (err: any) {
    caught = `${err instanceof SubAppError}/${err instanceof AppError}/${err instanceof Error}/${err.code}/${err.detail}`
  }
  return [
    e1 instanceof AppError,
    e1 instanceof Error,
    e1 instanceof TypeError,
    e1.name,
    e1.message,
    e1.code,
    (e1.cause as any).field,
    Object.keys(e1).join(','),
    JSON.stringify(e1),
    caught,
    e3 instanceof CustomTypeError,
    e3 instanceof TypeError,
    e3 instanceof Error,
    e3 instanceof RangeError,
    e3.name,
    e4 instanceof BareRangeError,
    e4 instanceof RangeError,
    e4 instanceof Error,
    e4.name,
    e4.message,
    e5 instanceof MultiError,
    e5 instanceof AggregateError,
    e5 instanceof Error,
    e5.errors.join(','),
    e5.tag,
  ].join('|')
}

async function testAsyncLang() {
  const obj: any = {
    base: 7,
    async calc(n: number) {
      const bonus = await Promise.resolve(n * 2)
      return this.base + bonus
    },
    dropMe: 1,
    keep: 2,
  }
  const cVal = await obj.calc(3)
  const delOk = delete obj[await Promise.resolve('dropMe')]
  const hasKeep = (await Promise.resolve('keep')) in obj
  const asyncKeys: string[] = []
  for (const k in await Promise.resolve(obj)) {
    const tag = await Promise.resolve(k)
    if (tag === 'calc') continue
    asyncKeys.push(tag)
  }
  return [cVal, delOk, hasKeep, asyncKeys.join(',')].join('|')
}

function stress(rounds: number) {
  let acc = 0
  for (let i = 0; i < rounds; i++) {
    const o: any = {
      _v: i,
      get v() {
        return this._v + 1
      },
      extra: i,
    }
    delete o.extra
    if ('v' in o && o.v == String(i + 1)) {
      const e = new AppError('e', i)
      const b = new BaseBox(i, 's')
      for (const k in o) {
        if (k === 'v') acc += e.code + (BaseBox.hasPriv(b) ? 1 : 0)
      }
    }
  }
  return acc
}

async function main() {
  console.log('EQ:', testLooseEq())
  console.log('ID:', testInAndDelete())
  console.log('OBJ:', testObjectMethodsAndAccessors())
  console.log('CLS:', testClassesAndPrivates())
  console.log('ERR:', testCustomErrors())
  console.log('ASY:', await testAsyncLang())
  const rounds = process.argv[2] === 'long' ? 300 : 10
  console.log('STRESS:', stress(rounds))
}

main()
