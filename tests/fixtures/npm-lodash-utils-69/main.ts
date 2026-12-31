import { clsx } from "clsx"
import { klona } from "klona"
import { camelCase, chunk, flattenDeep, groupBy, kebabCase, merge, omit, pick, uniqBy } from "lodash-es"

interface Item { id: number; group: string; name: string }

const items: Item[] = [
  { id: 1, group: "core", name: "alpha" },
  { id: 2, group: "core", name: "beta" },
  { id: 1, group: "extra", name: "alpha-dup" },
  { id: 3, group: "extra", name: "gamma" },
]

const chunks = chunk([1, 2, 3, 4, 5], 2)
const unique = uniqBy(items, "id")
const grouped = groupBy(unique, "group")
const flat = flattenDeep([1, [2, [3, [4]], 5]])
const picked = pick({ a: 1, b: 2, c: 3 }, ["a", "c"])
const omitted = omit({ a: 1, b: 2, c: 3 }, ["b"])
const merged = merge({ host: "localhost", tls: { enabled: false, version: 1 } }, { tls: { enabled: true } })
const camel = camelCase("hello-world_from lodash")
const kebab = kebabCase("HelloWorldFromLodash")

const original = { user: { name: "jex", roles: ["admin", "dev"] }, count: 2 }
const cloned = klona(original)
cloned.user.roles.push("ops")
cloned.count = 9
const cloneIsolated = original.user.roles.length === 2 && original.count === 2 && cloned.user.roles.length === 3
const classes = clsx("btn", ["px-2", false, null, undefined], { active: true, disabled: false })

console.log("chunks", JSON.stringify(chunks))
console.log("unique", unique.length, unique.map((item) => item.id).join(","))
console.log("grouped", Object.keys(grouped).sort().map((k) => k + ":" + grouped[k].length).join(","))
console.log("flat", flat.join(","))
console.log("picked", JSON.stringify(picked))
console.log("omitted", JSON.stringify(omitted))
console.log("merged", JSON.stringify(merged))
console.log("casing", camel, kebab)
console.log("cloneIsolated", cloneIsolated)
console.log("clsx", classes)
const ok = chunks.length === 3 && unique.length === 3 && flat.length === 5 && cloneIsolated && classes === "btn px-2 active"
console.log("summary", ok)
