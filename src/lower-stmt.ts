import type {
  Class,
  ForOfStatement,
  ForStatement,
  Node,
  SwitchStatement,
  TryStatement,
} from 'oxc-parser'
import { callbackArity, type Field, type IR } from './ir.ts'
import { lowerAssignment } from './lower-assign.ts'
import { lowerExpr } from './lower-expr.ts'
import type { Stmt } from './modules.ts'
import type { ScopeEnv } from './scope.ts'

export function lowerBind(
  env: ScopeEnv,
  n: Node,
  value: IR,
  kind: 'const' | 'let' | 'assign',
): IR[] {
  if (n.type === 'AssignmentPattern')
    return lowerBind(env, n.left, ['lazy', 'default', value, lowerExpr(env, n.right)], kind)
  if (n.type === 'Identifier') {
    if (kind === 'assign') return [env.storeBinding(n, value)]
    env.current().delete(n.name)
    if (env.moduleScope()) {
      const b = env.unit.names.get(n.name)
      if (b?.kind !== 'value') env.unit.fail(n)
      return [['globalInit', b.id, value]]
    }
    const ref = env.declare(n, kind === 'const')
    const decl: IR = ['init', ref.slot, value]
    env.fixups.push(() => {
      if (ref.state.captured && !ref.constant && !env.state.noArc) decl[2] = ['array', value]
    })
    return [decl]
  }
  if (n.type !== 'ArrayPattern' && n.type !== 'ObjectPattern')
    env.unit.fail(n, 'unsupported binding')
  const slot = env.allocSlot()
  const base: IR = ['local', slot]
  const code: IR[] = [['init', slot, [n.type === 'ArrayPattern' ? 'asArray' : 'asObject', value]]]
  if (n.type === 'ArrayPattern') {
    n.elements.forEach((e, i) => {
      if (!e) return
      if (e.type === 'RestElement')
        code.push(...lowerBind(env, e.argument, ['method', 'slice', base, ['num', i]], kind))
      else code.push(...lowerBind(env, e, ['get', base, ['num', i]], kind))
    })
  } else {
    const keys: IR[] = []
    for (const p of n.properties) {
      if (p.type === 'RestElement') {
        code.push(...lowerBind(env, p.argument, ['omit', base, ...keys], kind))
        continue
      }
      if (p.computed) env.unit.fail(p, 'computed pattern key')
      const key =
        p.key.type === 'Identifier' ? p.key.name : p.key.type === 'Literal' ? p.key.value : null
      if (typeof key !== 'string' || !key.isWellFormed()) env.unit.fail(p, 'expected string key')
      keys.push(['str', key])
      code.push(...lowerBind(env, p.value, ['get', base, ['str', key]], kind))
    }
  }
  code.push(['set', slot, ['undefined']])
  return code
}

function lowerEffect(env: ScopeEnv, n: Node): IR {
  if (n.type === 'ParenthesizedExpression') return lowerEffect(env, n.expression)
  if (
    n.type === 'AssignmentExpression' &&
    n.operator === '=' &&
    (n.left.type === 'ArrayPattern' || n.left.type === 'ObjectPattern')
  )
    return ['block', ...lowerBind(env, n.left, lowerExpr(env, n.right), 'assign')]
  return n.type === 'AssignmentExpression'
    ? lowerAssignment(env, n, lowerExpr)
    : ['discard', lowerExpr(env, n)]
}

