import type { Class, Node, StaticBlock } from 'oxc-parser'
import { type ComputedMember, errorSubclasses, type Field, type IR } from '../midend/ir.ts'
import {
  analyzeClassShape,
  type ClassShapeInfo,
  collectModuleClassShapes,
} from './class-shape-aot.ts'
import { inlineClassGenMethods } from './inline-class-gen.ts'
import {
  type ClassCaptureCtx,
  makeClassCaptureCtx,
  scheduleClassCaptureRewrite,
  wrapClassWithCaptures,
} from './lower-class-capture.ts'
import {
  addDecoratedField,
  type DecoratorPlan,
  emitDecoratorApplyIR,
  makeDecoratorPlan,
  needsFieldsMember,
  needsStaticsMember,
  patchFieldsCompiled,
  patchStaticsCompiled,
} from './lower-class-ext.ts'
import {
  lowerComputedMethod,
  lowerMethodMember,
  privateMangle,
  registerPrivateMembers,
} from './lower-class-members.ts'
import { isMethodOverload } from './lower-class-methods.ts'
import { lowerExpr } from './lower-expr.ts'
import type { Unit } from './modules.ts'
import type { ScopeEnv } from './scope.ts'

export { privateMangle } from './lower-class-members.ts'
export { collectDeclaredMethods } from './lower-class-methods.ts'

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

function findBuiltinErrorBase(env: ScopeEnv, superClass: Node | null | undefined): string | null {
  if (!superClass) {
    return null
  }
  for (const errName of errorSubclasses) {
    if (env.builtin(superClass, errName)) {
      return errName
    }
  }
  if (env.builtin(superClass, 'Array')) {
    return 'Array'
  }
  if (env.builtin(superClass, 'Map')) {
    return 'Map'
  }
  if (env.builtin(superClass, 'Set')) {
    return 'Set'
  }
  if (env.importedCtor(superClass, 'EventEmitter')) {
    return 'EventEmitter'
  }
  if (env.importedCtor(superClass, 'AsyncResource')) {
    return 'AsyncResource'
  }
  return null
}

