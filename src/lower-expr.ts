import type {
  ArrowFunctionExpression,
  CallExpression,
  MemberExpression,
  NewExpression,
  Node,
  ObjectExpression,
  Function as OxcFunction,
  UnaryExpression,
} from 'oxc-parser'
import {
  abortSignalCalls,
  arrayBufferCalls,
  arrayCalls,
  arrayMutations,
  bareNewOnlyNames,
  bufferCalls,
  bufferMutations,
  builtinFunctionNames,
  builtinInstanceKinds,
  builtinNewOps,
  callbackArity,
  collectionMutations,
  consoleCalls,
  dateCalls,
  dateMutations,
  eventMutations,
  globalCalls,
  globalCryptoCalls,
  type IR,
  importedCtorNewOps,
  jsonCalls,
  mathCalls,
  mathConstants,
  methods,
  numberCalls,
  numberConstants,
  objectCalls,
  perfCalls,
  promiseCalls,
  responseCalls,
  streamNetMethods,
  streamRoles,
  stringCalls,
  subtleCalls,
  throwingGlobalCalls,
  throwingMethods,
  timerCalls,
  typedArraySpecs,
  uint8Calls,
  urlCalls,
  webSocketConstants,
  webStreamKinds,
} from './ir.ts'
import { lowerAssignment } from './lower-assign.ts'
import { lowerProcessCall, lowerProcessMember, wrapBuiltinFn } from './node-builtins.ts'
import type { ScopeEnv } from './scope.ts'

export function lowerMember(env: ScopeEnv, n: MemberExpression): [IR, IR] {
  if (n.property.type === 'PrivateIdentifier') env.unit.fail(n)
  return [
    lowerExpr(env, n.object),
    n.computed ? lowerExpr(env, n.property) : ['str', n.property.name],
  ]
}

function makeError(env: ScopeEnv, args: Node[], site: Node): IR {
  if (args.length > 1 || args[0]?.type === 'SpreadElement')
    env.unit.fail(site, 'Error accepts one message')
  return ['errorObject', args.length ? lowerExpr(env, args[0]) : ['undefined']]
}

function lowerChain(env: ScopeEnv, root: Node): IR {
  const steps: Node[] = []
  let cursor = root
  while (cursor.type === 'MemberExpression' || cursor.type === 'CallExpression') {
    if (cursor.optional)
      steps.unshift(cursor.type === 'MemberExpression' ? cursor.object : cursor.callee)
    cursor = cursor.type === 'MemberExpression' ? cursor.object : cursor.callee
  }
  function next(i: number): IR {
    const base = steps[i]
    if (!base) return lowerExpr(env, root)
    const value = lowerExpr(env, base)
    const slot = env.allocSlot()
    env.replacements.set(base, ['local', slot])
    const result = next(i + 1)
    env.replacements.delete(base)
    return ['guard', slot, value, result]
  }
  return next(0)
}

function lowerFunctionExpr(env: ScopeEnv, n: ArrowFunctionExpression | OxcFunction): IR {
  if (n.generator || n.id || !n.body)
    env.unit.fail(n, 'expected an anonymous non-generator function')
  if (n.async && env.state.noArc) env.unit.fail(n, 'Promise and async require ARC')
  const id = ++env.state.nextId
  const captures: IR[] = []
  env.state.all[id] = env.state.compile(
    env.unit,
    n.params,
    n.body.type === 'BlockStatement' ? n.body.body : n.body,
    {
      outer:
        n.type === 'ArrowFunctionExpression'
          ? (name) => env.lookup(name)
          : (name) => (name === '#this' ? undefined : env.lookup(name)),
      captures,
      isAsync: n.async,
    },
  )
  return ['closure', id, callbackArity(n.params), ...captures]
}