function lowerClassDeclaration(env: ScopeEnv, n: Class): IR[] {
  if (!env.moduleScope() || !n.id || n.abstract || n.declare || n.decorators?.length)
    env.unit.fail(n, 'expected concrete module class')
  const binding = env.unit.names.get(n.id.name)
  if (binding?.kind !== 'value') env.unit.fail(n)
  const slot = binding.id
  const derived = !!n.superClass
  if (
    n.superClass &&
    n.superClass.type !== 'Identifier' &&
    n.superClass.type !== 'MemberExpression'
  )
    env.unit.fail(n, 'expected named superclass')
  const definition: IR = [
    'class',
    slot,
    n.superClass ? lowerExpr(env, n.superClass) : ['undefined'],
    derived,
  ]
  const fields: Field[] = []
  const statics: Field[] = []
  const seen = new Set<string>()
  for (const m of n.body.body) {
    if (
      (m.type !== 'MethodDefinition' && m.type !== 'PropertyDefinition') ||
      m.computed ||
      m.key.type !== 'Identifier' ||
      m.decorators?.length
    )
      env.unit.fail(m, 'expected public class member with a static name')
    const key = m.key.name
    const label = (m.static ? 'static:' : 'instance:') + key
    if (seen.has(label) || key === '__proto__') env.unit.fail(m, 'duplicate or unsupported member')
    seen.add(label)
    if (m.type === 'PropertyDefinition') {
      if (!m.declare) (m.static ? statics : fields).push(m)
      continue
    }
    if (!('kind' in m)) env.unit.fail(m, 'expected class method')
    const fn = m.value
    const ctor = m.kind === 'constructor'
    if (
      (m.kind !== 'constructor' && m.kind !== 'method') ||
      fn.generator ||
      !fn.body ||
      (ctor && fn.async)
    )
      env.unit.fail(m, 'expected non-generator method')
    if (fn.async && env.state.noArc) env.unit.fail(m, 'Promise and async require ARC')
    const id = ++env.state.nextId
    env.state.all[id] = env.state.compile(env.unit, fn.params, fn.body.body, {
      home: { slot, derived, kind: ctor ? 'ctor' : 'method' },
      isAsync: fn.async,
    })
    definition.push([
      'member',
      ctor ? 'ctor' : m.static ? 'static_method' : 'method',
      ['str', key],
      ['named', id, callbackArity(fn.params)],
    ])
  }
  for (const list of [fields, statics]) {
    if (!list.length) continue
    const id = ++env.state.nextId
    env.state.all[id] = env.state.compile(env.unit, [], [], {
      home: { slot, derived, kind: 'fields', fields: list },
    })
    definition.push([
      'member',
      list === fields ? 'fields' : 'statics',
      ['str', ''],
      ['named', id, 0],
    ])
  }
  return [
    ['globalInit', slot, definition],
    ['initialize', slot],
  ]
}

function lowerTry(env: ScopeEnv, n: TryStatement): IR[] {
  env.state.control = true
  const body = lowerBlock(env, n.block)
  const handler = n.handler
  const caught: IR = handler
    ? env.scoped<IR>(() => {
        const param = handler.param
        if (param) env.reserve(param)
        const init: IR[] = param
          ? lowerBind(env, param, ['caught'], 'let')
          : [['discard', ['caught']]]
        return ['block', ...init, lowerBlock(env, handler.body)]
      })
    : ['none']
  return [['try', body, caught, n.finalizer ? lowerBlock(env, n.finalizer) : ['none']]]
}

function lowerSwitch(env: ScopeEnv, n: SwitchStatement): IR[] {
  env.state.control = true
  const branches: IR = ['switch', lowerExpr(env, n.discriminant)]
  for (const c of n.cases) {
    for (const s of c.consequent)
      if (s.type === 'VariableDeclaration') env.unit.fail(s, 'wrap case declarations in a block')
    branches.push([
      'case',
      c.test ? lowerExpr(env, c.test) : ['none'],
      ['block', ...lowerSequence(env, c.consequent)],
    ])
  }
  return [branches]
}

function lowerForOf(env: ScopeEnv, n: ForOfStatement): IR[] {
  return env.scoped(() => {
    const left = n.left
    if (
      n.await ||
      left.type !== 'VariableDeclaration' ||
      (left.kind !== 'const' && left.kind !== 'let')
    )
      env.unit.fail(n, 'expected for-of with let or const')
    const pattern = left.declarations[0].id
    env.reserve(pattern)
    const source = lowerExpr(env, n.right)
    const slot = env.allocSlot()
    return [
      [
        'each',
        slot,
        source,
        ['block', ...lowerBind(env, pattern, ['local', slot], left.kind), lowerBlock(env, n.body)],
      ],
    ]
  })
}

