// Acyclic ARC-safe implementation of ee-first (used by on-finished, body-parser, send, finalhandler).
// Preserves the exact ee-first DAG without forming cleanups -> listener -> cleanup -> cleanups cycles.

interface EventLike {
  on(ev: string, fn: (...args: unknown[]) => void): unknown
  once?(ev: string, fn: (...args: unknown[]) => void): unknown
  removeListener(ev: string, fn: (...args: unknown[]) => void): unknown
}

interface CleanupEntry {
  ee: EventLike
  event: string
  fn: (...args: unknown[]) => void
}

interface FirstState {
  done: ((err: unknown, ee: unknown, event: string, args: unknown[]) => void) | null
  fired: boolean
}

interface FirstThunk {
  (fn: (err: unknown, ee: unknown, event: string, args: unknown[]) => void): void
  cancel(): void
}

function makeOnevent(state: FirstState, event: string): (...args: unknown[]) => void {
  return function onevent(this: unknown, ...args: unknown[]) {
    if (state.fired) {
      return
    }
    state.fired = true
    const cb = state.done
    state.done = null
    if (!cb) {
      return
    }
    const err = event === 'error' ? args[0] : null
    cb(err, this, event, args)
  }
}

function first(
  stuff: readonly (readonly [EventLike, ...string[]])[],
  done?: (err: unknown, ee: unknown, event: string, args: unknown[]) => void,
): FirstThunk {
  if (!Array.isArray(stuff)) {
    throw new TypeError('arg must be an array of [ee, events...] arrays')
  }
  const state: FirstState = { done: done ?? null, fired: false }
  const cleanups: CleanupEntry[] = []

  for (let i = 0; i < stuff.length; i++) {
    const arr = stuff[i]
    if (!Array.isArray(arr) || arr.length < 2) {
      throw new TypeError('each array member must be [ee, events...]')
    }
    const ee = arr[0]
    for (let j = 1; j < arr.length; j++) {
      const event = arr[j]
      const fn = makeOnevent(state, event)
      if (typeof ee.once === 'function') {
        ee.once(event, fn)
      } else {
        ee.on(event, fn)
      }
      cleanups.push({ ee, event, fn })
    }
  }

  function cleanup(): void {
    state.fired = true
    state.done = null
    for (let i = 0; i < cleanups.length; i++) {
      const x = cleanups[i]
      x.ee.removeListener(x.event, x.fn)
    }
    cleanups.length = 0
  }

  const thunk = function thunk(
    fn: (err: unknown, ee: unknown, event: string, args: unknown[]) => void,
  ): void {
    state.done = fn
  } as FirstThunk

  thunk.cancel = cleanup
  return thunk
}

export default first
