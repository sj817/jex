import type { Class, MethodDefinition } from 'oxc-parser'
import {
  type ComputedMember,
  callbackArity,
  type IR,
  type PrivateInfo,
  type PrivateScope,
} from '../midend/ir.ts'
import { type ClassCaptureCtx, scheduleClassCaptureRewrite } from './lower-class-capture.ts'
import { addDecoratedMethod, type DecoratorPlan } from './lower-class-ext.ts'
import { isMethodOverload } from './lower-class-methods.ts'
import type { ScopeEnv } from './scope.ts'

export function privateMangle(slot: number, name: string): string {
  return `\x00#s${slot}:${name}`
}

export function registerPrivateMembers(
  env: ScopeEnv,
  n: Class,
  slot: number,
): PrivateScope | undefined {
  const members = new Map<string, PrivateInfo>()
  const seenAcc = new Set<string>()

  for (const m of n.body.body) {
    if (m.type === 'StaticBlock') {
      continue
    }
    if (m.type !== 'MethodDefinition' && m.type !== 'PropertyDefinition') {
      continue
    }
    if (m.type === 'MethodDefinition' && isMethodOverload(m)) {
      continue
    }
    if (m.key.type !== 'PrivateIdentifier') {
      continue
    }
    const name = m.key.name
    const isStatic = !!m.static
    const mangled = privateMangle(slot, name)
    if (m.type === 'PropertyDefinition') {
      if (members.has(name)) {
        env.unit.fail(m, `duplicate private member #${name}`)
      }
      members.set(name, { slot, isStatic, kind: 'field', mangled })
    } else if (m.type === 'MethodDefinition') {
      const mk = m.kind
      if (mk === 'get' || mk === 'set') {
        const prev = members.get(name)
        const accKey = `${mk}:${name}`
        if (seenAcc.has(accKey)) {
          env.unit.fail(m, `duplicate private accessor #${name}`)
        }
        if (prev && (prev.kind !== 'accessor' || prev.isStatic !== isStatic)) {
          env.unit.fail(m, `duplicate private member #${name}`)
        }
        seenAcc.add(accKey)
        members.set(name, { slot, isStatic, kind: 'accessor', mangled })
      } else {
        if (members.has(name)) {
          env.unit.fail(m, `duplicate private member #${name}`)
        }
        members.set(name, { slot, isStatic, kind: 'method', mangled })
      }
    }
  }

  if (members.size === 0) {
    return env.privates
  }

  env.state.control = env.state.exceptions = true

  return { slot, members, parent: env.privates }
}

export function memberKindTag(isStatic: boolean, kind: string): string {
  if (kind === 'constructor') {
    return 'ctor'
  }
  if (kind === 'get') {
    return isStatic ? 'static_getter' : 'getter'
  }
  if (kind === 'set') {
    return isStatic ? 'static_setter' : 'setter'
  }
  return isStatic ? 'static_method' : 'method'
}