function lowerFor(env: ScopeEnv, n: ForStatement): IR[] {
  return env.scoped(() => {
    const init = !n.init
      ? []
      : n.init.type === 'VariableDeclaration'
        ? lowerSequence(env, [n.init])
        : [lowerEffect(env, n.init)]
    const loop = lowerBlock(env, n.body)
    const update: IR = ['block']
    // Each for-let iteration gets a fresh binding before the update.
    for (const ref of env.current().values()) {
      if (!ref.pending && !ref.constant && ref.state.captured && !env.state.noArc)
        update.push(['set', ref.slot, ['array', env.load(ref)]])
    }
    if (n.update) update.push(lowerEffect(env, n.update))
    return [
      ['block', ...init, ['while', n.test ? lowerExpr(env, n.test) : ['bool', true], loop, update]],
    ]
  })
}

export function lowerBlock(env: ScopeEnv, n: Stmt): IR {
  return ['block', ...lowerStatement(env, n)]
}

export function lowerStatement(env: ScopeEnv, n: Stmt): IR[] {
  switch (n.type) {
    case 'ThrowStatement':
      env.state.control = env.state.exceptions = true
      return [['throw', lowerExpr(env, n.argument)]]
    case 'TryStatement':
      return lowerTry(env, n)
    case 'BreakStatement':
    case 'ContinueStatement':
      if (n.label) env.unit.fail(n, 'labels are not supported')
      env.state.control = true
      return [[n.type === 'BreakStatement' ? 'stop' : 'next']]
    case 'DoWhileStatement':
      env.state.control = true
      return [['do', lowerExpr(env, n.test), lowerBlock(env, n.body)]]
    case 'SwitchStatement':
      return lowerSwitch(env, n)
    case 'ClassDeclaration':
      return lowerClassDeclaration(env, n)
    case 'ExportDefaultDeclaration': {
      const d = n.declaration
      if (d.type === 'Identifier' && env.unit.names.get(d.name)?.kind === 'fn') return []
      const b = env.unit.names.get('#default')
      if (b?.kind !== 'value') env.unit.fail(n)
      return [['globalInit', b.id, lowerExpr(env, d)]]
    }
    case 'EmptyStatement':
      return []
    case 'BlockStatement':
      return env.scoped(() => [['block', ...lowerSequence(env, n.body)]])
    case 'VariableDeclaration':
      if (!['const', 'let'].includes(n.kind) || n.declare)
        env.unit.fail(n, 'only const and let supported')
      return n.declarations.flatMap((d) =>
        lowerBind(
          env,
          d.id,
          d.init ? lowerExpr(env, d.init) : ['undefined'],
          n.kind === 'const' ? 'const' : 'let',
        ),
      )
    case 'ForOfStatement':
      return lowerForOf(env, n)
    case 'ExpressionStatement':
      return [lowerEffect(env, n.expression)]
    case 'ReturnStatement':
      if (env.home?.kind === 'ctor' && n.argument) env.unit.fail(n, 'constructor return value')
      return [['return', n.argument ? lowerExpr(env, n.argument) : ['undefined']]]
    case 'IfStatement': {
      const parts: IR = ['if', lowerExpr(env, n.test), lowerBlock(env, n.consequent)]
      if (n.alternate) parts.push(lowerBlock(env, n.alternate))
      return [parts]
    }
    case 'WhileStatement':
      return [['while', lowerExpr(env, n.test), lowerBlock(env, n.body)]]
    case 'ForStatement':
      return lowerFor(env, n)
    default:
      return env.unit.fail(n)
  }
}

export function lowerSequence(env: ScopeEnv, nodes: Stmt[]): IR[] {
  for (const n of nodes)
    if (n.type === 'VariableDeclaration') {
      for (const d of n.declarations) env.reserve(d.id)
    }
  return nodes.flatMap((n) => lowerStatement(env, n))
}
