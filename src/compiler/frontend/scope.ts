import type { MemberExpression, Node } from 'oxc-parser'
import {
  type ClassScope,
  type CompilerState,
  type IR,
  type Local,
  needsCell,
  type PrivateInfo,
  type PrivateScope,
  rawSlot,
  type SelfFn,
  type Slot,
} from '../midend/ir.ts'
import { type Binding, bindings, type Unit } from './modules.ts'

function unwrapTs(n: Node): Node {
  let cur = n
  while (
    cur.type === 'ParenthesizedExpression' ||
    cur.type === 'TSAsExpression' ||
    cur.type === 'TSSatisfiesExpression' ||
    cur.type === 'TSNonNullExpression' ||
    cur.type === 'TSTypeAssertion'
  ) {
    cur = cur.expression
  }
  return cur
}

export class ScopeEnv {
  unit: Unit
  state: CompilerState
  top: boolean
  outer?: (name: string) => Slot | undefined
  captures: IR[]
  home?: ClassScope
  privates?: PrivateScope
  classSelfs: Map<string, number>
  selfFns: Map<string, SelfFn>
  selfSlots: Map<string, Local>
  hasArguments: boolean
  argumentsSlot?: Local
  varDecls: Set<string>
  noReturn: boolean
  scopes: Map<string, Slot>[]
  captured: Map<string, Local>
  fixups: (() => void)[]
  replacements: Map<Node, IR>
  labels: { name: string; id: number; isLoop: boolean }[]
  pendingLoopLabels: number[]
  nextLabelId: number
  count: number
  ready: boolean

  constructor(
    state: CompilerState,
    unit: Unit,
    top = false,
    outer?: (name: string) => Slot | undefined,
    captures: IR[] = [],
    home?: ClassScope,
    privates?: PrivateScope,
    hasThis = false,
    noReturn = false,
    classSelfs?: Map<string, number>,
    selfFn?: SelfFn,
    hasArguments = false,
    selfFns?: Map<string, SelfFn>,
    sharedCaptured?: Map<string, Local>,
  ) {
    this.state = state
    this.unit = unit
    this.top = top
    this.outer = outer
    this.captures = captures
    this.home = home
    this.privates = privates ?? home?.privates
    this.classSelfs = classSelfs ?? new Map()
    this.selfFns = new Map(selfFns)
    if (selfFn) {
      this.selfFns.set(selfFn.name, selfFn)
    }
    this.selfSlots = new Map()
    this.hasArguments = hasArguments
    this.varDecls = new Set()
    this.noReturn = noReturn
    this.scopes = [new Map()]
    this.captured = sharedCaptured ?? new Map()
    this.fixups = state.fixups
    this.replacements = new Map()
    this.labels = []
    this.pendingLoopLabels = []
    this.nextLabelId = 1
    this.count = 0
    this.ready = !(home?.kind === 'ctor' && home.derived)

    if (home || hasThis) {
      this.current().set('#this', {
        slot: -1,
        constant: true,
        state: { captured: false, written: false },
      })
    }
  }

  resolvePrivate(n: Node, name: string): PrivateInfo {
    let cur = this.privates
    while (cur) {
      const found = cur.members.get(name)
      if (found) {
        return found
      }
      cur = cur.parent
    }
    return this.unit.fail(n, `unknown private member #${name}`)
  }

  current(): Map<string, Slot> {
    return this.scopes[this.scopes.length - 1]
  }

  moduleScope(): boolean {
    return this.top && this.scopes.length === 1
  }

  allocSlot(): number {
    return this.count++
  }

  takeLoopLabels(): number[] {
    return this.pendingLoopLabels.splice(0)
  }

  scoped<T>(cb: () => T): T {
    this.scopes.push(new Map())
    const result = cb()
    this.scopes.pop()
    return result
  }

  lookup(name: string, fromOuter = false): Slot | undefined {
    if (name === '#this' && !this.ready) {
      this.unit.fail(this.unit.body[0], 'this before super()')
    }

    const local = this.scopes.findLast((s) => s.has(name))?.get(name) ?? this.captured.get(name)

    if (local) {
      if (fromOuter && this.top && local.pending && this.unit.names.get(name)?.kind === 'value') {
        return undefined
      }
      return local
    }

    const sf = this.selfFns.get(name)

    if (sf) {
      let slot = this.selfSlots.get(name)
      if (!slot) {
        slot = {
          slot: this.allocSlot(),
          constant: true,
          state: { captured: false, written: false },
        }
        this.selfSlots.set(name, slot)
      }
      return slot
    }

    if (this.hasArguments && name === 'arguments') {
      if (!this.argumentsSlot) {
        this.argumentsSlot = {
          slot: this.allocSlot(),
          constant: false,
          state: { captured: false, written: false },
        }
      }
      return this.argumentsSlot
    }

    const parent = this.outer?.(name)

    if (!parent || parent.pending) {
      return parent
    }

    parent.state.captured = true
    const ref: Local = { ...parent, env: true, slot: this.captures.length }
    this.captures.push(rawSlot(parent))
    this.captured.set(name, ref)

    return ref
  }

  // All lexical references share a state record, including transitive
  // captures. Decide which bindings need a cell after the whole scope is known.
  load(ref: Local): IR {
    const op = rawSlot(ref)
    this.fixups.push(() => {
      if (needsCell(ref, this.state.noArc)) {
        op.splice(0, 2, 'get', rawSlot(ref), ['num', 0])
      }
    })
    return op
  }

