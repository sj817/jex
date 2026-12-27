function relay(value: any, depth: number): any {
  if (depth === 0) return value
  return relay(value, depth - 1)
}

const rounds = process.argv[2] === "long" ? 100000 : 1000
let result: any = "start"
const prefix = "item:" + (process.argv[3] === undefined ? "x" : process.argv[3])
for (let i = 0; i < rounds; i++) {
  const value = prefix + i
  let alias = value
  alias = alias
  result = relay(alias, 2)
  alias = "changed" + i
  if (result !== value) console.log("mismatch")
  if ("" + i) "discarded" + i
}
console.log(prefix, result)
result = null
console.log(result)