export function lowerMethodMember(
  env: ScopeEnv,
  m: MethodDefinition,
  slot: number,
  derived: boolean,
  privates: PrivateScope | undefined,
  classSelfs: Map<string, number>,
  seen: Set<string>,
  plan: DecoratorPlan | null,
  forceProps = false,
  bodyOverride?: MethodDefinition['value']['body'] extends infer B
    ? B extends { body: infer S }
      ? S
      : never
    : never,
  capCtx?: ClassCaptureCtx | null,
): IR | null {
  const isPriv = m.key.type === 'PrivateIdentifier'
  let rawName = ''
  if (m.key.type === 'Identifier' || m.key.type === 'PrivateIdentifier') {
    rawName = m.key.name
  } else if (m.key.type === 'Literal' && typeof m.key.value === 'string') {
    rawName = m.key.value
  }
  const key = isPriv ? privateMangle(slot, rawName) : rawName
  const scopeTag = m.static ? 'static' : 'instance'
  const fn = m.value
  const mk = m.kind
  const ctor = mk === 'constructor'

  if (isPriv && ctor) {
    env.unit.fail(m, 'private constructor is not allowed')
  }

  if (mk !== 'constructor' && mk !== 'method' && mk !== 'get' && mk !== 'set') {
    env.unit.fail(m, 'unsupported class method kind')
  }

  if (!fn.body || ((ctor || mk === 'get' || mk === 'set') && (fn.async || fn.generator))) {
    env.unit.fail(m, 'unsupported async or generator class member')
  }

  if (fn.async && env.state.noArc) {
    env.unit.fail(m, 'Promise and async require ARC')
  }

  if (fn.generator && env.state.noArc) {
    env.unit.fail(m, 'generators require ARC')
  }

  if (!isPriv && rawName === '__proto__') {
    env.unit.fail(m, 'unsupported member name')
  }

  if (mk === 'get' || mk === 'set') {
    env.state.hasAccessors = true
    env.state.control = env.state.exceptions = true
    const accDup = `${scopeTag}:${mk}:${key}`
    if (seen.has(accDup) || seen.has(`${scopeTag}:val:${key}`)) {
      env.unit.fail(m, 'duplicate or conflicting accessor')
    }
    seen.add(accDup)
  } else {
    const valDup = `${scopeTag}:val:${key}`
    if (
      seen.has(valDup) ||
      seen.has(`${scopeTag}:get:${key}`) ||
      seen.has(`${scopeTag}:set:${key}`)
    ) {
      env.unit.fail(m, 'duplicate or unsupported member')
    }
    seen.add(valDup)
  }

  const id = ++env.state.nextId
  const [mLine, mCol] = env.unit.locOf(m.start)
  env.state.fnMeta[id] = [rawName, env.unit.file, mLine, mCol]
  const compiled = env.state.compile(env.unit, fn.params, bodyOverride ?? fn.body.body, {
    outer: capCtx?.outer,
    captures: capCtx?.captures,
    sharedCaptured: capCtx?.sharedCaptured,
    home: { slot, derived, kind: ctor ? 'ctor' : 'method', privates },
    privates,
    classSelfs,
    hasArguments: true,
    isAsync: fn.async,
    isGenerator: fn.generator,
  })
  scheduleClassCaptureRewrite(env, capCtx, compiled[2])
  env.state.all[id] = compiled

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

export function lowerComputedMethod(
  env: ScopeEnv,
  m: MethodDefinition,
  slot: number,
  derived: boolean,
  privates: PrivateScope | undefined,
  classSelfs: Map<string, number>,
  plan: DecoratorPlan | null,
  capCtx?: ClassCaptureCtx | null,
): ComputedMember | null {
  const mk = m.kind

  if (mk !== 'method' && mk !== 'get' && mk !== 'set') {
    env.unit.fail(m, 'unsupported computed class member kind')
  }

  const fn = m.value

  if (!fn.body || ((mk === 'get' || mk === 'set') && (fn.async || fn.generator))) {
    env.unit.fail(m, 'unsupported async or generator class member')
  }

  if (fn.async && env.state.noArc) {
    env.unit.fail(m, 'Promise and async require ARC')
  }

  if (fn.generator && env.state.noArc) {
    env.unit.fail(m, 'generators require ARC')
  }

  if (mk === 'get' || mk === 'set') {
    env.state.hasAccessors = true
  }

  env.state.control = env.state.exceptions = true
  const id = ++env.state.nextId
  const [cmLine, cmCol] = env.unit.locOf(m.start)
  env.state.fnMeta[id] = ['[computed]', env.unit.file, cmLine, cmCol]
  const compiled = env.state.compile(env.unit, fn.params, fn.body.body, {
    outer: capCtx?.outer,
    captures: capCtx?.captures,
    sharedCaptured: capCtx?.sharedCaptured,
    home: { slot, derived, kind: 'method', privates },
    privates,
    classSelfs,
    hasArguments: true,
    isAsync: fn.async,
    isGenerator: fn.generator,
  })
  scheduleClassCaptureRewrite(env, capCtx, compiled[2])
  env.state.all[id] = compiled

  if (plan && m.decorators?.length) {
    addDecoratedMethod(plan, m, '[computed]', '[computed]', id)
    return null
  }

  return { kind: mk, isStatic: !!m.static, key: m.key, id, arity: callbackArity(fn.params) }
}
