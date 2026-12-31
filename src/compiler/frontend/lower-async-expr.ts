import type { Node } from 'oxc-parser'
import { errorSubclasses, type GenKind, type IR } from '../midend/ir.ts'
import {
  lowerAsyncAssign,
  lowerAsyncChain,
  lowerAsyncConditional,
  lowerAsyncEffect,
  lowerAsyncLogical,
  lowerAsyncNew,
  lowerAsyncObject,
} from './lower-async-assign.ts'
import {
  type AsyncCallOps,
  lowerAsyncBinary,
  lowerAsyncCall,
  lowerAsyncUnary,
} from './lower-async-calls.ts'
import { lowerTaggedTemplate } from './lower-builtin.ts'
import { lowerClassExpression } from './lower-class.ts'
import { lowerExpr } from './lower-expr.ts'
import { lowerYieldExpr, nodeHasSuspend } from './lower-gen.ts'
import type { ScopeEnv } from './scope.ts'

export { lowerAsyncAssign, lowerAsyncEffect } from './lower-async-assign.ts'

export type AsyncState = [number, number, IR[]]
export type HandlerFrame = { pc: number; errSlot: number }

export type FinFrame = {
  startPc: number
  kindSlot: number
  valSlot: number
  depth: number
  jumps: Map<number, number>
}

export type LoopFrame = {
  breakPc: number
  continuePc: number | null
  depth: number
  iterSlot?: number
  labels?: string[]
}

export class AsyncCtx {
  env: ScopeEnv
  genKind: GenKind
  onReturn: (value: IR) => void
  states: AsyncState[] = []
  cur = 0
  handlers: HandlerFrame[] = []
  fins: FinFrame[] = []
  loops: LoopFrame[] = []
  temps: number[] = []
  pendingLabels: string[] = []
  activeLabels: { name: string; isLoop: boolean }[] = []

  constructor(env: ScopeEnv, genKind: GenKind = 'async', onReturn: (value: IR) => void = () => {}) {
    this.env = env
    this.genKind = genKind
    this.onReturn = onReturn
    this.cur = this.newState()
  }

  newState(): number {
    const h = this.handlers.at(-1)
    const id = this.states.length
    this.states.push([h ? h.pc : -1, h ? h.errSlot : -1, []])
    return id
  }

  switchTo(id: number) {
    this.cur = id
  }

  emit(stmt: IR) {
    this.states[this.cur][2].push(stmt)
  }

  isTerminated(): boolean {
    const last = this.states[this.cur][2].at(-1)?.[0]
    return (
      last === 'asyncGoto' ||
      last === 'asyncBranch' ||
      last === 'asyncAwait' ||
      last === 'asyncReturn' ||
      last === 'asyncThrow' ||
      last === 'asyncIterNext' ||
      last === 'asyncFinDispatch' ||
      last === 'genYield' ||
      last === 'genDelStep' ||
      last === 'asyncForAwaitNext' ||
      last === 'asyncForAwaitStep'
    )
  }

  allocTemp(): number {
    const slot = this.env.allocSlot()
    this.temps.push(slot)
    return slot
  }

  clearTemps(since = 0) {
    const list = this.temps.splice(since)
    if (list.length) {
      this.emit(['asyncClear', ...list])
    }
  }

  emitBranch(cond: IR, truePc: number, falsePc: number, since = 0) {
    const list = this.temps.splice(since)
    this.emit(['asyncBranch', cond, truePc, falsePc, ...list])
  }
}

export function containsAwait(node: Node | null | undefined): boolean {
  return nodeHasSuspend(node)
}

export function spill(ctx: AsyncCtx, expr: IR): IR {
  const slot = ctx.allocTemp()
  ctx.emit(['set', slot, expr])
  return ['local', slot]
}

export function lowerArgList(ctx: AsyncCtx, nodes: (Node | null)[]): IR[] {
  const hasAfter = nodes.map((_, i) => nodes.slice(i + 1).some((x) => containsAwait(x)))
  const out: IR[] = []
  for (const [i, arg] of nodes.entries()) {
    if (!arg) {
      out.push(['undefined'])
    } else if (arg.type === 'SpreadElement') {
      const inner = lowerAsyncExpr(ctx, arg.argument)
      out.push(['spread', hasAfter[i] ? spill(ctx, inner) : inner])
    } else {
      const val = lowerAsyncExpr(ctx, arg)
      out.push(hasAfter[i] ? spill(ctx, val) : val)
    }
  }
  return out
}

const callOps: AsyncCallOps = { containsAwait, spill, lowerArgList, lowerAsyncExpr }

