import type { Class, Decorator, MethodDefinition, Node, PropertyDefinition } from 'oxc-parser'
import { type Compiled, type ComputedMember, callbackArity, type IR } from '../midend/ir.ts'
import { lowerExpr } from './lower-expr.ts'
import type { ScopeEnv } from './scope.ts'

export type DecMemberKind = 'method' | 'getter' | 'setter' | 'field'

export type DecMemberEntry = {
  kind: DecMemberKind
  isStatic: boolean
  isPrivate: boolean
  computed: boolean
  keyNode: Node
  nameStr: string
  installKeyStr: string
  fnId: number
  fnArity: number
  decorators: Decorator[]
  initArrSlot: number
  fieldInitNode: Node | null
}

export type DecoratorPlan = {
  hasClassDec: boolean
  classDecorators: Decorator[]
  className: string
  members: DecMemberEntry[]
  classExtraSlot: number
  staticExtraSlot: number
  instExtraSlot: number
  hasInstExtra: boolean
  hasStaticExtra: boolean
}

export function isSymbolMember(node: Node, propName: string): boolean {
  if (node.type !== 'MemberExpression' || node.computed) {
    return false
  }
  if (node.object.type !== 'Identifier' || node.object.name !== 'Symbol') {
    return false
  }
  return node.property.type === 'Identifier' && node.property.name === propName
}

export function hasClassDecorators(n: Class): boolean {
  if (n.decorators && n.decorators.length > 0) {
    return true
  }
  for (const m of n.body.body) {
    if (
      (m.type === 'MethodDefinition' || m.type === 'PropertyDefinition') &&
      m.decorators &&
      m.decorators.length > 0
    ) {
      return true
    }
  }
  return false
}

export function makeDecoratorPlan(env: ScopeEnv, n: Class): DecoratorPlan | null {
  if (!hasClassDecorators(n)) {
    return null
  }

  env.state.control = true
  env.state.exceptions = true
  env.state.hasAccessors = true
  const classDecorators = n.decorators ? [...n.decorators] : []

  return {
    hasClassDec: classDecorators.length > 0,
    classDecorators,
    className: n.id ? n.id.name : '',
    members: [],
    classExtraSlot: env.state.globals++,
    staticExtraSlot: env.state.globals++,
    instExtraSlot: env.state.globals++,
    hasInstExtra: false,
    hasStaticExtra: false,
  }
}

export function addDecoratedMethod(
  plan: DecoratorPlan,
  m: MethodDefinition,
  mangled: string,
  rawName: string,
  fnId: number,
): void {
  const mk = m.kind
  const kindMap: Record<string, DecMemberKind> = { get: 'getter', set: 'setter' }
  const kind: DecMemberKind = kindMap[mk] ?? 'method'
  const isStatic = !!m.static
  const isPrivate = m.key.type === 'PrivateIdentifier'

  if (isStatic) {
    plan.hasStaticExtra = true
  } else {
    plan.hasInstExtra = true
  }

  plan.members.push({
    kind,
    isStatic,
    isPrivate,
    computed: !!m.computed,
    keyNode: m.key,
    nameStr: isPrivate ? `#${rawName}` : rawName,
    installKeyStr: isPrivate ? mangled : rawName,
    fnId,
    fnArity: callbackArity(m.value.params),
    decorators: m.decorators ? [...m.decorators] : [],
    initArrSlot: -1,
    fieldInitNode: null,
  })
}

export function addDecoratedField(
  env: ScopeEnv,
  plan: DecoratorPlan,
  m: PropertyDefinition,
  mangled: string,
  rawName: string,
): DecMemberEntry {
  const isStatic = !!m.static
  const isPrivate = m.key.type === 'PrivateIdentifier'

  if (isStatic) {
    plan.hasStaticExtra = true
  } else {
    plan.hasInstExtra = true
  }

  const entry: DecMemberEntry = {
    kind: 'field',
    isStatic,
    isPrivate,
    computed: !!m.computed,
    keyNode: m.key,
    nameStr: isPrivate ? `#${rawName}` : rawName,
    installKeyStr: isPrivate ? mangled : rawName,
    fnId: -1,
    fnArity: 0,
    decorators: m.decorators ? [...m.decorators] : [],
    initArrSlot: env.state.globals++,
    fieldInitNode: m.value ?? null,
  }
  plan.members.push(entry)

  return entry
}

