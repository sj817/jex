class Box {
  static count = 0
  data = [1]
  link: any = null
  constructor() {
    Box.count += 1
  }
  put(x: number) {
    this.data.push(x)
    return this
  }
  grow() {
    return () => ++this.dataSize
  }
  dataSize = 0
}
const a = new Box()
const alias = a
const b = new Box()
const grow = a.grow()
console.log(
  a.put(2) === alias,
  alias.data.join(),
  b.data.join(),
  Box.count,
  grow(),
  grow(),
  a.dataSize,
)
if (process.argv[2] === 'self') a.link = a
if (process.argv[2] === 'back') a.link = grow