function lowerNewExpr(env: ScopeEnv, n: NewExpression): IR {
  if (env.builtin(n.callee, 'Error')) return makeError(env, n.arguments, n)
  const args = n.arguments.map((a) => lowerExpr(env, a))
  for (const [name, op, arcMsg] of importedCtorNewOps) {
    if (!env.importedCtor(n.callee, name)) continue
    if (env.state.noArc) env.unit.fail(n, arcMsg)
    env.state.control = env.state.exceptions = true
    return ['builtin', op, ...args]
  }
  for (const [name, op, throws, needsArc, arcMsg] of builtinNewOps) {
    if (!env.builtin(n.callee, name)) continue
    if (needsArc && env.state.noArc) env.unit.fail(n, arcMsg ?? 'Promise and async require ARC')
    if (throws || ((name === 'Map' || name === 'Set') && n.arguments.length))
      env.state.control = env.state.exceptions = true
    return ['builtin', op, ...args]
  }
  if (env.builtin(n.callee, 'Buffer'))
    env.unit.fail(n, 'use Buffer.from or Buffer.alloc instead of new Buffer')
  return ['invoke', ['target', 'construct', 0, lowerExpr(env, n.callee), ['str', '']], ...args]
}

function lowerUnaryExpr(env: ScopeEnv, n: UnaryExpression): IR {
  if (n.operator === 'typeof') {
    const x = n.argument
    if (x.type === 'Identifier' && !env.lookup(x.name)) {
      const b = env.unit.names.get(x.name)
      if (b?.kind === 'builtin_ctor' || (b?.kind === 'namespace' && b.call))
        return ['str', 'function']
      if (b?.kind === 'namespace') return ['str', 'object']
      if (!b) {
        if (builtinFunctionNames.has(x.name)) return ['str', 'function']
        if (['Math', 'JSON', 'console', 'process', 'performance', 'crypto'].includes(x.name))
          return ['str', 'object']
        if (!['Infinity', 'NaN'].includes(x.name)) return ['str', 'undefined']
      }
    }
    if (x.type === 'MemberExpression' && env.namespace(x)?.kind === 'builtin_ctor')
      return ['str', 'function']
    return ['typeof', lowerExpr(env, x)]
  }
  if (n.operator === 'void') return ['void', lowerExpr(env, n.argument)]
  if (!['!', '-', '+', '~'].includes(n.operator))
    env.unit.fail(n, `unsupported unary ${n.operator}`)
  const op = n.operator === '-' ? 'neg' : n.operator === '+' ? 'pos' : n.operator
  return [op, lowerExpr(env, n.argument)]
}

const binaryOps = new Set([
  '+',
  '-',
  '*',
  '/',
  '%',
  '**',
  '&',
  '|',
  '^',
  '<<',
  '>>',
  '>>>',
  '<',
  '<=',
  '>',
  '>=',
  '===',
  '!==',
])

