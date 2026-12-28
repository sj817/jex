import defVal, { depOrder, depValue } from './dep.ts'

depOrder.push('main-start')

async function* ticks() {
  yield await Promise.resolve(depValue)
  yield await Promise.resolve(depValue * 2)
}

const collected: number[] = []
for await (const n of ticks()) {
  collected.push(n)
}

let caughtMsg = ''
try {
  await Promise.reject(new Error('tla-err'))
} catch (e: any) {
  caughtMsg = e.message
}

console.log('TLA32:', depOrder.join(','), defVal, collected.join(','), caughtMsg)
