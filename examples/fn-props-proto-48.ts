// Stage 20: Function-as-object properties, ES5 prototype constructors, live prototype inheritance, and accessor descriptors.

function convert(val: string | number): string | number {
  if (typeof val === 'string') return (convert as any).parse(val)
  return (convert as any).format(val)
}
;(convert as any).parse = function (s: string) {
  return Number(s) * 1024
}
;(convert as any).format = function (n: number) {
  return `${n / 1024}KB`
}
;(convert as any).version = 2
;(convert as any).count = 0
;(convert as any).count++

function Animal(this: any, name: string) {
  this.name = name
}
;(Animal as any).prototype.speak = function (this: any) {
  return `${this.name} makes a sound`
}
;(Animal as any).prototype.kind = 'animal'

function Dog(this: any, name: string, breed: string) {
  Animal.call(this, name)
  this.breed = breed
}
;(Dog as any).prototype = Object.create((Animal as any).prototype)
;(Dog as any).prototype.speak = function (this: any) {
  return `${this.name} (${this.breed}) barks`
}
Object.defineProperty((Dog as any).prototype, 'tag', {
  get(this: any) {
    return `[${this.name}:${this.breed}]`
  },
})

function Factory(this: any, n: number) {
  return { custom: n * 10 }
}

const d = new (Dog as any)('Rex', 'Lab')
const a = new (Animal as any)('Cat')
const f = new (Factory as any)(7)

// Live prototype update + shadowing + for..in + Object.hasOwn
;(Animal as any).prototype.legs = 4
const ownBefore = Object.hasOwn(d, 'legs')
d.legs = 3
const ownAfter = Object.hasOwn(d, 'legs')

const forInKeys: string[] = []
for (const k in d) forInKeys.push(k)

// Function object meta-operations (assign, keys, defineProperty, getOwnPropertyDescriptor, delete, in, Reflect)
const fnObj: any = () => 'closure'
Object.assign(fnObj, { a: 1, b: 2 })
Object.defineProperty(fnObj, 'computed', {
  get() {
    return this.a + this.b
  },
})
const hasA = 'a' in fnObj
const descA = Object.getOwnPropertyDescriptor(fnObj, 'a')
const fnKeys = Object.keys(fnObj).join(',')
const compVal = fnObj.computed
delete fnObj.b
const afterDel = Object.keys(fnObj).join(',')

console.log(convert('2'), convert(4096), (convert as any).version, (convert as any).count)
console.log(a.speak(), '|', d.speak(), '|', d.tag)
console.log(
  d instanceof (Dog as any),
  d instanceof (Animal as any),
  a instanceof (Dog as any),
  a instanceof (Animal as any),
  f.custom,
  f instanceof (Factory as any),
)
console.log(ownBefore, ownAfter, d.legs, a.legs, d.kind)
console.log(forInKeys.includes('name'), forInKeys.includes('breed'), forInKeys.includes('kind'))
console.log(hasA, descA?.value, fnKeys, compVal, afterDel, Reflect.construct(Animal as any, ['Fox']).speak())