function lowerBinaryExpr(env: ScopeEnv, n: Extract<Node, { type: 'BinaryExpression' }>): IR {
  if (n.left.type === 'PrivateIdentifier') return env.unit.fail(n)
  if (n.operator === 'instanceof') {
    if (env.builtin(n.right, 'Error')) return ['isError', lowerExpr(env, n.left)]
    for (const [name, kind] of builtinInstanceKinds) {
      if (env.builtin(n.right, name)) return ['isKind', kind, lowerExpr(env, n.left)]
    }
    if (env.builtin(n.right, 'Buffer')) return ['isBuffer', lowerExpr(env, n.left)]
    if (env.builtin(n.right, 'TextEncoder')) return ['isTextEncoder', lowerExpr(env, n.left)]
    if (env.builtin(n.right, 'TextDecoder')) return ['isTextDecoder', lowerExpr(env, n.left)]
    if (env.builtin(n.right, 'Event')) return ['isEvent', lowerExpr(env, n.left)]
    if (env.builtin(n.right, 'CustomEvent')) return ['isCustomEvent', lowerExpr(env, n.left)]
    if (env.builtin(n.right, 'Blob')) return ['isBlob', lowerExpr(env, n.left)]
    if (env.builtin(n.right, 'File')) return ['isFile', lowerExpr(env, n.left)]
    for (const [name, tag] of typedArraySpecs) {
      if (env.builtin(n.right, name)) return ['isTypedArray', tag, lowerExpr(env, n.left)]
    }
    if (env.importedCtor(n.right, 'EventEmitter'))
      return ['isKind', 'event_emitter', lowerExpr(env, n.left)]
    if (env.importedCtor(n.right, 'StringDecoder'))
      return ['isKind', 'string_decoder', lowerExpr(env, n.left)]
    if (env.importedCtor(n.right, 'Server')) return ['isKind', 'net_server', lowerExpr(env, n.left)]
    if (env.importedCtor(n.right, 'Socket')) return ['isKind', 'net_socket', lowerExpr(env, n.left)]
    if (env.importedCtor(n.right, 'Console'))
      return ['isKind', 'console_obj', lowerExpr(env, n.left)]
    if (env.importedCtor(n.right, 'AsyncLocalStorage'))
      return ['isKind', 'async_local', lowerExpr(env, n.left)]
    if (env.builtin(n.right, 'CryptoKey')) return ['isCryptoKey', lowerExpr(env, n.left)]
    for (const [name, role] of streamRoles) {
      if (env.importedCtor(n.right, name)) return ['isStream', role, lowerExpr(env, n.left)]
    }
    for (const [name, kind] of webStreamKinds) {
      if (env.builtin(n.right, name)) return ['isWebStream', kind, lowerExpr(env, n.left)]
    }
    if (env.builtin(n.right, 'Object')) return ['isObjectInstance', lowerExpr(env, n.left)]
    return ['instance', lowerExpr(env, n.left), lowerExpr(env, n.right)]
  }
  if (!binaryOps.has(n.operator)) env.unit.fail(n, `unsupported operator ${n.operator}`)
  return [n.operator, lowerExpr(env, n.left), lowerExpr(env, n.right)]
}

function lowerObjectExpr(env: ScopeEnv, n: ObjectExpression): IR {
  const keys = new Set<string>()
  const pairs: IR[] = []
  for (const p of n.properties) {
    if (p.type === 'SpreadElement') {
      pairs.push(lowerExpr(env, p))
      continue
    }
    if (p.type !== 'Property' || p.method || p.computed || p.kind !== 'init')
      env.unit.fail(p, 'expected plain data property')
    const rawKey =
      p.key.type === 'Identifier' ? p.key.name : p.key.type === 'Literal' ? p.key.value : null
    const key = typeof rawKey === 'number' && Number.isFinite(rawKey) ? String(rawKey) : rawKey
    if (typeof key !== 'string' || !key.isWellFormed() || key === '__proto__' || keys.has(key))
      env.unit.fail(p, 'expected unique string key without __proto__')
    keys.add(key)
    pairs.push(['str', key], lowerExpr(env, p.value))
  }
  return ['object', ...pairs]
}

