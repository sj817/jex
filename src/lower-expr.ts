import type {
  CallExpression,
  MemberExpression,
  NewExpression,
  Node,
  ObjectExpression,
  Function as OxcFunction,
  UnaryExpression,
} from 'oxc-parser'
import {
  bareNewOnlyNames,
  builtinFunctionNames,
  builtinNewOps,
  callbackArity,
  errorSubclasses,
  globalCalls,
  type IR,
  importedCtorNewOps,
  intlCtors,
  methods,
  throwingGlobalCalls,
  throwingMethods,
  timerCalls,
} from './ir.ts'
import { lowerAssignment, lowerAssignmentExpr } from './lower-assign.ts'
import {
  checkNoArcMethod,
  lowerBuiltinMemberCall,
  lowerBuiltinStaticMember,
  lowerImportMetaMember,
  lowerInstanceof,
  lowerMetaProperty,
  lowerTaggedTemplate,
} from './lower-builtin.ts'
import { lowerClassExpression } from './lower-class.ts'
import { lowerBind } from './lower-stmt.ts'
import { lowerFunctionExpr, lowerGlobalIdentValue } from './lower-values.ts'
import {
  isProcessEnvMember,
  lowerProcessCall,
  lowerProcessMember,
  materializeNamespace,
  wrapBuiltinFn,
} from './node-builtins.ts'
import type { ScopeEnv } from './scope.ts'

export function lowerMember(env: ScopeEnv, n: MemberExpression): [IR, IR] {
  if (n.property.type === 'PrivateIdentifier') env.unit.fail(n)
  return [
    lowerExpr(env, n.object),
    n.computed ? lowerExpr(env, n.property) : ['str', n.property.name],
  ]
}

function lowerErrorCtor(env: ScopeEnv, callee: Node, args: Node[]): IR | null {
  for (const name of errorSubclasses) {
    if (!env.builtin(callee, name)) continue
    env.state.control = env.state.exceptions = true
    return ['builtin', `error_new_${name}`, ...args.map((a) => lowerExpr(env, a))]
  }
  return null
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

function lowerNewExpr(env: ScopeEnv, n: NewExpression): IR {
  const errCtor = lowerErrorCtor(env, n.callee, n.arguments)
  if (errCtor) return errCtor
  const args = n.arguments.map((a) => lowerExpr(env, a))
  if (
    n.callee.type === 'MemberExpression' &&
    !n.callee.computed &&
    n.callee.property.type === 'Identifier' &&
    env.builtin(n.callee.object, 'Intl')
  ) {
    const op = intlCtors.get(n.callee.property.name)
    if (!op) env.unit.fail(n, `unsupported new Intl.${n.callee.property.name}`)
    env.state.control = env.state.exceptions = true
    return ['builtin', op, ...args]
  }
  for (const [name, op, arcMsg] of importedCtorNewOps) {
    if (!env.importedCtor(n.callee, name)) continue
    if (arcMsg && env.state.noArc) env.unit.fail(n, arcMsg)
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
  if (env.builtin(n.callee, 'BigInt') || env.builtin(n.callee, 'Symbol'))
    env.unit.fail(n, 'BigInt and Symbol are not constructors')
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
        if (
          [
            'Math',
            'JSON',
            'console',
            'process',
            'performance',
            'crypto',
            'Reflect',
            'Intl',
            'navigator',
            'globalThis',
            'global',
          ].includes(x.name)
        )
          return ['str', 'object']
        if (!['Infinity', 'NaN'].includes(x.name)) return ['str', 'undefined']
      }
    }
    if (x.type === 'MemberExpression' && env.namespace(x)?.kind === 'builtin_ctor')
      return ['str', 'function']
    return ['typeof', lowerExpr(env, x)]
  }
  if (n.operator === 'void') return ['void', lowerExpr(env, n.argument)]
  if (n.operator === 'delete') return lowerDeleteExpr(env, n)
  if (!['!', '-', '+', '~'].includes(n.operator))
    env.unit.fail(n, `unsupported unary ${n.operator}`)
  const op = n.operator === '-' ? 'neg' : n.operator === '+' ? 'pos' : n.operator
  return [op, lowerExpr(env, n.argument)]
}

