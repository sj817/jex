class MyErr extends TypeError {
  code: number
  constructor(msg: string, code: number) {
    super(msg)
    this.name = 'MyErr'
    this.code = code
  }
}

class RoBox {
  static tag = ''
  static {
    this.tag = 'ready'
  }
  #secret: number
  name: string

  constructor(n: number, name: string) {
    this.#secret = n
    this.name = name
  }

  get doubled() {
    return this.#secret * 2
  }

  static hasBrand(x: any) {
    return #secret in x
  }
}

const b = new RoBox(21, 'ro')
const obj = {
  base: 5,
  get val() {
    return this.base * 3
  },
  add(n: number) {
    return this.val + n
  },
}
let keys = ''
for (const k in obj) keys = keys ? `${keys},${k}` : k
const e = new MyErr('bad', 500)

console.log(
  'NOARC31:',
  null == undefined,
  '12' == (12 as any),
  'val' in obj,
  'doubled' in b,
  RoBox.tag,
  RoBox.hasBrand(b),
  RoBox.hasBrand({}),
  b.doubled,
  Object.keys(b).join(','),
  obj.add(4),
  keys,
  e instanceof MyErr,
  e instanceof TypeError,
  e instanceof Error,
  e.code,
)