function lowerMemberExpr(env: ScopeEnv, n: MemberExpression): IR {
  const obj = n.object
  if (env.builtin(obj, 'Math') && !n.computed && n.property.type === 'Identifier') {
    const value = mathConstants.get(n.property.name)
    if (value === undefined) env.unit.fail(n, 'unsupported Math member')
    return ['num', value]
  }
  if (env.builtin(obj, 'Number') && !n.computed && n.property.type === 'Identifier') {
    const value = numberConstants.get(n.property.name)
    if (value === undefined) env.unit.fail(n, 'unsupported Number member')
    if (value === 'NaN' || value === 'Infinity') return ['special', value]
    if (value === '-Infinity') return ['neg', ['special', 'Infinity']]
    return ['num', value]
  }
  if (env.builtin(obj, 'WebSocket') && !n.computed && n.property.type === 'Identifier') {
    const value = webSocketConstants.get(n.property.name)
    if (value !== undefined) return ['num', value]
    env.unit.fail(n, `unsupported WebSocket.${n.property.name}`)
  }
  if (env.builtin(obj, 'performance') && !n.computed && n.property.type === 'Identifier') {
    if (n.property.name === 'timeOrigin') return ['builtin', 'perf_timeOrigin']
    env.unit.fail(n, `unsupported performance.${n.property.name}`)
  }
  if (!n.computed && n.property.type === 'Identifier' && n.property.name === 'BYTES_PER_ELEMENT') {
    if (env.builtin(obj, 'Uint8Array')) return ['num', 1]
    for (const [name, , size] of typedArraySpecs) if (env.builtin(obj, name)) return ['num', size]
  }
  const b = env.namespace(n)
  if (b?.kind === 'fn') return ['named', b.id, callbackArity(b.n.params)]
  if (b?.kind === 'value') return ['global', b.id]
  if (b?.kind === 'builtin_fn') return wrapBuiltinFn(env, n, b)
  if (b?.kind === 'builtin_val') return ['builtin', b.op]
  const proc = lowerProcessMember(env, n, lowerExpr)
  if (proc) return proc
  return ['get', ...lowerMember(env, n)]
}

function lowerBuiltinMemberCall(
  env: ScopeEnv,
  n: CallExpression,
  obj: Node,
  name: string,
  args: IR[],
): IR | null {
  if (env.builtin(obj, 'Math')) {
    if (!mathCalls.has(name)) env.unit.fail(n, `unsupported Math.${name}`)
    return ['math', name, ...args]
  }
  if (env.builtin(obj, 'Object')) {
    if (!objectCalls.has(name)) env.unit.fail(n, `unsupported Object.${name}`)
    if (
      env.state.noArc &&
      name === 'assign' &&
      !(n.arguments.length > 0 && n.arguments[0].type === 'ObjectExpression')
    )
      env.unit.fail(n, 'Object.assign mutation requires ARC')
    if (name !== 'is') env.state.control = env.state.exceptions = true
    return ['builtin', `object_${name}`, ...args]
  }
  if (env.builtin(obj, 'Array')) {
    if (!arrayCalls.has(name)) env.unit.fail(n, `unsupported Array.${name}`)
    if (name === 'isArray') return ['isArray', ...args]
    if (name === 'from') env.state.control = env.state.exceptions = true
    return ['builtin', `array_${name}`, ...args]
  }
  if (env.builtin(obj, 'AbortSignal')) {
    if (!abortSignalCalls.has(name)) env.unit.fail(n, `unsupported AbortSignal.${name}`)
    if (env.state.noArc && name !== 'abort') env.unit.fail(n, 'AbortSignal requires ARC')
    env.state.control = env.state.exceptions = true
    return ['builtin', `abortsignal_${name}`, ...args]
  }
  if (
    obj.type === 'MemberExpression' &&
    !obj.computed &&
    obj.property.type === 'Identifier' &&
    obj.property.name === 'subtle' &&
    env.builtin(obj.object, 'crypto')
  ) {
    if (!subtleCalls.has(name)) env.unit.fail(n, `unsupported crypto.subtle.${name}`)
    if (env.state.noArc) env.unit.fail(n, 'WebCrypto subtle requires ARC')
    env.state.control = env.state.exceptions = true
    return ['builtin', `subtle_${name}`, ...args]
  }
  if (env.builtin(obj, 'crypto')) {
    if (!globalCryptoCalls.has(name)) env.unit.fail(n, `unsupported crypto.${name}`)
    if (env.state.noArc && name === 'getRandomValues')
      env.unit.fail(n, 'crypto.getRandomValues requires ARC')
    if (name === 'getRandomValues') env.state.control = env.state.exceptions = true
    return ['builtin', `crypto_${name}`, ...args]
  }
  const tables: [string, Set<string>, string, boolean, boolean][] = [
    ['JSON', jsonCalls, 'json_', true, false],
    ['String', stringCalls, 'string_', name === 'fromCodePoint', false],
    ['Number', numberCalls, 'number_', false, false],
    ['Date', dateCalls, 'date_', false, false],
    ['Promise', promiseCalls, 'promise_', true, true],
    ['performance', perfCalls, 'perf_', false, false],
    ['Uint8Array', uint8Calls, 'uint8_', true, false],
    ['Buffer', bufferCalls, 'buffer_', true, false],
    ['ArrayBuffer', arrayBufferCalls, 'arraybuffer_', false, false],
    ['URL', urlCalls, 'url_', false, false],
    ['Response', responseCalls, 'response_', true, false],
    ['console', consoleCalls, 'console_', false, false],
    ...typedArraySpecs.map(([ta, tag]): [string, Set<string>, string, boolean, boolean] => [
      ta,
      uint8Calls,
      `ta_${tag}_`,
      true,
      false,
    ]),
  ]
  for (const [ns, set, prefix, throws, needsArc] of tables) {
    if (!env.builtin(obj, ns)) continue
    if (needsArc && env.state.noArc) env.unit.fail(n, 'Promise and async require ARC')
    if (!set.has(name)) env.unit.fail(n, `unsupported ${ns}.${name}`)
    if (throws) env.state.control = env.state.exceptions = true
    return ['builtin', `${prefix}${name}`, ...args]
  }
  return null
}