function lowerDeleteExpr(env: ScopeEnv, n: UnaryExpression): IR {
  const arg = n.argument
  if (arg.type === 'Identifier') env.unit.fail(n, 'delete of unqualified identifier')
  if (arg.type === 'MemberExpression') {
    if (arg.property.type === 'PrivateIdentifier') env.unit.fail(n, 'cannot delete private member')
    if (env.state.noArc) env.unit.fail(n, 'property writes require ARC')
    env.state.control = env.state.exceptions = true
    const key: IR = arg.computed ? lowerExpr(env, arg.property) : ['str', arg.property.name]
    if (arg.object.type === 'MemberExpression' && isProcessEnvMember(env, arg.object))
      return ['builtin', 'process_env_delete', key]
    return ['delete', lowerExpr(env, arg.object), key]
  }
  if (arg.type === 'ChainExpression' && arg.expression.type === 'MemberExpression') {
    const m = arg.expression
    if (m.property.type === 'PrivateIdentifier') env.unit.fail(n, 'cannot delete private member')
    if (env.state.noArc) env.unit.fail(n, 'property writes require ARC')
    env.state.control = env.state.exceptions = true
    const slot = env.allocSlot()
    const key: IR = m.computed ? lowerExpr(env, m.property) : ['str', m.property.name]
    return [
      'lazy',
      '??',
      ['guard', slot, lowerExpr(env, m.object), ['delete', ['local', slot], key]],
      ['bool', true],
    ]
  }
  return ['lazy', '??', ['void', lowerExpr(env, arg)], ['bool', true]]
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
  '==',
  '!=',
  '===',
  '!==',
])

function lowerBinaryExpr(env: ScopeEnv, n: Extract<Node, { type: 'BinaryExpression' }>): IR {
  if (n.left.type === 'PrivateIdentifier') {
    if (n.operator !== 'in') return env.unit.fail(n)
    env.state.control = env.state.exceptions = true
    const info = env.resolvePrivate(n.left, n.left.name)
    return ['hasPriv', info.slot, info.isStatic, lowerExpr(env, n.right)]
  }
  if (n.operator === 'in') {
    env.state.control = env.state.exceptions = true
    if (n.right.type === 'MemberExpression' && isProcessEnvMember(env, n.right))
      return ['builtin', 'process_env_has', lowerExpr(env, n.left)]
    return ['in', lowerExpr(env, n.left), lowerExpr(env, n.right)]
  }
  if (n.operator === 'instanceof') return lowerInstanceof(env, n.left, n.right, lowerExpr)
  if (
    (n.operator === '===' || n.operator === '!==' || n.operator === '==' || n.operator === '!=') &&
    (env.builtin(n.left, 'globalThis') || env.builtin(n.left, 'global')) &&
    (env.builtin(n.right, 'globalThis') || env.builtin(n.right, 'global'))
  )
    return ['bool', n.operator === '===' || n.operator === '==']
  if (!binaryOps.has(n.operator)) env.unit.fail(n, `unsupported operator ${n.operator}`)
  return [n.operator, lowerExpr(env, n.left), lowerExpr(env, n.right)]
}

function lowerObjectExpr(env: ScopeEnv, n: ObjectExpression): IR {
  const seen = new Set<string>()
  const pairs: IR[] = []
  for (const p of n.properties) {
    if (p.type === 'SpreadElement') {
      pairs.push(lowerExpr(env, p))
      continue
    }
    if (p.type !== 'Property') env.unit.fail(p, 'expected property')
    const isAccessor = p.kind === 'get' || p.kind === 'set'
    if (isAccessor) {
      if (p.computed) env.unit.fail(p, 'computed accessor keys are not supported')
      if (p.value.type !== 'FunctionExpression' || p.value.async || p.value.generator)
        env.unit.fail(p, 'expected synchronous accessor function')
      env.state.hasAccessors = env.state.control = env.state.exceptions = true
    } else if (p.kind !== 'init') {
      env.unit.fail(p, 'expected plain data property')
    }
    if (p.computed) {
      env.state.control = env.state.exceptions = true
      const val =
        p.method && p.value.type === 'FunctionExpression'
          ? lowerFunctionExpr(env, p.value, true)
          : lowerExpr(env, p.value)
      pairs.push(lowerExpr(env, p.key), val)
      continue
    }
    const rawKey =
      p.key.type === 'Identifier' ? p.key.name : p.key.type === 'Literal' ? p.key.value : null
    const key = typeof rawKey === 'number' && Number.isFinite(rawKey) ? String(rawKey) : rawKey
    if (typeof key !== 'string' || !key.isWellFormed() || key === '__proto__')
      env.unit.fail(p, 'expected unique string key without __proto__')
    if (isAccessor) {
      const accTag = `${p.kind}:${key}`
      if (seen.has(accTag) || seen.has(`val:${key}`))
        env.unit.fail(p, 'duplicate or conflicting accessor')
      seen.add(accTag)
      const fnExpr = lowerFunctionExpr(env, p.value as OxcFunction, true)
      pairs.push(['str', `\x00${p.kind === 'get' ? 'g' : 's'}:${key}`], fnExpr)
    } else {
      if (seen.has(`val:${key}`) || seen.has(`get:${key}`) || seen.has(`set:${key}`))
        env.unit.fail(p, 'expected unique string key without __proto__')
      seen.add(`val:${key}`)
      const val =
        p.method && p.value.type === 'FunctionExpression'
          ? lowerFunctionExpr(env, p.value, true)
          : lowerExpr(env, p.value)
      pairs.push(['str', key], val)
    }
  }
  return ['object', ...pairs]
}