function makePushInitFn(env: ScopeEnv, arrGlobalSlot: number): IR {
  const id = ++env.state.nextId
  env.state.fnMeta[id] = ['addInitializer', env.unit.file, 1, 1]
  env.state.all[id] = [
    1,
    1,
    [
      ['init', 0, ['parameter', 0]],
      ['discard', ['method', 'push', ['global', arrGlobalSlot], ['local', 0]]],
      ['return', ['undefined']],
    ],
  ]
  return ['named', id, 1]
}

function emitRunInitializers(arrGlobalSlot: number, thisExpr: IR, alloc: () => number): IR {
  const iSlot = alloc()
  const lenSlot = alloc()
  const fnSlot = alloc()

  return [
    'block',
    ['init', lenSlot, ['get', ['global', arrGlobalSlot], ['str', 'length']]],
    ['init', iSlot, ['num', 0]],
    [
      'while',
      ['<', ['local', iSlot], ['local', lenSlot]],
      [
        'block',
        ['init', fnSlot, ['get', ['global', arrGlobalSlot], ['local', iSlot]]],
        ['discard', ['method', 'call', ['local', fnSlot], thisExpr]],
        ['set', iSlot, ['+', ['local', iSlot], ['num', 1]]],
      ],
    ],
  ]
}

function emitFieldInitTransform(
  initArrSlot: number,
  valSlot: number,
  thisExpr: IR,
  alloc: () => number,
): IR {
  const iSlot = alloc()
  const lenSlot = alloc()
  const fnSlot = alloc()

  return [
    'block',
    ['init', lenSlot, ['get', ['global', initArrSlot], ['str', 'length']]],
    ['init', iSlot, ['num', 0]],
    [
      'while',
      ['<', ['local', iSlot], ['local', lenSlot]],
      [
        'block',
        ['init', fnSlot, ['get', ['global', initArrSlot], ['local', iSlot]]],
        ['set', valSlot, ['method', 'call', ['local', fnSlot], thisExpr, ['local', valSlot]]],
        ['set', iSlot, ['+', ['local', iSlot], ['num', 1]]],
      ],
    ],
  ]
}

function appendFieldAndExtraInits(
  env: ScopeEnv,
  compiled: Compiled,
  entries: DecMemberEntry[],
  extraSlot: number,
  hasExtra: boolean,
): void {
  if (compiled.length !== 3) {
    return
  }
  const code = compiled[2]
  let slots = compiled[1]
  const alloc = () => slots++
  for (const entry of entries) {
    const keyIR: IR = entry.computed ? lowerExpr(env, entry.keyNode) : ['str', entry.installKeyStr]
    const initExpr: IR = entry.fieldInitNode ? lowerExpr(env, entry.fieldInitNode) : ['undefined']
    const valSlot = alloc()
    code.push(['init', valSlot, initExpr])
    code.push(emitFieldInitTransform(entry.initArrSlot, valSlot, ['receiver'], alloc))
    code.push(['defineOwn', keyIR, ['local', valSlot]])
  }
  if (hasExtra) {
    code.push(emitRunInitializers(extraSlot, ['receiver'], alloc))
  }
  compiled[1] = slots
}

