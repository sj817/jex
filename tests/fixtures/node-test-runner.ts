import assert from 'node:assert/strict'
import test, { after, afterEach, before, beforeEach, describe, it } from 'node:test'

const mode = process.argv[2] ?? 'pass'
const trace: string[] = []

describe('math suite', () => {
  before(() => {
    trace.push('before')
  })
  after(() => {
    trace.push('after')
    console.log('TRACE:' + trace.join(','))
  })
  beforeEach(() => {
    trace.push('be')
  })
  afterEach(() => {
    trace.push('ae')
  })

  it('adds numbers', (t) => {
    trace.push(`t1:${t.name}`)
    assert.strictEqual(2 + 3, 5)
  })

  it('supports async subtests', async (t) => {
    trace.push('t2')
    await t.test('nested sub', async (st) => {
      await Promise.resolve()
      trace.push(`sub:${st.name}`)
      assert.strictEqual(3 * 4, 12)
    })
  })

  test.skip('skipped case', () => {
    trace.push('never')
  })

  test.todo('todo case')
})

test('top-level dynamic skip', (t) => {
  t.skip('runtime skip')
  trace.push('dyn-skip')
})

if (mode === 'fail') {
  test('expected failure', () => {
    assert.strictEqual(1, 2)
  })
  test('continues after failure', () => {
    console.log('AFTER_FAIL:ran')
    assert.strictEqual(true, true)
  })
}
