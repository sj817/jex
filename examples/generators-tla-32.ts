import readline from 'node:readline'
import { Readable } from 'node:stream'

function* range(start: number, end: number) {
  for (let i = start; i <= end; i++) yield i
}

function* delegated() {
  yield 0
  yield* range(1, 3)
  return 'done'
}

async function* asyncDoubles(nums: number[]) {
  for (const n of nums) {
    yield await Promise.resolve(n * 2)
  }
}

const seed = await Promise.resolve(10)
const syncVals = [...delegated()]

const asyncVals: number[] = []
for await (const v of asyncDoubles([1, 2, 3])) {
  asyncVals.push(v + seed)
}

const chunks: string[] = []
for await (const c of Readable.from(['hello', ' ', 'jex'])) {
  chunks.push(String(c))
}

const lines: string[] = []
const rl = readline.createInterface({ input: Readable.from(['alpha\nbeta\r\ngamma']) })
for await (const line of rl) {
  lines.push(line)
}

console.log('tla:', seed)
console.log('gen:', syncVals.join(','))
console.log('agen:', asyncVals.join(','))
console.log('stream:', chunks.join(''))
console.log('rl:', lines.join('|'))