export function patchFieldsCompiled(
  env: ScopeEnv,
  compiled: Compiled,
  computedMembers: ComputedMember[],
  plan: DecoratorPlan | null,
): void {
  if (compiled.length !== 3) {
    return
  }
  const code = compiled[2]
  for (const cm of computedMembers) {
    if (!cm.isStatic && cm.kind === 'method' && isSymbolMember(cm.key, 'asyncIterator')) {
      code.push(['defineOwn', lowerExpr(env, cm.key), ['named', cm.id, cm.arity]])
    }
  }
  if (!plan) {
    return
  }
  const instFields = plan.members.filter((m) => m.kind === 'field' && !m.isStatic)
  if (instFields.length > 0 || plan.hasInstExtra) {
    appendFieldAndExtraInits(env, compiled, instFields, plan.instExtraSlot, plan.hasInstExtra)
  }
}

export function patchStaticsCompiled(
  env: ScopeEnv,
  compiled: Compiled,
  plan: DecoratorPlan | null,
): void {
  if (!plan || compiled.length !== 3) {
    return
  }
  const staticFields = plan.members.filter((m) => m.kind === 'field' && m.isStatic)
  if (staticFields.length > 0 || plan.hasStaticExtra) {
    appendFieldAndExtraInits(env, compiled, staticFields, plan.staticExtraSlot, plan.hasStaticExtra)
  }
}

export function needsFieldsMember(
  fieldsLen: number,
  computedMembers: ComputedMember[],
  plan: DecoratorPlan | null,
): boolean {
  if (fieldsLen > 0) {
    return true
  }
  if (
    computedMembers.some(
      (cm) => !cm.isStatic && cm.kind === 'method' && isSymbolMember(cm.key, 'asyncIterator'),
    )
  ) {
    return true
  }
  if (!plan) {
    return false
  }
  return plan.hasInstExtra || plan.members.some((m) => m.kind === 'field' && !m.isStatic)
}

export function needsStaticsMember(
  staticItemsLen: number,
  computedMembersLen: number,
  plan: DecoratorPlan | null,
): boolean {
  if (staticItemsLen > 0 || computedMembersLen > 0) {
    return true
  }
  if (!plan) {
    return false
  }
  return plan.hasStaticExtra || plan.members.some((m) => m.kind === 'field' && m.isStatic)
}

function buildContextIR(
  env: ScopeEnv,
  kind: string,
  nameIR: IR,
  isStatic: boolean,
  isPrivate: boolean,
  extraSlot: number,
): IR {
  return [
    'object',
    ['str', 'kind'],
    ['str', kind],
    ['str', 'name'],
    nameIR,
    ['str', 'static'],
    ['bool', isStatic],
    ['str', 'private'],
    ['bool', isPrivate],
    ['str', 'addInitializer'],
    makePushInitFn(env, extraSlot),
  ]
}

function applyMemberDecorators(
  env: ScopeEnv,
  slot: number,
  plan: DecoratorPlan,
  memberDecParamIdx: number[][],
  memberKeyParamIdx: number[],
  body: IR[],
  alloc: () => number,
): void {
  for (let mi = 0; mi < plan.members.length; mi++) {
    const m = plan.members[mi]
    const extraSlot = m.isStatic ? plan.staticExtraSlot : plan.instExtraSlot
    const nameIR: IR = m.computed ? ['local', memberKeyParamIdx[mi]] : ['str', m.nameStr]
    const installKeyIR: IR = m.computed
      ? ['local', memberKeyParamIdx[mi]]
      : ['str', m.installKeyStr]
    const ctxSlot = alloc()
    body.push([
      'init',
      ctxSlot,
      buildContextIR(env, m.kind, nameIR, m.isStatic, m.isPrivate, extraSlot),
    ])
    if (m.kind === 'field') {
      for (let di = m.decorators.length - 1; di >= 0; di--) {
        const resSlot = alloc()
        body.push([
          'init',
          resSlot,
          ['invoke', ['local', memberDecParamIdx[mi][di]], ['undefined'], ['local', ctxSlot]],
        ])
        body.push([
          'if',
          ['!==', ['local', resSlot], ['undefined']],
          ['discard', ['method', 'push', ['global', m.initArrSlot], ['local', resSlot]]],
        ])
      }
      continue
    }
    const targetSlot = alloc()
    body.push(['init', targetSlot, ['named', m.fnId, m.fnArity]])
    for (let di = m.decorators.length - 1; di >= 0; di--) {
      const resSlot = alloc()
      body.push([
        'init',
        resSlot,
        ['invoke', ['local', memberDecParamIdx[mi][di]], ['local', targetSlot], ['local', ctxSlot]],
      ])
      body.push([
        'if',
        ['!==', ['local', resSlot], ['undefined']],
        ['set', targetSlot, ['local', resSlot]],
      ])
    }
    const mkMap: Record<string, string> = { getter: 'get', setter: 'set' }
    const mk = mkMap[m.kind] ?? 'method'
    body.push([
      'discard',
      [
        'builtin',
        'class_def_computed',
        ['num', slot],
        ['bool', m.isStatic],
        ['str', mk],
        installKeyIR,
        ['local', targetSlot],
      ],
    ])
  }
}

