import type { Class, MethodDefinition, Node, StaticBlock } from 'oxc-parser'
import {
  type ComputedMember,
  callbackArity,
  errorSubclasses,
  type Field,
  type IR,
  type PrivateInfo,
  type PrivateScope,
} from '../midend/ir.ts'
import {
  analyzeClassShape,
  type ClassShapeInfo,
  collectModuleClassShapes,
} from './class-shape-aot.ts'
import {
  addDecoratedField,
  addDecoratedMethod,
  type DecoratorPlan,
  emitDecoratorApplyIR,
  makeDecoratorPlan,
  needsFieldsMember,
  needsStaticsMember,
  patchFieldsCompiled,
  patchStaticsCompiled,
} from './lower-class-ext.ts'
import { lowerExpr } from './lower-expr.ts'
import type { Unit } from './modules.ts'
import type { ScopeEnv } from './scope.ts'

const classShapeCache = new WeakMap<Class, ClassShapeInfo>()
const moduleShapeCache = new WeakMap<Unit, ReadonlyMap<string, ClassShapeInfo>>()
const classCapHints = new Map<number, number>()

function getModuleClassShapes(unit: Unit): ReadonlyMap<string, ClassShapeInfo> {
  let cached = moduleShapeCache.get(unit)
  if (!cached) {
    cached = collectModuleClassShapes(unit.body)
    moduleShapeCache.set(unit, cached)
  }
  return cached
}

export function getClassShapeInfo(n: Class): ClassShapeInfo | undefined {
  return classShapeCache.get(n)
}

export function resetClassCapHints(): void {
  classCapHints.clear()
}

export function getClassCapHints(): [number, number][] {
  return [...classCapHints.entries()]
}

function recordClassCapHint(slot: number, info: ClassShapeInfo): void {
  if (info.initPropCount > 0 && info.initPropCount <= 16) {
    classCapHints.set(slot, info.initPropCount)
  }
}

export function privateMangle(slot: number, name: string): string {
  return `\x00#s${slot}:${name}`
}

