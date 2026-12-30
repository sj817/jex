import Base from './base.ts'
class Child extends Base {
  static label = 'child'
  static describe() {
    return super.describe() + '!'
  }
  scale = this.size + 1
  constructor(name: string, scale = 3) {
    super(name)
    this.scale = scale
  }
  text() {
    return super.text() + 'x' + this.scale
  }
}
class Leaf extends Child {}
class Other {}
const Type = Leaf
const args = ['Ada', 4] as const
const a = new Type(...args)
const alias = a
const reader = a.getReader()
console.log(Leaf.describe(), Base.describe(), Leaf.label)
console.log(a.text(), a.show(), reader(), alias === a, a === new Child('Ada'))
console.log(
  a instanceof Child,
  a instanceof Base,
  a instanceof Leaf,
  a instanceof Other,
  null instanceof Base,
  {} instanceof Base,
)
console.log(new Base().text(), new Leaf('Lin').show())
const unboundText = a.text
console.log(typeof unboundText, unboundText.call(a), a.constructor === Leaf, Leaf.prototype.text === unboundText)
const count = process.argv[2] === 'long' ? 10000 : 2
let last = ''
for (let i = 0; i < count; i++) {
  const obj = new Child('id' + i)
  last = obj.getReader()()
}
console.log(last)
if (process.argv[2] === 'bad') {
  const bad: any = {}
  console.log(new bad())
}
if (process.argv[2] === 'missing') console.log((new Other() as any).text())
class Loop {
  self = this
}
if (process.argv[2] === 'cycle') new Loop()
