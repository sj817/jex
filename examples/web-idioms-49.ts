// Stage 21 (alpha.49): real-world Web framework & npm JS idioms.
const TAG = Symbol('tag')
const METHOD = 'greet'

const baseProto = {
  kind: 'proto',
  describe(this: { name: string; kind: string }) {
    return `${this.kind}:${this.name}`
  },
}
const inherited = { __proto__: baseProto, name: 'pathe' } as unknown as {
  name: string
  kind: string
  describe(): string
}

class CustomReturn {
  value = 0
  constructor(v: number) {
    // biome-ignore lint/correctness/noConstructorReturn: intentional ES constructor override test
    return { wrapped: v * 2 } as unknown as CustomReturn
  }
}

class RouterApp {
  #prefix: string
  #count = 0
  fetch = (name: string) => this.#dispatch(name)

  constructor(prefix: string) {
    this.#prefix = prefix
    this.handle = this.handle.bind(this)
  }

  get [TAG]() {
    return `${this.#prefix}#${this.#count}`
  }

  [METHOD](who: string) {
    return `${this.#prefix}:${who}`
  }

  #dispatch(name: string) {
    this.#count += 1
    return `${this.#prefix}/${name}#${this.#count}`
  }

  handle(name: string) {
    return this.fetch(name)
  }
}

function runPipeline(steps: ((ctx: string[], next: () => void) => void)[]): string {
  const log: string[] = []
  let i = 0
  const len = steps.length
  const next = () => {
    loop()
  }
  const loop = () => {
    if (i < len) steps[i++](log, next)
  }
  loop()
  return log.join('>')
}

function switchLex(code: number): string {
  switch (code) {
    case 1: {
      const label = 'one'
      return label
    }
    case 2:
      const label2 = 'two'
      return label2
    default:
      return 'other'
  }
}

const selfFn = ((n: number): string => {
  if (n <= 0) return (selfFn as unknown as { tag: string }).tag
  return selfFn(n - 1)
}) as ((n: number) => string) & { tag: string }
selfFn.tag = 'self-ok'

const app = new RouterApp('hono')
const detachedFetch = app.fetch
const detachedHandle = app.handle
const dynKey = 'greet'

const nums: number[] = []
nums[2] = 10
nums[2]++
nums.length = 4

const pipeOut = runPipeline([
  (ctx, next) => {
    ctx.push('mw1')
    next()
  },
  (ctx, next) => {
    ctx.push('mw2')
    next()
  },
  (ctx) => {
    ctx.push('end')
  },
])

const orig = new Response('stream-body', { status: 201, headers: { 'x-src': 'jex' } })
const cloned = new Response(orig.body, orig)

console.log(inherited.describe())
console.log(JSON.stringify(new CustomReturn(21)))
console.log(detachedFetch('a'), detachedHandle('b'), app[TAG], app[dynKey]('world'))
console.log(pipeOut, selfFn(3), switchLex(1), switchLex(2))
console.log(nums.length, nums[0] === undefined, nums[2], nums[3] === undefined)
console.log(cloned.status, cloned.headers.get('x-src'), await cloned.text())