function checkNoArcMethod(env: ScopeEnv, n: CallExpression, name: string): void {
  if (arrayMutations.has(name)) env.unit.fail(n, 'array mutation requires ARC')
  if (collectionMutations.has(name)) env.unit.fail(n, 'collection mutation requires ARC')
  if (dateMutations.has(name)) env.unit.fail(n, 'date mutation requires ARC')
  if (bufferMutations.has(name)) env.unit.fail(n, 'buffer mutation requires ARC')
  if (eventMutations.has(name)) env.unit.fail(n, 'event mutation requires ARC')
  if (name === 'append') env.unit.fail(n, 'URLSearchParams mutation requires ARC')
  if (name === 'encodeInto') env.unit.fail(n, 'TextEncoder.encodeInto requires ARC')
  if (name === 'update' || name === 'digest')
    env.unit.fail(n, 'stateful crypto Hash/Hmac requires ARC')
  if (
    name === 'text' ||
    name === 'json' ||
    name === 'bytes' ||
    name === 'arrayBuffer' ||
    name === 'blob'
  )
    env.unit.fail(n, 'Promise and async require ARC')
  if (name === 'kill') env.unit.fail(n, 'child_process.spawn requires ARC')
  if (streamNetMethods.has(name)) env.unit.fail(n, 'stream and network methods require ARC')
  if (['listen', 'close', 'on', 'setHeader', 'removeHeader', 'writeHead', 'end'].includes(name))
    env.unit.fail(n, 'node:http requires ARC')
  if (name === 'next') env.unit.fail(n, 'iterator mutation requires ARC')
}

function lowerMemberCall(env: ScopeEnv, n: CallExpression, c: MemberExpression, name: string): IR {
  const args = n.arguments.map((a) => lowerExpr(env, a))
  const builtinCall = lowerBuiltinMemberCall(env, n, c.object, name, args)
  if (builtinCall) return builtinCall
  if (!methods.has(name) && !env.state.classMethods.has(name)) {
    if (c.optional) return ['invoke', lowerExpr(env, c), ...args]
    env.unit.fail(n, `unsupported method .${name}`)
  }
  if (env.state.noArc && !env.state.classMethods.has(name)) checkNoArcMethod(env, n, name)
  if (throwingMethods.has(name)) env.state.control = env.state.exceptions = true
  return ['method', name, lowerExpr(env, c.object), ...args]
}

