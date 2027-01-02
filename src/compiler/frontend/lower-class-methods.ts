import type { MethodDefinition, Node } from 'oxc-parser'
import type { Unit } from './modules.ts'

export function isMethodOverload(m: MethodDefinition): boolean {
  return m.value.type === 'TSEmptyBodyFunctionExpression' || !m.value.body
}

function maybeCallableExpr(n: Node | null | undefined): boolean {
  if (!n) {
    return false
  }
  if (
    n.type === 'ParenthesizedExpression' ||
    n.type === 'TSAsExpression' ||
    n.type === 'TSSatisfiesExpression' ||
    n.type === 'TSNonNullExpression' ||
    n.type === 'TSTypeAssertion' ||
    n.type === 'TSInstantiationExpression'
  ) {
    return maybeCallableExpr(n.expression)
  }

  return ![
    'Literal',
    'TemplateLiteral',
    'UnaryExpression',
    'UpdateExpression',
    'ArrayExpression',
    'ObjectExpression',
    'NewExpression',
    'ClassExpression',
  ].includes(n.type)
}

function walkNodeForMethods(
  node: unknown,
  classMethods: Set<string>,
  objectMethods: Set<string>,
  flags: { dynamic: boolean },
) {
  if (!node || typeof node !== 'object') {
    return
  }

  if (Array.isArray(node)) {
    for (const item of node) {
      walkNodeForMethods(item, classMethods, objectMethods, flags)
    }
    return
  }

  const n = node as Node

  if (n.type === 'ClassDeclaration' || n.type === 'ClassExpression') {
    if (n.decorators?.length) {
      objectMethods.add('addInitializer')
    }
    for (const m of n.body.body) {
      if ('decorators' in m && m.decorators?.length) {
        objectMethods.add('addInitializer')
      }
      if (m.type === 'MethodDefinition') {
        if (isMethodOverload(m)) {
          continue
        }
        if (m.computed && m.kind === 'method') {
          flags.dynamic = true
        } else if (!m.computed && m.key.type === 'Identifier' && m.kind === 'method') {
          classMethods.add(m.key.name)
        }
      } else if (m.type === 'PropertyDefinition' && maybeCallableExpr(m.value)) {
        if (m.computed) {
          flags.dynamic = true
        } else if (m.key.type === 'Identifier') {
          objectMethods.add(m.key.name)
        }
      }
    }
  } else if (n.type === 'ObjectExpression') {
    for (const p of n.properties) {
      if (p.type !== 'Property' || p.kind !== 'init') {
        continue
      }
      if (p.computed) {
        if (p.method || maybeCallableExpr(p.value)) {
          flags.dynamic = true
        }
        continue
      }
      if (p.method || maybeCallableExpr(p.value)) {
        let key: unknown = null
        if (p.key.type === 'Identifier') {
          key = p.key.name
        } else if (p.key.type === 'Literal') {
          key = p.key.value
        }
        if (typeof key === 'string') {
          objectMethods.add(key)
        }
      }
    }
  } else if (
    n.type === 'AssignmentExpression' &&
    n.operator === '=' &&
    n.left.type === 'MemberExpression' &&
    maybeCallableExpr(n.right)
  ) {
    if (!n.left.computed && n.left.property.type === 'Identifier') {
      objectMethods.add(n.left.property.name)
    } else if (
      n.left.computed &&
      n.left.property.type === 'Literal' &&
      typeof n.left.property.value === 'string'
    ) {
      objectMethods.add(n.left.property.value)
    } else if (n.left.computed) {
      flags.dynamic = true
    }
  } else if (
    n.type === 'CallExpression' &&
    n.callee.type === 'MemberExpression' &&
    !n.callee.computed &&
    n.callee.property.type === 'Identifier'
  ) {
    let rawObj: Node = n.callee.object
    while (
      rawObj.type === 'ParenthesizedExpression' ||
      rawObj.type === 'TSAsExpression' ||
      rawObj.type === 'TSInstantiationExpression'
    ) {
      rawObj = rawObj.expression
    }
    const obj = rawObj.type === 'Identifier' ? rawObj.name : ''
    const prop = n.callee.property.name
    if (obj === 'Object' && prop === 'defineProperty') {
      if (n.arguments[1]?.type === 'Literal' && typeof n.arguments[1].value === 'string') {
        objectMethods.add(n.arguments[1].value)
      } else {
        flags.dynamic = true
      }
    } else if (
      (obj === 'Object' &&
        (prop === 'defineProperties' || prop === 'assign' || prop === 'setPrototypeOf')) ||
      (obj === 'Reflect' && (prop === 'set' || prop === 'defineProperty')) ||
      (obj === 'process' && (prop === 'binding' || prop === 'dlopen'))
    ) {
      flags.dynamic = true
    }
  }

  for (const val of Object.values(n)) {
    if (val && typeof val === 'object') {
      walkNodeForMethods(val, classMethods, objectMethods, flags)
    }
  }
}

const testAssertMethods = [
  'ok',
  'equal',
  'notEqual',
  'strictEqual',
  'notStrictEqual',
  'deepEqual',
  'notDeepEqual',
  'deepStrictEqual',
  'notDeepStrictEqual',
  'partialDeepStrictEqual',
  'throws',
  'doesNotThrow',
  'rejects',
  'doesNotReject',
  'match',
  'doesNotMatch',
  'fail',
  'ifError',
  'snapshot',
  'fileSnapshot',
  'plan',
]

function hasSqliteBinding(names: Unit['names']): boolean {
  for (const b of names.values()) {
    if (b.kind === 'builtin_ctor' && (b.name === 'DatabaseSync' || b.name === 'StatementSync')) {
      return true
    }
    if (b.kind === 'namespace' && b.exports.has('DatabaseSync')) {
      return true
    }
  }
  return false
}

function hasTestBinding(names: Unit['names']): boolean {
  for (const b of names.values()) {
    if (b.kind === 'builtin_fn' && b.op.startsWith('test_')) {
      return true
    }
    if (b.kind === 'namespace' && b.call?.op.startsWith('test_')) {
      return true
    }
  }
  return false
}

function hasDynamicRequireBinding(names: Unit['names']): boolean {
  for (const b of names.values()) {
    if (b.kind === 'builtin_fn' && (b.op === 'mod_createRequire' || b.op === 'process_dlopen')) {
      return true
    }
    if (b.kind === 'namespace' && (b.exports.has('createRequire') || b.exports.has('dlopen'))) {
      return true
    }
  }
  return false
}

export function collectDeclaredMethods(units: Unit[]) {
  const classMethods = new Set<string>()

  const objectMethods = new Set<string>()

  const flags = { dynamic: false }

  for (const module of units) {
    if (hasDynamicRequireBinding(module.names)) {
      flags.dynamic = true
    }
    if (hasSqliteBinding(module.names)) {
      objectMethods.add('all')
    }
    if (hasTestBinding(module.names)) {
      for (const m of testAssertMethods) {
        objectMethods.add(m)
      }
    }
    if (module.cjsExports) {
      for (const m of module.cjsExports) {
        objectMethods.add(m)
      }
    }
    for (const stmt of module.body) {
      walkNodeForMethods(stmt, classMethods, objectMethods, flags)
    }
    for (const fn of module.functions) {
      walkNodeForMethods(fn.n, classMethods, objectMethods, flags)
    }
  }

  return { classMethods, objectMethods, hasDynamicMethods: flags.dynamic }
}
