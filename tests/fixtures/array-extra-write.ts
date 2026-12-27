const arr: any[] = [3, 1, undefined, 2, 10]
const alias = arr
console.log(arr.reverse() === alias, alias.map((x) => String(x)).join(','))
console.log(arr.sort() === alias, alias.map((x) => String(x)).join(','))

const stable = [
  { k: 2, tag: 'a' },
  { k: 1, tag: 'b' },
  { k: 2, tag: 'c' },
  { k: 1, tag: 'd' },
]
stable.sort((a, b) => a.k - b.k)
console.log(stable.map((x) => `${x.k}:${x.tag}`).join('|'))

const nums = [10, 20, 30]
console.log(nums.shift(), nums.unshift(1, 2), nums.join(','))
const empty: any[] = []
console.log(empty.shift())

const sp = [1, 2, 3, 4, 5]
console.log(sp.splice().length, sp.splice(1, undefined as any, 9).length, sp.join(','))
console.log(sp.splice(-2, 2, 7, 8).join(','), sp.join(','))
console.log(sp.splice(2).join(','), sp.join(','))

const filled = [1, 2, 3, 4]
console.log(filled.fill(0, 1, 3) === filled, filled.join(','))
filled.fill(9, 2, 2)
console.log(filled.join(','))

const kept = [3, 1, 2]
try {
  kept.sort((a, b) => {
    if (a === 1 || b === 1) throw new Error('abort-sort')
    return a - b
  })
} catch (e: any) {
  console.log(e.message, kept.join(','))
}

const count = process.argv[2] === 'long' ? 10000 : 20
const queue: any[] = []
for (let i = 0; i < count; i++) {
  queue.unshift({ i })
  if (queue.length > 3) queue.shift()
}
console.log(queue.length, queue[0].i)
queue.splice(0)

const target: any[] = [1]
if (process.argv[2] === 'unshift-cycle') target.unshift(target)
if (process.argv[2] === 'splice-cycle') target.splice(0, 0, [target])
if (process.argv[2] === 'fill-cycle') target.fill(target)
