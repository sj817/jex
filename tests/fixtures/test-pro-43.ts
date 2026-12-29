import test, { after, describe, it, snapshot } from 'node:test'

const mode = process.argv[2] ?? 'pass'
const snapFile = process.argv[3] ?? ''
const trace: string[] = []

if (mode === 'pass') {
  if (snapFile) {
    snapshot.setDefaultSnapshotSerializers([(v: any) => JSON.stringify(v)])
    snapshot.setResolveSnapshotPath(() => snapFile)
  }
  test('plan and assert', async (t: any) => {
    t.plan(5)
    t.assert.strictEqual(2 + 2, 4)
    t.assert.deepStrictEqual({ a: [1, 2] }, { a: [1, 2] })
    t.assert.throws(
      () => {
        throw new TypeError('bad')
      },
      { name: 'TypeError', message: /bad/ },
    )
    if (snapFile) t.assert.snapshot({ k: 42, ok: true })
    else t.assert.ok(true)
    await t.test('sub', (st: any) => {
      st.assert.ok(true)
      trace.push('sub')
    })
    trace.push('plan')
  })
  test('ef-opts', { expectFailure: true }, (t: any) => {
    trace.push('ef-opts')
    t.assert.strictEqual(1, 2)
  })
  test.expectFailure('ef-method', () => {
    trace.push('ef-method')
    throw new Error('expected')
  })
  after(() => {
    console.log(`TRACE:${trace.join(',')}`)
  })
} else if (mode === 'only') {
  test('skip-top', () => {
    trace.push('skip-top')
  })
  test.only('keep-top', (t: any) => {
    t.assert.strictEqual(1, 1)
    trace.push('keep-top')
  })
  describe.only('keep-suite', () => {
    it('skip-in-suite', () => {
      trace.push('skip-in-suite')
    })
    it.only('keep-in-suite', (t: any) => {
      t.assert.ok(true)
      trace.push('keep-in-suite')
    })
  })
  describe('skip-suite', () => {
    it('skip-other', () => {
      trace.push('skip-other')
    })
  })
  after(() => {
    console.log(`TRACE:${trace.join(',')}`)
  })
} else if (mode === 'fail') {
  test('bad-plan', (t: any) => {
    t.plan(2)
    t.assert.ok(true)
    trace.push('bad-plan')
  })
  test.expectFailure('ef-pass', (t: any) => {
    t.assert.ok(true)
    trace.push('ef-pass')
  })
  after(() => {
    console.log(`TRACE:${trace.join(',')}`)
  })
}