function maybeCallableExpr(n: Node | null | undefined): boolean {
  if (!n) return false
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

function isMethodOverload(m: MethodDefinition): boolean {
  return m.value.type === 'TSEmptyBodyFunctionExpression' || !m.value.body
}

function walkNodeForMethods(
  node: unknown,
  classMethods: Set<string>,
  objectMethods: Set<string>,
  flags: { dynamic: boolean },
) {
  if (!node || typeof node !== 'object') return
  if (Array.isArray(node)) {
    for (const item of node) walkNodeForMethods(item, classMethods, objectMethods, flags)
    return
  }
  const n = node as Node
  if (n.type === 'ClassDeclaration' || n.type === 'ClassExpression') {
    if (n.decorators?.length) objectMethods.add('addInitializer')
    for (const m of n.body.body) {
      if ('decorators' in m && m.decorators?.length) objectMethods.add('addInitializer')
      if (m.type === 'MethodDefinition') {
        if (isMethodOverload(m)) continue
        if (m.computed && m.kind === 'method') flags.dynamic = true
        else if (!m.computed && m.key.type === 'Identifier' && m.kind === 'method')
          classMethods.add(m.key.name)
      } else if (m.type === 'PropertyDefinition' && maybeCallableExpr(m.value)) {
        if (m.computed) flags.dynamic = true
        else if (m.key.type === 'Identifier') objectMethods.add(m.key.name)
      }
    }
  } else if (n.type === 'ObjectExpression') {
    for (const p of n.properties) {
      if (p.type !== 'Property' || p.kind !== 'init') continue
      if (p.computed) {
        if (p.method || maybeCallableExpr(p.value)) flags.dynamic = true
        continue
      }
      if (p.method || maybeCallableExpr(p.value)) {
        const key =
          p.key.type === 'Identifier' ? p.key.name : p.key.type === 'Literal' ? p.key.value : null
        if (typeof key === 'string') objectMethods.add(key)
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
    )
      rawObj = rawObj.expression
    const obj = rawObj.type === 'Identifier' ? rawObj.name : ''
    const prop = n.callee.property.name
    if (obj === 'Object' && prop === 'defineProperty') {
      if (n.arguments[1]?.type === 'Literal' && typeof n.arguments[1].value === 'string')
        objectMethods.add(n.arguments[1].value)
      else flags.dynamic = true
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
    if (val && typeof val === 'object') walkNodeForMethods(val, classMethods, objectMethods, flags)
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
    if (b.kind === 'builtin_ctor' && (b.name === 'DatabaseSync' || b.name === 'StatementSync'))
      return true
    if (b.kind === 'namespace' && b.exports.has('DatabaseSync')) return true
  }
  return false
}

function hasTestBinding(names: Unit['names']): boolean {
  for (const b of names.values()) {
    if (b.kind === 'builtin_fn' && b.op.startsWith('test_')) return true
    if (b.kind === 'namespace' && b.call?.op.startsWith('test_')) return true
  }
  return false
}

export function collectDeclaredMethods(units: Unit[]) {
  const classMethods = new Set<string>()
  const objectMethods = new Set<string>()
  const flags = { dynamic: false }
  for (const module of units) {
    if (hasSqliteBinding(module.names)) objectMethods.add('all')
    if (hasTestBinding(module.names)) for (const m of testAssertMethods) objectMethods.add(m)
    if (module.cjsExports) for (const m of module.cjsExports) objectMethods.add(m)
    for (const stmt of module.body) walkNodeForMethods(stmt, classMethods, objectMethods, flags)
    for (const fn of module.functions) walkNodeForMethods(fn.n, classMethods, objectMethods, flags)
  }
  return { classMethods, objectMethods, hasDynamicMethods: flags.dynamic }
}

function registerPrivateMembers(env: ScopeEnv, n: Class, slot: number): PrivateScope | undefined {
  const members = new Map<string, PrivateInfo>()
  const seenAcc = new Set<string>()
  for (const m of n.body.body) {
    if (m.type === 'StaticBlock') continue
    if (m.type !== 'MethodDefinition' && m.type !== 'PropertyDefinition') continue
    if (m.type === 'MethodDefinition' && isMethodOverload(m)) continue
    if (m.key.type !== 'PrivateIdentifier') continue
    const name = m.key.name
    const isStatic = !!m.static
    const mangled = privateMangle(slot, name)
    if (m.type === 'PropertyDefinition') {
      if (members.has(name)) env.unit.fail(m, `duplicate private member #${name}`)
      members.set(name, { slot, isStatic, kind: 'field', mangled })
    } else if (m.type === 'MethodDefinition') {
      const mk = m.kind
      if (mk === 'get' || mk === 'set') {
        const prev = members.get(name)
        const accKey = `${mk}:${name}`
        if (seenAcc.has(accKey)) env.unit.fail(m, `duplicate private accessor #${name}`)
        if (prev && (prev.kind !== 'accessor' || prev.isStatic !== isStatic))
          env.unit.fail(m, `duplicate private member #${name}`)
        seenAcc.add(accKey)
        members.set(name, { slot, isStatic, kind: 'accessor', mangled })
      } else {
        if (members.has(name)) env.unit.fail(m, `duplicate private member #${name}`)
        members.set(name, { slot, isStatic, kind: 'method', mangled })
      }
    }
  }
  if (members.size === 0) return env.privates
  env.state.control = env.state.exceptions = true
  return { slot, members, parent: env.privates }
}

function findBuiltinErrorBase(env: ScopeEnv, superClass: Node | null | undefined): string | null {
  if (!superClass) return null
  for (const errName of errorSubclasses) {
    if (env.builtin(superClass, errName)) return errName
  }
  if (env.builtin(superClass, 'Array')) return 'Array'
  if (env.importedCtor(superClass, 'EventEmitter')) return 'EventEmitter'
  if (env.importedCtor(superClass, 'AsyncResource')) return 'AsyncResource'
  return null
}

function memberKindTag(isStatic: boolean, kind: string): string {
  if (kind === 'constructor') return 'ctor'
  if (kind === 'get') return isStatic ? 'static_getter' : 'getter'
  if (kind === 'set') return isStatic ? 'static_setter' : 'setter'
  return isStatic ? 'static_method' : 'method'
}

function lowerMethodMember(
  env: ScopeEnv,
  m: MethodDefinition,
  slot: number,
  derived: boolean,
  privates: PrivateScope | undefined,
  classSelfs: Map<string, number>,
  seen: Set<string>,
  plan: DecoratorPlan | null,
  forceProps = false,
): IR | null {
  const isPriv = m.key.type === 'PrivateIdentifier'
  const rawName =
    m.key.type === 'Identifier' || m.key.type === 'PrivateIdentifier' ? m.key.name : ''
  const key = isPriv ? privateMangle(slot, rawName) : rawName
  const scopeTag = m.static ? 'static' : 'instance'
  const fn = m.value
  const mk = m.kind
  const ctor = mk === 'constructor'
  if (isPriv && ctor) env.unit.fail(m, 'private constructor is not allowed')
  if (mk !== 'constructor' && mk !== 'method' && mk !== 'get' && mk !== 'set')
    env.unit.fail(m, 'unsupported class method kind')
  if (!fn.body || ((ctor || mk === 'get' || mk === 'set') && (fn.async || fn.generator)))
    env.unit.fail(m, 'unsupported async or generator class member')
  if (fn.async && env.state.noArc) env.unit.fail(m, 'Promise and async require ARC')
  if (fn.generator && env.state.noArc) env.unit.fail(m, 'generators require ARC')
  if (!isPriv && rawName === '__proto__') env.unit.fail(m, 'unsupported member name')
  if (mk === 'get' || mk === 'set') {
    env.state.hasAccessors = true
    env.state.control = env.state.exceptions = true
    const accDup = `${scopeTag}:${mk}:${key}`
    if (seen.has(accDup) || seen.has(`${scopeTag}:val:${key}`))
      env.unit.fail(m, 'duplicate or conflicting accessor')
    seen.add(accDup)
  } else {
    const valDup = `${scopeTag}:val:${key}`
    if (
      seen.has(valDup) ||
      seen.has(`${scopeTag}:get:${key}`) ||
      seen.has(`${scopeTag}:set:${key}`)
    )
      env.unit.fail(m, 'duplicate or unsupported member')
    seen.add(valDup)
  }
  const id = ++env.state.nextId
  env.state.fnMeta[id] = [rawName, env.unit.file, env.unit.lineOf(m.start)]
  env.state.all[id] = env.state.compile(env.unit, fn.params, fn.body.body, {
    home: { slot, derived, kind: ctor ? 'ctor' : 'method', privates },
    privates,
    classSelfs,
    hasArguments: true,
    isAsync: fn.async,
    isGenerator: fn.generator,
  })
  if (plan && (m.decorators?.length || forceProps)) {
    addDecoratedMethod(plan, m, key, rawName, id)
    return null
  }
  return [
    'member',
    memberKindTag(!!m.static, mk),
    ['str', key],
    ['named', id, callbackArity(fn.params)],
  ]
}

function lowerComputedMethod(
  env: ScopeEnv,
  m: MethodDefinition,
  slot: number,
  derived: boolean,
  privates: PrivateScope | undefined,
  classSelfs: Map<string, number>,
  plan: DecoratorPlan | null,
): ComputedMember | null {
  const mk = m.kind
  if (mk !== 'method' && mk !== 'get' && mk !== 'set')
    env.unit.fail(m, 'unsupported computed class member kind')
  const fn = m.value
  if (!fn.body || ((mk === 'get' || mk === 'set') && (fn.async || fn.generator)))
    env.unit.fail(m, 'unsupported async or generator class member')
  if (fn.async && env.state.noArc) env.unit.fail(m, 'Promise and async require ARC')
  if (fn.generator && env.state.noArc) env.unit.fail(m, 'generators require ARC')
  if (mk === 'get' || mk === 'set') env.state.hasAccessors = true
  env.state.control = env.state.exceptions = true
  const id = ++env.state.nextId
  env.state.fnMeta[id] = ['[computed]', env.unit.file, env.unit.lineOf(m.start)]
  env.state.all[id] = env.state.compile(env.unit, fn.params, fn.body.body, {
    home: { slot, derived, kind: 'method', privates },
    privates,
    classSelfs,
    hasArguments: true,
    isAsync: fn.async,
    isGenerator: fn.generator,
  })
  if (plan && m.decorators?.length) {
    addDecoratedMethod(plan, m, '[computed]', '[computed]', id)
    return null
  }
  return { kind: mk, isStatic: !!m.static, key: m.key, id, arity: callbackArity(fn.params) }
}

function lowerClassBody(
  env: ScopeEnv,
  n: Class,
  slot: number,
  derived: boolean,
  definition: IR,
  classSelfs: Map<string, number>,
): DecoratorPlan | null {
  const privates = registerPrivateMembers(env, n, slot)
  const plan = makeDecoratorPlan(env, n)
  const pairedDecAcc = new Set<string>()
  if (plan) {
    for (const m of n.body.body) {
      if (m.type !== 'MethodDefinition' || (m.kind !== 'get' && m.kind !== 'set')) continue
      if (!m.decorators?.length || m.computed) continue
      if (m.key.type !== 'Identifier' && m.key.type !== 'PrivateIdentifier') continue
      pairedDecAcc.add(`${m.static ? 'static' : 'instance'}:${m.key.name}`)
    }
  }
  const fields: Field[] = []
  const staticItems: (Field | StaticBlock)[] = []
  const computedMembers: ComputedMember[] = []
  const seen = new Set<string>()
  for (const m of n.body.body) {
    if (m.type === 'StaticBlock') {
      staticItems.push(m)
      continue
    }
    if (m.type !== 'MethodDefinition' && m.type !== 'PropertyDefinition')
      env.unit.fail(m, 'expected class member with a static or private name')
    if (m.type === 'MethodDefinition' && isMethodOverload(m)) continue
    if (m.computed) {
      if (m.type === 'PropertyDefinition') {
        env.state.control = env.state.exceptions = true
        if (!m.declare) {
          if (plan && m.decorators?.length)
            addDecoratedField(env, plan, m, '[computed]', '[computed]')
          else (m.static ? staticItems : fields).push(m)
        }
      } else if (m.type === 'MethodDefinition') {
        const cm = lowerComputedMethod(env, m, slot, derived, privates, classSelfs, plan)
        if (cm) computedMembers.push(cm)
      }
      continue
    }
    if (m.key.type !== 'Identifier' && m.key.type !== 'PrivateIdentifier')
      env.unit.fail(m, 'expected class member with a static or private name')
    if (m.type === 'PropertyDefinition') {
      const isPriv = m.key.type === 'PrivateIdentifier'
      const rawName = m.key.name
      const key = isPriv ? privateMangle(slot, rawName) : rawName
      const scopeTag = m.static ? 'static' : 'instance'
      if (!isPriv && (rawName === '__proto__' || rawName === 'constructor'))
        env.unit.fail(m, 'unsupported field name')
      const dupKey = `${scopeTag}:val:${key}`
      if (
        seen.has(dupKey) ||
        seen.has(`${scopeTag}:get:${key}`) ||
        seen.has(`${scopeTag}:set:${key}`)
      )
        env.unit.fail(m, 'duplicate or unsupported member')
      seen.add(dupKey)
      if (!m.declare) {
        if (plan && m.decorators?.length) addDecoratedField(env, plan, m, key, rawName)
        else (m.static ? staticItems : fields).push(m)
      }
      continue
    }
    if (m.type === 'MethodDefinition') {
      const force =
        (m.kind === 'get' || m.kind === 'set') &&
        !m.computed &&
        (m.key.type === 'Identifier' || m.key.type === 'PrivateIdentifier') &&
        pairedDecAcc.has(`${m.static ? 'static' : 'instance'}:${m.key.name}`)
      const mem = lowerMethodMember(env, m, slot, derived, privates, classSelfs, seen, plan, force)
      if (mem) definition.push(mem)
    }
  }
  if (needsFieldsMember(fields.length, computedMembers, plan)) {
    const id = ++env.state.nextId
    const compiled = env.state.compile(env.unit, [], [], {
      home: { slot, derived, kind: 'fields', fields, privates },
      privates,
      classSelfs,
    })
    patchFieldsCompiled(env, compiled, computedMembers, plan)
    env.state.all[id] = compiled
    definition.push(['member', 'fields', ['str', ''], ['named', id, 0]])
  }
  if (needsStaticsMember(staticItems.length, computedMembers.length, plan)) {
    const id = ++env.state.nextId
    const compiled = env.state.compile(env.unit, [], [], {
      home: { slot, derived, kind: 'static_block', staticItems, computedMembers, privates },
      privates,
      classSelfs,
      noReturn: true,
    })
    patchStaticsCompiled(env, compiled, plan)
    env.state.all[id] = compiled
    definition.push(['member', 'statics', ['str', ''], ['named', id, 0]])
  }
  return plan
}

export function lowerClassDeclaration(env: ScopeEnv, n: Class): IR[] {
  if (!env.moduleScope() || !n.id || n.abstract || n.declare)
    env.unit.fail(n, 'expected concrete module class')
  const binding = env.unit.names.get(n.id.name)
  if (binding?.kind !== 'value') env.unit.fail(n)
  const slot = binding.id
  const known = getModuleClassShapes(env.unit)
  const shapeInfo = known.get(n.id.name) ?? analyzeClassShape(n, known)
  classShapeCache.set(n, shapeInfo)
  recordClassCapHint(slot, shapeInfo)
  const errBase = findBuiltinErrorBase(env, n.superClass)
  const derived = !!n.superClass
  if (errBase === 'EventEmitter' && env.state.noArc) env.unit.fail(n, 'EventEmitter requires ARC')
  if (errBase === 'AsyncResource' && env.state.noArc)
    env.unit.fail(n, 'node:async_hooks requires ARC')
  if (errBase) env.state.control = env.state.exceptions = true
  const definition: IR = errBase
    ? ['classError', slot, ['str', errBase]]
    : ['class', slot, n.superClass ? lowerExpr(env, n.superClass) : ['undefined'], derived]
  const plan = lowerClassBody(env, n, slot, derived, definition, env.classSelfs)
  if (plan) {
    const { preInits, applyExpr } = emitDecoratorApplyIR(env, slot, plan)
    return [...preInits, ['globalInit', slot, definition], ['discard', applyExpr]]
  }
  return [
    ['globalInit', slot, definition],
    ['initialize', slot],
  ]
}

export function lowerClassExpression(env: ScopeEnv, n: Class, superOverride?: IR): IR {
  if (n.abstract || n.declare) env.unit.fail(n, 'expected concrete class expression')
  const slot = env.state.globals++
  const known = getModuleClassShapes(env.unit)
  const shapeInfo = analyzeClassShape(n, known)
  classShapeCache.set(n, shapeInfo)
  recordClassCapHint(slot, shapeInfo)
  const errBase = findBuiltinErrorBase(env, n.superClass)
  const derived = !!n.superClass
  if (errBase === 'EventEmitter' && env.state.noArc) env.unit.fail(n, 'EventEmitter requires ARC')
  if (errBase === 'AsyncResource' && env.state.noArc)
    env.unit.fail(n, 'node:async_hooks requires ARC')
  if (errBase) env.state.control = env.state.exceptions = true
  const named = !!n.id
  const childSelfs = new Map(env.classSelfs)
  if (n.id) childSelfs.set(n.id.name, slot)
  const superIr: IR = errBase
    ? ['undefined']
    : (superOverride ?? (n.superClass ? lowerExpr(env, n.superClass) : ['undefined']))
  const definition: IR = errBase
    ? ['classExprError', slot, named, ['str', errBase]]
    : ['classExpr', slot, named, superIr, derived]
  const plan = lowerClassBody(env, n, slot, derived, definition, childSelfs)
  if (plan) {
    const exprDef: IR = errBase
      ? ['classError', slot, ['str', errBase], ...definition.slice(4)]
      : ['class', slot, superIr, derived, ...definition.slice(5)]
    const { preInits, applyExpr } = emitDecoratorApplyIR(env, slot, plan)
    const wrapId = ++env.state.nextId
    env.state.fnMeta[wrapId] = ['decoratedClassExpr', env.unit.file, env.unit.lineOf(n.start)]
    env.state.all[wrapId] = [
      0,
      0,
      [...preInits, ['globalInit', slot, exprDef], ['return', applyExpr]],
    ]
    return ['invoke', ['named', wrapId, 0]]
  }
  return definition
}