function lowerMemberExpr(env: ScopeEnv, n: MemberExpression): IR {
  const metaMember = lowerImportMetaMember(env, n)
  if (metaMember) return metaMember
  if (!n.computed && n.property.type === 'PrivateIdentifier') {
    const info = env.resolvePrivate(n.property, n.property.name)
    env.state.control = env.state.exceptions = true
    return ['getPriv', info.slot, info.isStatic, lowerExpr(env, n.object), ['str', info.mangled]]
  }
  const builtinStatic = lowerBuiltinStaticMember(env, n)
  if (builtinStatic) return builtinStatic
  const b = env.namespace(n)
  if (b?.kind === 'fn') return ['named', b.id, callbackArity(b.n.params)]
  if (b?.kind === 'value') return ['global', b.id]
  if (b?.kind === 'builtin_fn') return wrapBuiltinFn(env, n, b)
  if (b?.kind === 'builtin_val')
    return b.prop ? ['get', ['builtin', b.op], ['str', b.prop]] : ['builtin', b.op]
  const proc = lowerProcessMember(env, n, lowerExpr)
  if (proc) return proc
  return ['get', ...lowerMember(env, n)]
}

function lowerMemberCall(env: ScopeEnv, n: CallExpression, c: MemberExpression, name: string): IR {
  const args = n.arguments.map((a) => lowerExpr(env, a))
  const builtinCall = lowerBuiltinMemberCall(env, n, c.object, name, args)
  if (builtinCall) return builtinCall
  const knownObj = env.state.objectMethods.has(name)
  if (!methods.has(name) && !env.state.classMethods.has(name) && !knownObj) {
    if (c.optional) return ['invoke', lowerExpr(env, c), ...args]
    env.unit.fail(n, `unsupported method .${name}`)
  }
  if (env.state.noArc && !env.state.classMethods.has(name) && !knownObj)
    checkNoArcMethod(env, n, name)
  if (throwingMethods.has(name) || knownObj) env.state.control = env.state.exceptions = true
  return ['method', name, lowerExpr(env, c.object), ...args]
}

