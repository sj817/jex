import assert from 'node:assert/strict'
import { mkdirSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { lower } from '../../src/compiler/frontend/frontend.ts'
import type { RunnerHooks } from '../runner/runner.ts'

function verifyDeadLazyJsonPruning(tmp: string, pass: (label: string) => void) {
  const dir = join(tmp, 'lazy-json-prune-61')
  mkdirSync(dir, { recursive: true })
  const dataPath = join(dir, 'data.json')
  writeFileSync(dataPath, JSON.stringify({ secret: 'dead', list: [1, 2, 3] }))
  const deadEntry = join(dir, 'dead.ts')
  writeFileSync(
    deadEntry,
    `import data from './data.json' with { type: 'json' }
export function unused() {
  return data.secret
}
console.log('alive')
`,
  )
  const liveEntry = join(dir, 'live.ts')
  writeFileSync(
    liveEntry,
    `import data from './data.json' with { type: 'json' }
console.log(data.list.length)
`,
  )
  const deadIr = lower(deadEntry)
  assert.equal(deadIr.lazyJson.length, 0)
  assert.equal(deadIr.features.json, false)
  const liveIr = lower(liveEntry)
  assert.equal(liveIr.lazyJson.length, 1)
  assert.equal(liveIr.features.json, true)
  pass('dead lazy-JSON pruning & on-demand json feature gating')
}

export function stage31CStartupJson61Tests({
  tmp,
  add,
  pass,
  compare,
  checkCollections,
}: RunnerHooks) {
  compare('examples/c-startup-json-61.ts', [], ['alpha61'])
  checkCollections('tests/fixtures/c-startup-json-61.ts', [], [[], ['long']])
  for (const flags of [[], ['--no-arc']]) {
    checkCollections('tests/fixtures/c-startup-json-61-noarc.ts', flags, [[], ['long']])
  }
  add(async () => verifyDeadLazyJsonPruning(tmp, pass))
}
