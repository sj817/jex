class AppError extends Error {
  code: number
  constructor(message: string, code: number, cause: any = undefined) {
    super(message, cause !== undefined ? { cause } : undefined)
    this.name = 'AppError'
    this.code = code
  }
}

class Counter {
  static #total = 0
  static initLog: string[] = []
  static {
    Counter.initLog.push('static-block')
  }
  #value: number

  constructor(start: number) {
    this.#value = start
    Counter.#total++
  }

  get current() {
    return this.#value
  }

  set current(v: number) {
    this.#value = v
  }

  #bump(step: number) {
    this.#value += step
    return this.#value
  }

  inc(step = 1) {
    return this.#bump(step)
  }

  static hasBrand(x: any) {
    return #value in x
  }

  static get total() {
    return Counter.#total
  }
}

const c = new Counter(10)
c.current = 15
const after = c.inc(5)
console.log(
  'class:',
  c.current,
  after,
  Counter.total,
  Counter.initLog.join(','),
  Counter.hasBrand(c),
  Counter.hasBrand({}),
  Object.keys(c).length,
)

const box: any = {
  _n: 3,
  get value() {
    return this._n * 10
  },
  set value(v: number) {
    this._n = v
  },
  add(k: number) {
    return this.value + k
  },
  temp: 'drop-me',
}
box.value = 4
const hadBefore = 'temp' in box
delete box.temp
const keys: string[] = []
for (const k in box) keys.push(k)
console.log(
  'obj:',
  box.add(2),
  hadBefore,
  'temp' in box,
  keys.join(','),
  JSON.stringify(box),
  null == undefined,
  '42' == (42 as any),
)

try {
  throw new AppError('not found', 404, 'missing-id')
} catch (e: any) {
  console.log(
    'err:',
    e instanceof AppError,
    e instanceof Error,
    e.name,
    e.message,
    e.code,
    e.cause,
    Object.keys(e).join(','),
  )
}