  builtin(n: Node, name: string): boolean {
    const cur = unwrapTs(n)

    if (cur.type === 'Identifier') {
      if (this.lookup(cur.name)) {
        return false
      }
      const b = this.unit.names.get(cur.name)
      if (b?.kind === 'builtin_ctor') {
        return b.name === name
      }
      return cur.name === name && !b
    }

    if (cur.type === 'MemberExpression') {
      if (
        !cur.computed &&
        cur.property.type === 'Identifier' &&
        cur.property.name === name &&
        (this.builtin(cur.object, 'globalThis') || this.builtin(cur.object, 'global'))
      ) {
        return true
      }
      const b = this.namespace(cur)
      return b?.kind === 'builtin_ctor' && b.name === name
    }

    return false
  }

  importedCtor(n: Node, name: string): boolean {
    const cur = unwrapTs(n)
    if (cur.type === 'Identifier') {
      if (this.lookup(cur.name)) {
        return false
      }
      const b = this.unit.names.get(cur.name)
      return b?.kind === 'builtin_ctor' && b.name === name
    }
    if (cur.type === 'MemberExpression') {
      const b = this.namespace(cur)
      return b?.kind === 'builtin_ctor' && b.name === name
    }
    return false
  }

  declare(n: Node, constant: boolean): Local {
    if (n.type !== 'Identifier' || ('decorators' in n && n.decorators?.length)) {
      this.unit.fail(n, 'expected a plain identifier')
    }

    if (this.current().has(n.name)) {
      this.unit.fail(n, `duplicate binding ${n.name}`)
    }

    const slot = this.allocSlot()
    const ref: Local = { slot, constant, state: { captured: false, written: false } }
    this.current().set(n.name, ref)
    this.fixups.push(() => {
      if (this.state.noArc && ref.state.captured && ref.state.written) {
        this.unit.fail(n, 'shared mutable capture requires ARC')
      }
    })

    return ref
  }

  reserve(pattern: Node) {
    for (const { name } of bindings(pattern)) {
      if (this.current().has(name)) {
        this.unit.fail(pattern, `duplicate binding ${name}`)
      }
      this.current().set(name, { pending: true })
    }
  }

  namespace(n: MemberExpression): Binding | undefined {
    const obj = unwrapTs(n.object)
    const ns =
      obj.type === 'Identifier'
        ? this.lookup(obj.name)
          ? undefined
          : this.unit.names.get(obj.name)
        : obj.type === 'MemberExpression'
          ? this.namespace(obj)
          : undefined
    const exports =
      ns?.kind === 'namespace' ? ns.exports : ns?.kind === 'builtin_ctor' ? ns.exports : undefined
    if (!exports) {
      return
    }
    if (n.computed && n.property.type !== 'Literal') {
      return
    }

    const key =
      !n.computed && n.property.type === 'Identifier'
        ? n.property.name
        : n.computed && n.property.type === 'Literal'
          ? n.property.value
          : null

    if (typeof key !== 'string') {
      this.unit.fail(n, 'expected static namespace key')
    }

    const b = exports.get(key)
    if (b) {
      return b
    }
    if (
      obj !== n.object ||
      key === 'hasOwnProperty' ||
      ((ns?.kind === 'builtin_ctor' || ns?.kind === 'namespace') &&
        (key === 'call' || key === 'apply' || key === 'bind' || key === 'prototype'))
    ) {
      return
    }

    this.unit.fail(n, `missing or ambiguous export ${key}`)
  }

  storeBinding(target: Extract<Node, { type: 'Identifier' }>, value: IR): IR {
    const ref = this.lookup(target.name)
    const b = this.unit.names.get(target.name)

    if (!ref && b?.kind === 'value' && b.mutable && this.unit.own.has(target.name)) {
      return ['globalSet', b.id, value]
    }

    if (!ref || ref.pending || ref.constant) {
      this.unit.fail(target, 'expected a mutable local')
    }

    ref.state.written = true
    const store: IR = ['set', ref.slot, value]
    this.fixups.push(() => {
      if (needsCell(ref, this.state.noArc)) {
        store.splice(0, 3, 'write', rawSlot(ref), ['num', 0], value)
      }
    })

    return store
  }

  stepVariable(target: Extract<Node, { type: 'Identifier' }>, inc: boolean, prefix: boolean): IR {
    const ref = this.lookup(target.name)
    const b = this.unit.names.get(target.name)
    const globalSlot =
      b?.kind === 'value' && b.mutable && this.unit.own.has(target.name) ? b.id : undefined

    if (ref?.pending || ref?.constant || (!ref && globalSlot === undefined)) {
      this.unit.fail(target, 'expected a mutable local')
    }

    if (!ref) {
      if (globalSlot === undefined) {
        this.unit.fail(target)
      }
      return ['stepGlobal', globalSlot, inc, prefix]
    }

    ref.state.written = true
    const step: IR = ['stepLocal', ref.slot, inc, prefix]
    this.fixups.push(() => {
      if (needsCell(ref, this.state.noArc)) {
        step.splice(0, 2, 'stepCell', rawSlot(ref))
      }
    })

    return step
  }

  runFixups() {
    for (const finish of this.fixups) {
      finish()
    }
  }
}