function lowerCallExpr(env: ScopeEnv, n: CallExpression): IR {
  const c = n.callee
  const errCtor = lowerErrorCtor(env, c, n.arguments)
  if (errCtor) return errCtor
  for (const [name] of importedCtorNewOps) {
    if (name === 'TestSpecReporter') continue
    if (env.importedCtor(c, name)) env.unit.fail(n, `${name} requires new`)
  }
  for (const name of bareNewOnlyNames)
    if (env.builtin(c, name)) env.unit.fail(n, `${name} requires new`)
  if (env.builtin(c, 'Buffer')) env.unit.fail(n, 'use Buffer.from or Buffer.alloc')
  if (env.builtin(c, 'RegExp')) {
    env.state.control = env.state.exceptions = true
    return ['builtin', 'regex_call', ...n.arguments.map((a) => lowerExpr(env, a))]
  }
  if (env.builtin(c, 'Date')) {
    return ['builtin', 'date_call', ...n.arguments.map((a) => lowerExpr(env, a))]
  }
  if (env.builtin(c, 'Array')) {
    env.state.control = env.state.exceptions = true
    return ['builtin', 'array_new', ...n.arguments.map((a) => lowerExpr(env, a))]
  }
  if (env.builtin(c, 'Object')) {
    return ['builtin', 'object_call', ...n.arguments.map((a) => lowerExpr(env, a))]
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
    env.builtin(c.object, 'console') &&
    c.property.type === 'Identifier' &&
    c.property.name === 'log'
  )
    return ['log', ...n.arguments.map((a) => lowerExpr(env, a))]
  if (c.type === 'MemberExpression') {
    const procCall = lowerProcessCall(env, n, c, () => n.arguments.map((a) => lowerExpr(env, a)))
    if (procCall) return procCall
  }
  if (c.type === 'MemberExpression' && !c.computed && c.property.type === 'PrivateIdentifier') {
    const info = env.resolvePrivate(c.property, c.property.name)
    env.state.control = env.state.exceptions = true
    return [
      'callPriv',
      info.slot,
      info.isStatic,
      lowerExpr(env, c.object),
      ['str', info.mangled],
      ...n.arguments.map((a) => lowerExpr(env, a)),
    ]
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
  const bfn =
    fn?.kind === 'builtin_fn'
      ? fn
      : fn?.kind === 'namespace' || fn?.kind === 'builtin_ctor'
        ? fn.call
        : undefined
  if (bfn) {
    if (bfn.op === 'mod_createRequire')
      env.unit.fail(
        n,
        'createRequire() requires a top-level variable with import.meta.url, import.meta.filename, or a static path/file URL',
      )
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

function lowerIdentifier(env: ScopeEnv, n: Extract<Node, { type: 'Identifier' }>): IR {
  const ref = env.lookup(n.name)
  if (ref?.pending) env.unit.fail(n, 'binding used before initialization')
  if (ref) return env.load(ref)
  const selfSlot = env.classSelfs.get(n.name)
  if (selfSlot !== undefined) return ['global', selfSlot]
  const binding = env.unit.names.get(n.name)
  if (binding?.kind === 'fn') return ['named', binding.id, callbackArity(binding.n.params)]
  if (binding?.kind === 'value') return ['global', binding.id]
  if (binding?.kind === 'builtin_fn') return wrapBuiltinFn(env, n, binding)
  if (binding?.kind === 'builtin_val')
    return binding.prop
      ? ['get', ['builtin', binding.op], ['str', binding.prop]]
      : ['builtin', binding.op]
  if (binding?.kind === 'namespace') return materializeNamespace(env, n, binding.exports)
  if (n.name === 'undefined' && !binding) return ['undefined']
  if (!binding && (n.name === 'NaN' || n.name === 'Infinity')) return ['special', n.name]
  if (!binding) {
    const gv = lowerGlobalIdentValue(env, n)
    if (gv) return gv
  }
  return env.unit.fail(n, `unknown binding ${n.name}`)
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
    case 'MetaProperty':
      return lowerMetaProperty(env, n)
    case 'TaggedTemplateExpression':
      return lowerTaggedTemplate(
        env,
        n,
        (t) => lowerExpr(env, t),
        () => n.quasi.expressions.map((e) => lowerExpr(env, e)),
      )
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
    case 'ClassExpression':
      return lowerClassExpression(env, n)
    case 'Literal':
      if ('regex' in n && n.regex) {
        if (!n.regex.pattern.isWellFormed()) env.unit.fail(n, 'invalid RegExp literal')
        if (/[dv]/.test(n.regex.flags)) env.unit.fail(n, 'unsupported RegExp flag')
        env.state.control = env.state.exceptions = true
        return ['builtin', 'regex_new', ['str', n.regex.pattern], ['str', n.regex.flags]]
      }
      if ('bigint' in n && typeof n.bigint === 'string') {
        env.state.control = env.state.exceptions = true
        const raw = typeof n.raw === 'string' && n.raw.endsWith('n') ? n.raw.slice(0, -1) : n.bigint
        return ['bigint', raw]
      }
      if (n.value === null) return ['null']
      if (typeof n.value === 'string' && n.value.isWellFormed()) return ['str', n.value]
      if (typeof n.value === 'boolean') return ['bool', n.value]
      if (typeof n.value === 'number' && Number.isFinite(n.value)) return ['num', n.value]
      return env.unit.fail(n, 'unsupported literal')
    case 'UpdateExpression':
      return lowerAssignment(env, n, lowerExpr)
    case 'AssignmentExpression':
      return lowerAssignmentExpr(env, n, lowerExpr, lowerBind)
    case 'SequenceExpression': {
      const exprs = n.expressions
      if (!exprs.length) return ['undefined']
      if (exprs.length === 1) return lowerExpr(env, exprs[0])
      const effects: IR[] = exprs.slice(0, -1).map((e) => {
        const inner = e.type === 'ParenthesizedExpression' ? e.expression : e
        if (inner.type === 'AssignmentExpression') return lowerAssignment(env, inner, lowerExpr)
        return ['discard', lowerExpr(env, inner)]
      })
      return ['seq', ...effects, lowerExpr(env, exprs[exprs.length - 1])]
    }
    case 'Identifier':
      return lowerIdentifier(env, n)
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
    case 'YieldExpression':
      return env.unit.fail(n, 'yield requires a generator function')
    default:
      return env.unit.fail(n)
  }
}