function lowerCallExpr(env: ScopeEnv, n: CallExpression): IR {
  const c = n.callee
  if (env.builtin(c, 'Error')) return makeError(env, n.arguments, n)
  for (const [name] of importedCtorNewOps)
    if (env.importedCtor(c, name)) env.unit.fail(n, `${name} requires new`)
  for (const name of bareNewOnlyNames)
    if (env.builtin(c, name)) env.unit.fail(n, `${name} requires new`)
  if (env.builtin(c, 'Buffer')) env.unit.fail(n, 'use Buffer.from or Buffer.alloc')
  if (env.builtin(c, 'RegExp')) {
    env.state.control = env.state.exceptions = true
    return ['builtin', 'regex_call', ...n.arguments.map((a) => lowerExpr(env, a))]
  }
  if (c.type === 'Identifier' && env.builtin(c, c.name) && globalCalls.has(c.name)) {
    if (c.name === 'queueMicrotask' && env.state.noArc)
      env.unit.fail(n, 'Promise and async require ARC')
    else if (c.name === 'fetch' && env.state.noArc) env.unit.fail(n, 'fetch requires ARC')
    else if (timerCalls.has(c.name) && env.state.noArc) env.unit.fail(n, 'timers require ARC')
    if (throwingGlobalCalls.has(c.name) || timerCalls.has(c.name))
      env.state.control = env.state.exceptions = true
    return ['builtin', `global_${c.name}`, ...n.arguments.map((a) => lowerExpr(env, a))]
  }
  if (c.type === 'MemberExpression' && c.object.type === 'Super') {
    if (!env.home?.derived || !env.ready || c.computed || c.property.type !== 'Identifier')
      env.unit.fail(c, 'expected super.method()')
    return [
      'invoke',
      ['target', 'parent_method', env.home.slot, ['receiver'], ['str', c.property.name]],
      ...n.arguments.map((a) => lowerExpr(env, a)),
    ]
  }
  if (env.replacements.has(c))
    return ['invoke', lowerExpr(env, c), ...n.arguments.map((a) => lowerExpr(env, a))]
  if (
    c.type === 'MemberExpression' &&
    !c.computed &&
    c.object.type === 'Identifier' &&
    c.object.name === 'console' &&
    !env.lookup('console') &&
    !env.unit.names.has('console') &&
    c.property.name === 'log'
  )
    return ['log', ...n.arguments.map((a) => lowerExpr(env, a))]
  if (c.type === 'MemberExpression') {
    const procCall = lowerProcessCall(env, n, c, () => n.arguments.map((a) => lowerExpr(env, a)))
    if (procCall) return procCall
  }
  const ns = c.type === 'MemberExpression' ? env.namespace(c) : undefined
  if (!ns && c.type === 'MemberExpression' && !c.computed && c.property.type === 'Identifier')
    return lowerMemberCall(env, n, c, c.property.name)
  const fn =
    c.type === 'MemberExpression'
      ? ns
      : c.type === 'Identifier' && !env.lookup(c.name)
        ? env.unit.names.get(c.name)
        : undefined
  const args = n.arguments.map((a) => lowerExpr(env, a))
  const bfn = fn?.kind === 'builtin_fn' ? fn : fn?.kind === 'namespace' ? fn.call : undefined
  if (bfn) {
    if (bfn.needsArc && env.state.noArc)
      env.unit.fail(n, bfn.arcMsg ?? 'Promise and async require ARC')
    if (bfn.throws) env.state.control = env.state.exceptions = true
    return ['builtin', bfn.op, ...args]
  }
  if (fn?.kind !== 'fn') {
    if (c.type === 'Identifier' && !env.lookup(c.name) && !env.unit.names.has(c.name))
      env.unit.fail(n, `unsupported call ${c.name}`)
    return ['invoke', lowerExpr(env, c), ...args]
  }
  return ['call', fn.id, ...args]
}

