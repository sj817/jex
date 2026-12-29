import { Url } from 'node:url'

// 1. Function-scoped var hoisting, duplicate var, block/loop escape & module-level var
var topVal = 10
var topVal
if (true) {
  var hoistedBlock = topVal + 5
}

function sumWithVar(limit: number) {
  var total = 0
  for (var i = 0; i < limit; i++) {
    if (i % 2 === 0) {
      var lastEven = i
    }
    total += i
  }
  var total
  return `${total}:${i}:${lastEven}`
}

// 2. arguments object & arrow function inheriting outer arguments
function collectArgs(first: number, ..._unused: number[]) {
  const inner = () => arguments.length
  let acc = first
  for (let i = 1; i < arguments.length; i++) acc += arguments[i]
  return `${inner()}:${acc}`
}

// 3. Undeclared & var for-in
function forInVariants(obj: Record<string, number>) {
  const keys1: string[] = []
  let k = ''
  for (k in obj) keys1.push(k)
  const keys2: string[] = []
  for (var vk in obj) keys2.push(vk)
  return `${keys1.join(',')}|${keys2.join(',')}|${vk}`
}

// 4. Derived constructor statements before super()
class BaseErr extends Error {
  code: string
  constructor(msg: string, code: string) {
    super(msg)
    this.code = code
  }
}

class PathErr extends BaseErr {
  path: string
  constructor(rawPath: string) {
    const normalized = rawPath.trim().toLowerCase()
    const msg = `bad:${normalized}`
    super(msg, 'E_PATH')
    this.path = normalized
  }
}

// 5. First-class built-in constructors, Math/console methods, Object(), url.Url & process flags
const maxFn = Math.max
const mkTypeErr = TypeError
const boxed = Object({ a: 1 })
const emptyBox = Object(null)
const legacy = new Url()
const perr = new PathErr('  /API/V1  ')

console.log('var:', topVal, hoistedBlock, sumWithVar(5))
console.log('args:', collectArgs(10, 20, 30))
console.log('forin:', forInVariants({ x: 1, y: 2 }))
console.log('derived:', perr.message, perr.code, perr.path, perr instanceof BaseErr, perr instanceof Error)
console.log(
  'builtins:',
  maxFn(3, 9, 2),
  mkTypeErr('bad').name,
  boxed.a,
  typeof emptyBox,
  legacy instanceof Url,
  legacy.pathname === null,
  (process as any).noDeprecation === undefined,
  (process as any).browser === undefined,
  (process as any).type === undefined,
)
