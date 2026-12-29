// Stage 20 ARC & --no-arc fixture (also validates long loop memory cleanup & cycle rejection)
function Empty(this: any) {
  return 123
}

function makeObj(n: number) {
  const base = { tag: 'base', scale: 2 }
  const child = Object.create(base)
  return `${child.tag}:${child.scale + n}:${Object.hasOwn(child, 'tag')}`
}

const e = new (Empty as any)()
console.log(
  e instanceof (Empty as any),
  ({} as any) instanceof (Empty as any),
  Empty.length,
  makeObj(5),
)

const count = process.argv[2] === 'long' ? 2000 : 2
let last = ''
for (let i = 0; i < count; i++) {
  const inst = new (Empty as any)()
  const sub = Object.create({ v: i })
  last = `${inst instanceof (Empty as any)}:${sub.v}`
}
console.log(last)
