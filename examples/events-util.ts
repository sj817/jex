// Native node:events, AbortController, node:assert, node:util, node:querystring and Web globals example.
import assert from 'node:assert/strict'
import EventEmitter, { once } from 'node:events'
import qs from 'node:querystring'
import util from 'node:util'

async function main() {
  const name = process.argv[2] ?? 'Jex'
  const ee = new EventEmitter()
  const ready = once(ee, 'ready')
  ee.emit('ready', name, 42)
  const [who, num] = await ready
  assert.strictEqual(who, name)
  assert.deepStrictEqual({ who, num }, { who: name, num: 42 })

  const ctrl = new AbortController()
  let aborted = false
  ctrl.signal.addEventListener('abort', () => {
    aborted = true
  })
  ctrl.abort('done')

  const cloned = structuredClone({ tag: who, nums: [1, 2, 3], created: new Date(1700000000000) })
  assert.ok(util.isDeepStrictEqual(cloned.nums, [1, 2, 3]))
  const parsed = qs.parse(qs.stringify({ q: `hello ${who}`, tags: ['a', 'b'] }))
  const b64 = btoa(`hi:${who}`)
  const plain = util.stripVTControlCharacters('\x1b[32mgreen\x1b[0m')
  const rand = crypto.getRandomValues(new Uint8Array(8))

  console.log(
    util.format(
      'ok %s %d %s %s %s %s %d',
      who,
      num,
      aborted ? ctrl.signal.reason : 'no',
      parsed.q,
      atob(b64),
      plain,
      rand.length,
    ),
  )
}

main()
