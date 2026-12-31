export interface LimitOptions {
  concurrency: number
  rejectOnClear?: boolean
}

export interface LimitFunction {
  <Arguments extends unknown[], ReturnType>(
    fn: (...args: Arguments) => PromiseLike<ReturnType> | ReturnType,
    ...args: Arguments
  ): Promise<ReturnType>
  readonly activeCount: number
  readonly pendingCount: number
  clearQueue(): void
  concurrency: number
  map<Input, ReturnType>(
    iterable: Iterable<Input>,
    fn: (input: Input, index: number) => PromiseLike<ReturnType> | ReturnType,
  ): Promise<ReturnType[]>
}

type TaskFn = (...args: unknown[]) => unknown
type Resolver = (value: unknown) => void
type Rejector = (reason?: unknown) => void

interface LimitState {
  concurrency: number
  rejectOnClear: boolean
  activeCount: number
  head: number
  size: number
  fns: Array<TaskFn | undefined>
  argsList: Array<unknown[] | undefined>
  resolves: Array<Resolver | undefined>
  rejects: Array<Rejector | undefined>
}

function validateConcurrency(concurrency: number): void {
  if (
    !((Number.isInteger(concurrency) || concurrency === Number.POSITIVE_INFINITY) && concurrency > 0)
  ) {
    throw new TypeError('Expected `concurrency` to be a number from 1 and up')
  }
}

function compactIfEmpty(state: LimitState): void {
  if (state.size === 0 && state.head > 0) {
    state.fns.length = 0
    state.argsList.length = 0
    state.resolves.length = 0
    state.rejects.length = 0
    state.head = 0
  }
}

function runNext(state: LimitState): void {
  if (state.activeCount >= state.concurrency || state.size <= 0) return
  const idx = state.head
  const fn = state.fns[idx]
  const args = state.argsList[idx]
  const resolve = state.resolves[idx]
  state.fns[idx] = undefined
  state.argsList[idx] = undefined
  state.resolves[idx] = undefined
  state.rejects[idx] = undefined
  state.head = idx + 1
  state.size -= 1
  compactIfEmpty(state)
  if (!fn || !args || !resolve) return
  state.activeCount += 1
  Promise.resolve().then(() => {
    void executeTask(state, fn, args, resolve)
  })
}

async function executeTask(
  state: LimitState,
  fn: TaskFn,
  args: unknown[],
  resolve: Resolver,
): Promise<void> {
  const result = (async () => fn(...args))()
  resolve(result)
  try {
    await result
  } catch {
    // Original rejection is preserved for the caller promise.
  }
  state.activeCount -= 1
  runNext(state)
}

function clearStateQueue(state: LimitState): void {
  if (!state.rejectOnClear) {
    state.fns.length = 0
    state.argsList.length = 0
    state.resolves.length = 0
    state.rejects.length = 0
    state.head = 0
    state.size = 0
    return
  }
  const abortError = AbortSignal.abort().reason
  while (state.size > 0) {
    const idx = state.head
    const reject = state.rejects[idx]
    state.fns[idx] = undefined
    state.argsList[idx] = undefined
    state.resolves[idx] = undefined
    state.rejects[idx] = undefined
    state.head = idx + 1
    state.size -= 1
    if (reject) reject(abortError)
  }
  compactIfEmpty(state)
}

export default function pLimit(input: number | LimitOptions): LimitFunction {
  let concurrency = 0
  let rejectOnClear = false
  if (typeof input === "object" && input !== null) {
    concurrency = input.concurrency
    rejectOnClear = input.rejectOnClear ?? false
  } else {
    concurrency = input
  }
  validateConcurrency(concurrency)
  if (typeof rejectOnClear !== "boolean") {
    throw new TypeError('Expected `rejectOnClear` to be a boolean')
  }

  const state: LimitState = {
    concurrency,
    rejectOnClear,
    activeCount: 0,
    head: 0,
    size: 0,
    fns: [],
    argsList: [],
    resolves: [],
    rejects: [],
  }

  const generator = (<Arguments extends unknown[], ReturnType>(
    fn: (...args: Arguments) => PromiseLike<ReturnType> | ReturnType,
    ...args: Arguments
  ): Promise<ReturnType> =>
    new Promise<ReturnType>((resolve, reject) => {
      state.fns.push(fn as TaskFn)
      state.argsList.push(args)
      state.resolves.push(resolve as Resolver)
      state.rejects.push(reject as Rejector)
      state.size += 1
      if (state.activeCount < state.concurrency) {
        runNext(state)
      }
    })) as LimitFunction

  Object.defineProperties(generator, {
    activeCount: {
      get: () => state.activeCount,
    },
    pendingCount: {
      get: () => state.size,
    },
    clearQueue: {
      value: () => {
        clearStateQueue(state)
      },
    },
    concurrency: {
      get: () => state.concurrency,
      set: (newConcurrency: number) => {
        validateConcurrency(newConcurrency)
        state.concurrency = newConcurrency
        queueMicrotask(() => {
          while (state.activeCount < state.concurrency && state.size > 0) {
            runNext(state)
          }
        })
      },
    },
    map: {
      async value<Input, ReturnType>(
        iterable: Iterable<Input>,
        fn: (input: Input, index: number) => PromiseLike<ReturnType> | ReturnType,
      ): Promise<ReturnType[]> {
        const promises: Promise<ReturnType>[] = []
        try {
          Array.from(iterable, (value, index) => {
            const promise = generator(fn, value, index)
            promises.push(promise)
            return promise
          })
        } catch (error) {
          for (const promise of promises) {
            promise.catch(() => {})
          }
          throw error
        }
        return Promise.all(promises)
      },
    },
  })

  return generator
}

export function limitFunction<Arguments extends unknown[], ReturnType>(
  fn: (...args: Arguments) => PromiseLike<ReturnType> | ReturnType,
  options: number | LimitOptions,
): ((...args: Arguments) => Promise<ReturnType>) & { clearQueue(): void } {
  const limit = pLimit(options)
  const limited = ((...args: Arguments) => limit(() => fn(...args))) as ((
    ...args: Arguments
  ) => Promise<ReturnType>) & { clearQueue(): void }
  Object.defineProperty(limited, "clearQueue", {
    value: limit.clearQueue,
  })
  return limited
}