function lowerClassBody(
  env: ScopeEnv,
  n: Class,
  slot: number,
  derived: boolean,
  definition: IR,
  classSelfs: Map<string, number>,
  capCtx?: ClassCaptureCtx | null,
): DecoratorPlan | null {
  const privates = registerPrivateMembers(env, n, slot)
  const plan = makeDecoratorPlan(env, n)
  const inlinedGen = !derived && !plan ? inlineClassGenMethods(env, n) : null
  const pairedDecAcc = new Set<string>()

  if (plan) {
    for (const m of n.body.body) {
      if (m.type !== 'MethodDefinition' || (m.kind !== 'get' && m.kind !== 'set')) {
        continue
      }
      if (!m.decorators?.length || m.computed) {
        continue
      }
      if (m.key.type !== 'Identifier' && m.key.type !== 'PrivateIdentifier') {
        continue
      }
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
    if (m.type !== 'MethodDefinition' && m.type !== 'PropertyDefinition') {
      env.unit.fail(m, 'expected class member with a static or private name')
    }
    if (m.type === 'MethodDefinition' && isMethodOverload(m)) {
      continue
    }
    if (m.computed) {
      if (m.type === 'PropertyDefinition') {
        env.state.control = env.state.exceptions = true
        if (!m.declare) {
          if (plan && m.decorators?.length) {
            addDecoratedField(env, plan, m, '[computed]', '[computed]')
          } else {
            ;(m.static ? staticItems : fields).push(m)
          }
        }
      } else if (m.type === 'MethodDefinition') {
        const cm = lowerComputedMethod(env, m, slot, derived, privates, classSelfs, plan, capCtx)
        if (cm) {
          computedMembers.push(cm)
        }
      }
      continue
    }
    const isStrLitKey = m.key.type === 'Literal' && typeof m.key.value === 'string'
    if (m.key.type !== 'Identifier' && m.key.type !== 'PrivateIdentifier' && !isStrLitKey) {
      env.unit.fail(m, 'expected class member with a static or private name')
    }
    if (m.type === 'PropertyDefinition') {
      const isPriv = m.key.type === 'PrivateIdentifier'
      const rawName =
        m.key.type === 'Identifier' || m.key.type === 'PrivateIdentifier'
          ? m.key.name
          : String((m.key as { value?: unknown }).value ?? '')
      const key = isPriv ? privateMangle(slot, rawName) : rawName
      const scopeTag = m.static ? 'static' : 'instance'
      if (!isPriv && (rawName === '__proto__' || rawName === 'constructor')) {
        env.unit.fail(m, 'unsupported field name')
      }
      const dupKey = `${scopeTag}:val:${key}`
      if (
        seen.has(dupKey) ||
        seen.has(`${scopeTag}:get:${key}`) ||
        seen.has(`${scopeTag}:set:${key}`)
      ) {
        env.unit.fail(m, 'duplicate or unsupported member')
      }
      seen.add(dupKey)
      if (!m.declare) {
        if (plan && m.decorators?.length) {
          addDecoratedField(env, plan, m, key, rawName)
        } else {
          ;(m.static ? staticItems : fields).push(m)
        }
      }
      continue
    }
    if (m.type === 'MethodDefinition') {
      const force =
        (m.kind === 'get' || m.kind === 'set') &&
        !m.computed &&
        (m.key.type === 'Identifier' || m.key.type === 'PrivateIdentifier') &&
        pairedDecAcc.has(`${m.static ? 'static' : 'instance'}:${m.key.name}`)
      const bodyOverride =
        !m.static && m.kind === 'method' && m.key.type === 'Identifier'
          ? inlinedGen?.get(m.key.name)
          : undefined
      const mem = lowerMethodMember(
        env,
        m,
        slot,
        derived,
        privates,
        classSelfs,
        seen,
        plan,
        force,
        bodyOverride,
        capCtx,
      )
      if (mem) {
        definition.push(mem)
      }
    }
  }

  if (needsFieldsMember(fields.length, computedMembers, plan)) {
    const id = ++env.state.nextId
    const compiled = env.state.compile(env.unit, [], [], {
      outer: capCtx?.outer,
      captures: capCtx?.captures,
      sharedCaptured: capCtx?.sharedCaptured,
      home: { slot, derived, kind: 'fields', fields, privates },
      privates,
      classSelfs,
    })
    scheduleClassCaptureRewrite(env, capCtx, compiled[2])
    patchFieldsCompiled(env, compiled, computedMembers, plan)
    env.state.all[id] = compiled
    definition.push(['member', 'fields', ['str', ''], ['named', id, 0]])
  }

  if (needsStaticsMember(staticItems.length, computedMembers.length, plan)) {
    const id = ++env.state.nextId
    const compiled = env.state.compile(env.unit, [], [], {
      outer: capCtx?.outer,
      captures: capCtx?.captures,
      sharedCaptured: capCtx?.sharedCaptured,
      home: { slot, derived, kind: 'static_block', staticItems, computedMembers, privates },
      privates,
      classSelfs,
      noReturn: true,
    })
    scheduleClassCaptureRewrite(env, capCtx, compiled[2])
    patchStaticsCompiled(env, compiled, plan)
    env.state.all[id] = compiled
    definition.push(['member', 'statics', ['str', ''], ['named', id, 0]])
  }

  return plan
}

export function lowerClassDeclaration(env: ScopeEnv, n: Class): IR[] {
  if (!env.moduleScope() || !n.id || n.abstract || n.declare) {
    env.unit.fail(n, 'expected concrete module class')
  }

  const binding = env.unit.names.get(n.id.name)

  if (binding?.kind !== 'value') {
    env.unit.fail(n)
  }
  const slot = binding.id
  const known = getModuleClassShapes(env.unit)
  const shapeInfo = known.get(n.id.name) ?? analyzeClassShape(n, known)
  classShapeCache.set(n, shapeInfo)
  recordClassCapHint(slot, shapeInfo)
  const errBase = findBuiltinErrorBase(env, n.superClass)
  const derived = !!n.superClass

  if (errBase === 'EventEmitter' && env.state.noArc) {
    env.unit.fail(n, 'EventEmitter requires ARC')
  }

  if (errBase === 'AsyncResource' && env.state.noArc) {
    env.unit.fail(n, 'node:async_hooks requires ARC')
  }

  if (errBase) {
    env.state.control = env.state.exceptions = true
  }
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
  if (n.abstract || n.declare) {
    env.unit.fail(n, 'expected concrete class expression')
  }

  const slot = env.state.globals++
  const known = getModuleClassShapes(env.unit)
  const shapeInfo = analyzeClassShape(n, known)
  classShapeCache.set(n, shapeInfo)
  recordClassCapHint(slot, shapeInfo)
  const errBase = findBuiltinErrorBase(env, n.superClass)
  const derived = !!n.superClass

  if (errBase === 'EventEmitter' && env.state.noArc) {
    env.unit.fail(n, 'EventEmitter requires ARC')
  }

  if (errBase === 'AsyncResource' && env.state.noArc) {
    env.unit.fail(n, 'node:async_hooks requires ARC')
  }

  if (errBase) {
    env.state.control = env.state.exceptions = true
  }
  const named = !!n.id
  const childSelfs = new Map(env.classSelfs)

  if (n.id) {
    childSelfs.set(n.id.name, slot)
  }
  const superIr: IR = errBase
    ? ['undefined']
    : (superOverride ?? (n.superClass ? lowerExpr(env, n.superClass) : ['undefined']))
  const definition: IR = errBase
    ? ['classExprError', slot, named, ['str', errBase]]
    : ['classExpr', slot, named, superIr, derived]
  const capCtx = makeClassCaptureCtx(env)
  const plan = lowerClassBody(env, n, slot, derived, definition, childSelfs, capCtx)

  if (plan) {
    const exprDef: IR = errBase
      ? ['classError', slot, ['str', errBase], ...definition.slice(4)]
      : ['class', slot, superIr, derived, ...definition.slice(5)]
    const { preInits, applyExpr } = emitDecoratorApplyIR(env, slot, plan)
    const wrapId = ++env.state.nextId
    const [dLine, dCol] = env.unit.locOf(n.start)
    env.state.fnMeta[wrapId] = ['decoratedClassExpr', env.unit.file, dLine, dCol]
    env.state.all[wrapId] = [
      0,
      0,
      [...preInits, ['globalInit', slot, exprDef], ['return', applyExpr]],
    ]
    return ['invoke', ['named', wrapId, 0]]
  }

  const [cLine, cCol] = env.unit.locOf(n.start)
  return wrapClassWithCaptures(env, capCtx, definition, cLine, cCol)
}