export function lowerAsyncExpr(ctx: AsyncCtx, n: Node | null): IR {
  if (!n) {
    throw Error('missing expression')
  }

  const rep = ctx.env.replacements.get(n)
  if (rep) {
    return rep
  }
  if (!containsAwait(n)) {
    return lowerExpr(ctx.env, n)
  }

  switch (n.type) {
    case 'ImportExpression': {
      const rawSrc = lowerAsyncExpr(ctx, n.source)
      const srcIr = n.options && containsAwait(n.options) ? spill(ctx, rawSrc) : rawSrc
      const optIr: IR = n.options ? lowerAsyncExpr(ctx, n.options) : ['undefined']
      return ['builtin', 'mod_dynamic_import', srcIr, optIr]
    }
    case 'AwaitExpression': {
      if (ctx.genKind === 'gen') {
        ctx.env.unit.fail(n, 'await requires an async function')
      }
      const val = lowerAsyncExpr(ctx, n.argument)
      const dst = ctx.allocTemp()
      const resumePc = ctx.newState()
      ctx.emit(['asyncAwait', val, resumePc])
      ctx.switchTo(resumePc)
      ctx.emit(['asyncResume', dst])
      return ['local', dst]
    }
    case 'YieldExpression':
      return lowerYieldExpr(ctx, n, (c, v) => c.onReturn(v))
    case 'TSAsExpression':
    case 'TSSatisfiesExpression':
    case 'TSNonNullExpression':
    case 'TSTypeAssertion':
    case 'TSInstantiationExpression':
    case 'ParenthesizedExpression':
      return lowerAsyncExpr(ctx, n.expression)
    case 'UnaryExpression':
      return lowerAsyncUnary(ctx, n, callOps)
    case 'BinaryExpression':
      return lowerAsyncBinary(ctx, n, callOps)
    case 'LogicalExpression':
      return lowerAsyncLogical(ctx, n)
    case 'ConditionalExpression':
      return lowerAsyncConditional(ctx, n)
    case 'ChainExpression':
      return lowerAsyncChain(ctx, n.expression)
    case 'CallExpression':
      return lowerAsyncCall(ctx, n, callOps)
    case 'AssignmentExpression':
      return lowerAsyncAssign(ctx, n)
    case 'SequenceExpression': {
      if (!n.expressions.length) {
        return ['undefined']
      }
      for (const sub of n.expressions.slice(0, -1)) {
        lowerAsyncEffect(ctx, sub)
      }
      return lowerAsyncExpr(ctx, n.expressions[n.expressions.length - 1])
    }
    case 'NewExpression':
      return lowerAsyncNew(ctx, n)
    case 'MemberExpression': {
      if (!n.computed && n.property.type === 'PrivateIdentifier') {
        const info = ctx.env.resolvePrivate(n.property, n.property.name)
        return [
          'getPriv',
          info.slot,
          info.isStatic,
          lowerAsyncExpr(ctx, n.object),
          ['str', info.mangled],
        ]
      }
      const rawObj = lowerAsyncExpr(ctx, n.object)
      const obj = n.computed && containsAwait(n.property) ? spill(ctx, rawObj) : rawObj
      const prop: IR = n.computed ? lowerAsyncExpr(ctx, n.property) : ['str', n.property.name]
      return ['get', obj, prop]
    }
    case 'ArrayExpression':
      return ['array', ...lowerArgList(ctx, n.elements)]
    case 'ObjectExpression':
      return lowerAsyncObject(ctx, n)
    case 'ClassExpression': {
      const isErrBase =
        n.superClass &&
        (errorSubclasses.some((en) => ctx.env.builtin(n.superClass as Node, en)) ||
          ctx.env.builtin(n.superClass, 'Array') ||
          ctx.env.importedCtor(n.superClass, 'EventEmitter') ||
          ctx.env.importedCtor(n.superClass, 'AsyncResource'))
      return lowerClassExpression(
        ctx.env,
        n,
        n.superClass && !isErrBase ? lowerAsyncExpr(ctx, n.superClass) : undefined,
      )
    }
    case 'TaggedTemplateExpression': {
      const hasAfter = n.quasi.expressions.some((e) => containsAwait(e))
      return lowerTaggedTemplate(
        ctx.env,
        n,
        (t) => {
          const v = lowerAsyncExpr(ctx, t)
          return hasAfter ? spill(ctx, v) : v
        },
        () => lowerArgList(ctx, n.quasi.expressions),
      )
    }
    case 'TemplateLiteral': {
      const exprs = lowerArgList(ctx, n.expressions)
      let result: IR = ['str', '']
      for (const [i, q] of n.quasis.entries()) {
        if (!q.value.cooked?.isWellFormed()) {
          ctx.env.unit.fail(q, 'invalid template literal')
        }
        if (i) {
          result = ['+', result, exprs[i - 1]]
        }
        if (q.value.cooked) {
          result = ['+', result, ['str', q.value.cooked]]
        }
      }
      return result
    }
    default:
      return ctx.env.unit.fail(n)
  }
}

export function emitReturn(ctx: AsyncCtx, value: IR, clearActiveFin?: FinFrame) {
  const fin = ctx.fins.at(-1)
  if (fin) {
    ctx.emit(['set', fin.valSlot, value])
    ctx.emit(['set', fin.kindSlot, ['num', 1]])
    if (clearActiveFin) {
      ctx.emit(['asyncClear', clearActiveFin.kindSlot, clearActiveFin.valSlot])
    }
    ctx.emit(['asyncGoto', fin.startPc])
    return
  }
  if (clearActiveFin) {
    ctx.emit(['asyncClear', clearActiveFin.kindSlot, clearActiveFin.valSlot])
  }
  ctx.emit(['asyncReturn', value])
}

export function emitJump(
  ctx: AsyncCtx,
  targetPc: number,
  targetDepth: number,
  clearSlots: number[] = [],
) {
  if (clearSlots.length) {
    ctx.emit(['asyncClear', ...clearSlots])
  }
  const fin = ctx.fins.at(-1)
  if (fin && fin.depth > targetDepth) {
    let code = fin.jumps.get(targetPc)
    if (code === undefined) {
      code = 3 + fin.jumps.size
      fin.jumps.set(targetPc, code)
    }
    ctx.emit(['set', fin.kindSlot, ['num', code]])
    ctx.emit(['asyncGoto', fin.startPc])
    return
  }
  ctx.emit(['asyncGoto', targetPc])
}