export function lowerExpr(env: ScopeEnv, n: Node | null): IR {
  if (!n) throw Error('missing expression')
  const replacement = env.replacements.get(n)
  if (replacement) return replacement
  switch (n.type) {
    case 'ThisExpression': {
      const self = env.lookup('#this')
      if (!self || self.pending) env.unit.fail(n, 'this requires a class method')
      return env.load(self)
    }
    case 'NewExpression':
      return lowerNewExpr(env, n)
    case 'ChainExpression':
      return lowerChain(env, n.expression)
    case 'LogicalExpression':
      return ['lazy', n.operator, lowerExpr(env, n.left), lowerExpr(env, n.right)]
    case 'SpreadElement':
      return ['spread', lowerExpr(env, n.argument)]
    case 'TemplateLiteral': {
      let result: IR = ['str', '']
      for (const [i, q] of n.quasis.entries()) {
        if (!q.value.cooked?.isWellFormed()) env.unit.fail(q, 'invalid template literal')
        if (i) result = ['+', result, lowerExpr(env, n.expressions[i - 1])]
        if (q.value.cooked) result = ['+', result, ['str', q.value.cooked]]
      }
      return result
    }
    case 'ArrowFunctionExpression':
    case 'FunctionExpression':
      return lowerFunctionExpr(env, n)
    case 'Literal':
      if ('regex' in n && n.regex) {
        if (!n.regex.pattern.isWellFormed()) env.unit.fail(n, 'invalid RegExp literal')
        if (/[dv]/.test(n.regex.flags)) env.unit.fail(n, 'unsupported RegExp flag')
        env.state.control = env.state.exceptions = true
        return ['builtin', 'regex_new', ['str', n.regex.pattern], ['str', n.regex.flags]]
      }
      if ('bigint' in n) env.unit.fail(n, 'unsupported literal')
      if (n.value === null) return ['null']
      if (typeof n.value === 'string' && n.value.isWellFormed()) return ['str', n.value]
      if (typeof n.value === 'boolean') return ['bool', n.value]
      if (typeof n.value === 'number' && Number.isFinite(n.value)) return ['num', n.value]
      return env.unit.fail(n, 'unsupported literal')
    case 'UpdateExpression':
      return lowerAssignment(env, n, lowerExpr)
    case 'Identifier': {
      const ref = env.lookup(n.name)
      if (ref?.pending) env.unit.fail(n, 'binding used before initialization')
      if (ref) return env.load(ref)
      const binding = env.unit.names.get(n.name)
      if (binding?.kind === 'fn') return ['named', binding.id, callbackArity(binding.n.params)]
      if (binding?.kind === 'value') return ['global', binding.id]
      if (binding?.kind === 'builtin_fn') return wrapBuiltinFn(env, n, binding)
      if (binding?.kind === 'builtin_val') return ['builtin', binding.op]
      if (n.name === 'undefined' && !binding) return ['undefined']
      if (!binding && (n.name === 'NaN' || n.name === 'Infinity')) return ['special', n.name]
      return env.unit.fail(n, `unknown binding ${n.name}`)
    }
    case 'TSAsExpression':
    case 'TSSatisfiesExpression':
    case 'TSNonNullExpression':
    case 'TSTypeAssertion':
    case 'ParenthesizedExpression':
      return lowerExpr(env, n.expression)
    case 'UnaryExpression':
      return lowerUnaryExpr(env, n)
    case 'BinaryExpression':
      return lowerBinaryExpr(env, n)
    case 'ConditionalExpression':
      return [
        '?:',
        lowerExpr(env, n.test),
        lowerExpr(env, n.consequent),
        lowerExpr(env, n.alternate),
      ]
    case 'ArrayExpression':
      if (n.elements.some((e) => !e)) env.unit.fail(n, 'expected dense array')
      return ['array', ...n.elements.map((e) => lowerExpr(env, e))]
    case 'ObjectExpression':
      return lowerObjectExpr(env, n)
    case 'MemberExpression':
      return lowerMemberExpr(env, n)
    case 'CallExpression':
      return lowerCallExpr(env, n)
    case 'AwaitExpression':
      return env.unit.fail(n, 'await requires an async function')
    default:
      return env.unit.fail(n)
  }
}
