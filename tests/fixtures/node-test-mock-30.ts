import assert from 'node:assert/strict'
import test from 'node:test'

const trace: string[] = []

test('t.mock.fn tracks calls and once impl', (t: any) => {
  const fn = t.mock.fn((x: number) => x + 1)
  assert.strictEqual(fn(1), 2)
  fn.mock.mockImplementationOnce((x: number) => x * 100)
  assert.strictEqual(fn(2), 200)
  assert.strictEqual(fn(3), 4)
  assert.strictEqual(fn.mock.callCount(), 3)
  trace.push(`fn:${fn.mock.calls[1].result}`)
})

test('t.mock.method replaces and restores', (t: any) => {
  const svc = { double: (n: number) => n * 2 }
  const m = t.mock.method(svc, 'double', (n: number) => n * 5)
  assert.strictEqual(svc['double'](4), 20)
  assert.strictEqual(m.mock.callCount(), 1)
  t.mock.restoreAll()
  assert.strictEqual(svc['double'](4), 8)
  trace.push(`method:${svc['double'](4)}`)
  t.mock.reset()
  console.log(`TRACE:${trace.join(',')}`)
})
