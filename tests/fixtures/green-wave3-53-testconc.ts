// Stage 25 Wave-3 node:test concurrency & timeout parity test (Node 24 vs Jex).
import assert from 'node:assert/strict'
import { after, describe, it, test } from 'node:test'

const mode = process.argv[2] ?? 'pass'

if (mode === 'pass') {
  let c2Cur = 0
  let c2Max = 0
  let ctCur = 0
  let ctMax = 0
  let cfCur = 0
  let cfMax = 0
  const ooo: string[] = []

  describe('conc-2', { concurrency: 2 }, () => {
    for (let i = 1; i <= 4; i++) {
      it(`c2-${i}`, async () => {
        c2Cur += 1
        if (c2Cur > c2Max) c2Max = c2Cur
        await new Promise((r) => setTimeout(r, 25))
        c2Cur -= 1
        assert.ok(i > 0)
      })
    }
  })

  describe('conc-true', { concurrency: true }, () => {
    for (let i = 1; i <= 4; i++) {
      it(`ct-${i}`, async () => {
        ctCur += 1
        if (ctCur > ctMax) ctMax = ctCur
        await new Promise((r) => setTimeout(r, 25))
        ctCur -= 1
      })
    }
  })

  describe('conc-false', { concurrency: false }, () => {
    for (let i = 1; i <= 3; i++) {
      it(`cf-${i}`, async () => {
        cfCur += 1
        if (cfCur > cfMax) cfMax = cfCur
        await new Promise((r) => setTimeout(r, 10))
        cfCur -= 1
      })
    }
  })

  describe('ooo', { concurrency: 3 }, () => {
    it('slow', async () => {
      await new Promise((r) => setTimeout(r, 40))
      ooo.push('slow')
    })
    it('fast', async () => {
      await new Promise((r) => setTimeout(r, 5))
      ooo.push('fast')
    })
    it('med', async () => {
      await new Promise((r) => setTimeout(r, 20))
      ooo.push('med')
    })
  })

  after(() => {
    console.log(`TRACE:${c2Max}|${ctMax >= 2}|${cfMax}|${ooo.join(',')}`)
  })
} else if (mode === 'timeout') {
  test('hangs', { timeout: 25 }, async () => {
    await new Promise(() => {})
  })
  test('fast-ok', { timeout: 2000 }, async () => {
    await new Promise((r) => setTimeout(r, 5))
    console.log('TRACE:fast-ok')
  })
}