export function emitDecoratorApplyIR(
  env: ScopeEnv,
  slot: number,
  plan: DecoratorPlan,
): { preInits: IR[]; applyExpr: IR } {
  const preInits: IR[] = [
    ['globalInit', plan.classExtraSlot, ['array']],
    ['globalInit', plan.staticExtraSlot, ['array']],
    ['globalInit', plan.instExtraSlot, ['array']],
  ]
  const decArgs: IR[] = []
  const classDecParamIdx: number[] = []

  for (const d of plan.classDecorators) {
    classDecParamIdx.push(decArgs.length)
    decArgs.push(lowerExpr(env, d.expression))
  }

  const memberDecParamIdx: number[][] = []
  const memberKeyParamIdx: number[] = []

  for (const m of plan.members) {
    const idxs: number[] = []
    for (const d of m.decorators) {
      idxs.push(decArgs.length)
      decArgs.push(lowerExpr(env, d.expression))
    }
    memberDecParamIdx.push(idxs)
    if (m.computed) {
      memberKeyParamIdx.push(decArgs.length)
      decArgs.push(lowerExpr(env, m.keyNode))
    } else {
      memberKeyParamIdx.push(-1)
    }
    if (m.kind === 'field') {
      preInits.push(['globalInit', m.initArrSlot, ['array']])
    }
  }

  let nextSlot = 0
  const alloc = () => nextSlot++
  const body: IR[] = decArgs.map((_, i) => ['init', alloc(), ['parameter', i]])
  applyMemberDecorators(env, slot, plan, memberDecParamIdx, memberKeyParamIdx, body, alloc)
  body.push(['initialize', slot])

  const clsSlot = alloc()
  body.push(['init', clsSlot, ['global', slot]])

  if (plan.hasClassDec) {
    const ctxSlot = alloc()
    body.push([
      'init',
      ctxSlot,
      buildContextIR(env, 'class', ['str', plan.className], false, false, plan.classExtraSlot),
    ])
    for (let di = plan.classDecorators.length - 1; di >= 0; di--) {
      const resSlot = alloc()
      body.push([
        'init',
        resSlot,
        ['invoke', ['local', classDecParamIdx[di]], ['local', clsSlot], ['local', ctxSlot]],
      ])
      body.push([
        'if',
        ['!==', ['local', resSlot], ['undefined']],
        ['block', ['set', clsSlot, ['local', resSlot]], ['globalSet', slot, ['local', clsSlot]]],
      ])
    }
    body.push(emitRunInitializers(plan.classExtraSlot, ['local', clsSlot], alloc))
  }

  body.push(['return', ['local', clsSlot]])

  const applyId = ++env.state.nextId
  env.state.fnMeta[applyId] = ['applyDecorators', env.unit.file, 1, 1]
  env.state.all[applyId] = [decArgs.length, nextSlot, body]

  return { preInits, applyExpr: ['invoke', ['named', applyId, decArgs.length], ...decArgs] }
}
