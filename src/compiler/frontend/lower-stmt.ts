import type { Node } from 'oxc-parser'
import { type IR, needsCell } from '../midend/ir.ts'
import { lowerAssignment, lowerPatternAssign } from './lower-assign.ts'
import { lowerClassDeclaration, lowerClassExpression } from './lower-class.ts'
import { lowerExpr } from './lower-expr.ts'
import { emitNestedFnBucket, type NestedFnPlan, prepareNestedFunctions } from './lower-hoist.ts'
import {
  lowerFor,
  lowerForIn,
  lowerForOf,
  lowerLabeled,
  lowerSwitch,
  lowerSyncUsing,
  lowerTry,
  withLabels,
} from './lower-stmt-loops.ts'
import { lowerEnumDecl, lowerNamespaceDecl } from './lower-ts.ts'
import {
  evalStaticTypeofGuard,
  isFalsyTypeofChain,
  lowerFunctionExpr,
  lowerSiblingClosures,
} from './lower-values.ts'
import type { Stmt } from './modules.ts'
import type { ScopeEnv } from './scope.ts'

export function lowerBind(
  env: ScopeEnv,
  n: Node,
  value: IR,
  kind: 'const' | 'let' | 'assign',
): IR[] {
  if (kind === 'assign') {
    return lowerPatternAssign(env, n, value, lowerExpr)
  }

  if (n.type === 'AssignmentPattern') {
    return lowerBind(env, n.left, ['lazy', 'default', value, lowerExpr(env, n.right)], kind)
  }

  if (n.type === 'Identifier') {
    env.current().delete(n.name)
    if (env.moduleScope()) {
      const b = env.unit.names.get(n.name)
      if (b?.kind !== 'value') {
        env.unit.fail(n)
      }
      return [['globalInit', b.id, value]]
    }
    const ref = env.declare(n, kind === 'const')
    const decl: IR = ['init', ref.slot, value]
    env.fixups.push(() => {
      if (needsCell(ref, env.state.noArc)) {
        decl[2] = ['array', value]
      }
    })
    return [decl]
  }

  if (n.type !== 'ArrayPattern' && n.type !== 'ObjectPattern') {
    env.unit.fail(n, 'unsupported binding')
  }

  const slot = env.allocSlot()

  const base: IR = ['local', slot]

  const code: IR[] = [['init', slot, [n.type === 'ArrayPattern' ? 'asArray' : 'asObject', value]]]

  if (n.type === 'ArrayPattern') {
    n.elements.forEach((e, i) => {
      if (!e) {
        return
      }
      if (e.type === 'RestElement') {
        code.push(...lowerBind(env, e.argument, ['method', 'slice', base, ['num', i]], kind))
      } else {
        code.push(...lowerBind(env, e, ['get', base, ['num', i]], kind))
      }
    })
  } else {
    const keys: IR[] = []
    for (const p of n.properties) {
      if (p.type === 'RestElement') {
        code.push(...lowerBind(env, p.argument, ['omit', base, ...keys], kind))
        continue
      }
      if (p.computed) {
        env.unit.fail(p, 'computed pattern key')
      }
      let rawKey: unknown = null
      if (p.key.type === 'Identifier') {
        rawKey = p.key.name
      } else if (p.key.type === 'Literal') {
        rawKey = p.key.value
      }
      const key = typeof rawKey === 'number' && Number.isFinite(rawKey) ? String(rawKey) : rawKey
      if (typeof key !== 'string' || !key.isWellFormed()) {
        env.unit.fail(p, 'expected string key')
      }
      keys.push(['str', key])
      code.push(...lowerBind(env, p.value, ['get', base, ['str', key]], kind))
    }
  }

  code.push(['set', slot, ['undefined']])

  return code
}

export function lowerEffect(env: ScopeEnv, n: Node): IR {
  if (n.type === 'ParenthesizedExpression') {
    return lowerEffect(env, n.expression)
  }

  if (n.type === 'SequenceExpression') {
    return ['block', ...n.expressions.map((e) => lowerEffect(env, e))]
  }

  if (
    n.type === 'AssignmentExpression' &&
    n.operator === '=' &&
    (n.left.type === 'ArrayPattern' || n.left.type === 'ObjectPattern')
  ) {
    return ['block', ...lowerBind(env, n.left, lowerExpr(env, n.right), 'assign')]
  }

  return n.type === 'AssignmentExpression'
    ? lowerAssignment(env, n, lowerExpr)
    : ['discard', lowerExpr(env, n)]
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
    case 'LabeledStatement':
      return lowerLabeled(env, n)
    case 'BreakStatement':
    case 'ContinueStatement': {
      env.state.control = true
      const isBreak = n.type === 'BreakStatement'
      if (n.label) {
        const target = env.labels.findLast((l) => l.name === n.label?.name)
        if (!target) {
          env.unit.fail(n, `unknown label ${n.label.name}`)
        }

        if (!isBreak && !target.isLoop) {
          env.unit.fail(n, 'continue target must be a loop')
        }
        return [[isBreak ? 'stop' : 'next', target.id]]
      }
      return [[isBreak ? 'stop' : 'next']]
    }
    case 'DoWhileStatement': {
      const labelIds = env.takeLoopLabels()
      env.state.control = true
      return [withLabels(['do', lowerExpr(env, n.test), lowerBlock(env, n.body)], labelIds)]
    }
    case 'SwitchStatement':
      return lowerSwitch(env, n)
    case 'ClassDeclaration':
      if (n.declare) {
        return []
      }
      if (!env.moduleScope() && n.id) {
        const existing = env.lookup(n.id.name)
        const clsExpr = lowerClassExpression(env, n)
        if (existing && !existing.pending) {
          return [env.storeBinding(n.id, clsExpr)]
        }
        return lowerBind(env, n.id, clsExpr, 'let')
      }
      return lowerClassDeclaration(env, n)
    case 'ExportDefaultDeclaration': {
      const d = n.declaration
      if (d.type === 'Identifier' && env.unit.names.get(d.name)?.kind === 'fn') {
        return []
      }

      const b = env.unit.names.get('#default')
      if (b?.kind !== 'value') {
        env.unit.fail(n)
      }
      return [['globalInit', b.id, lowerExpr(env, d)]]
    }
    case 'TSDeclareFunction':
    case 'TSTypeAliasDeclaration':
    case 'TSInterfaceDeclaration':
    case 'EmptyStatement':
      return []
    case 'FunctionDeclaration':
      return []
    case 'TSModuleDeclaration':
      return lowerNamespaceDecl(env, n, { lowerExpr, lowerBind, lowerStmt: lowerStatement })
    case 'TSEnumDeclaration':
      return lowerEnumDecl(env, n, lowerExpr)
    case 'BlockStatement':
      return env.scoped(() => [['block', ...lowerSequence(env, n.body)]])
    case 'VariableDeclaration':
      if (n.declare) {
        return []
      }
      if (!['const', 'let', 'var'].includes(n.kind)) {
        env.unit.fail(n, 'only const, let and var supported')
      }
      if (n.kind === 'var') {
        return n.declarations.flatMap((d) =>
          d.init ? lowerBind(env, d.id, lowerExpr(env, d.init), 'assign') : [],
        )
      }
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
    case 'ForInStatement':
      return lowerForIn(env, n)
    case 'ExpressionStatement': {
      const ex =
        n.expression.type === 'ParenthesizedExpression' ? n.expression.expression : n.expression
      if (ex.type === 'CallExpression' && ex.callee.type === 'Super') {
        if (!env.home?.derived || env.home.kind !== 'ctor' || env.ready) {
          env.unit.fail(n, 'unexpected super()')
        }
        const args = ex.arguments.map((a) => lowerExpr(env, a))
        env.ready = true
        return [
          [
            'discard',
            ['invoke', ['target', 'base', env.home.slot, ['undefined'], ['str', '']], ...args],
          ],
        ]
      }
      return [lowerEffect(env, n.expression)]
    }

    case 'ReturnStatement':
      if (env.noReturn) {
        env.unit.fail(n, 'return is not allowed in static block')
      }
      return [['return', n.argument ? lowerExpr(env, n.argument) : ['undefined']]]
    case 'IfStatement': {
      const staticGuard = evalStaticTypeofGuard(env, n.test)
      if (staticGuard === true) {
        return lowerStatement(env, n.consequent)
      }
      if (staticGuard === false) {
        return n.alternate ? lowerStatement(env, n.alternate) : []
      }
      if (isFalsyTypeofChain(env, n.test)) {
        return [
          ['discard', lowerExpr(env, n.test)],
          ...(n.alternate ? lowerStatement(env, n.alternate) : []),
        ]
      }
      const parts: IR = ['if', lowerExpr(env, n.test), lowerBlock(env, n.consequent)]
      if (n.alternate) {
        parts.push(lowerBlock(env, n.alternate))
      }
      return [parts]
    }
    case 'WhileStatement': {
      const labelIds = env.takeLoopLabels()
      return [withLabels(['while', lowerExpr(env, n.test), lowerBlock(env, n.body)], labelIds)]
    }
    case 'ForStatement':
      return lowerFor(env, n)
    default:
      return env.unit.fail(n)
  }
}

export function lowerSeqItems(
  env: ScopeEnv,
  nodes: Stmt[],
  plan: NestedFnPlan | null = null,
  offset = 0,
): IR[] {
  const out: IR[] = []

  for (let i = 0; i < nodes.length; i++) {
    const absIdx = offset + i
    if (plan) {
      out.push(...emitNestedFnBucket(env, absIdx, plan, lowerBind))
    }

    const n = nodes[i]
    if (n.type === 'TSDeclareFunction' || n.type === 'FunctionDeclaration') {
      continue
    }
    const sibGroup = plan?.siblingGroups.get(absIdx)
    if (sibGroup) {
      out.push(...lowerSiblingClosures(env, sibGroup, lowerBind))
      i += sibGroup.count - 1
      continue
    }
    if (n.type === 'VariableDeclaration' && (n.kind === 'using' || n.kind === 'await using')) {
      out.push(...lowerSyncUsing(env, n, 0, nodes.slice(i + 1)))
      break
    }
    if (
      n.type === 'VariableDeclaration' &&
      (n.kind === 'let' || n.kind === 'const' || n.kind === 'var') &&
      ((plan?.hoistedVars.size &&
        n.declarations.some(
          (d) => d.id.type === 'Identifier' && plan.hoistedVars.has(d.id.name),
        )) ||
        (plan?.selfClosures.size &&
          n.declarations.some(
            (d) => d.id.type === 'Identifier' && plan.selfClosures.has(d.id.name),
          )))
    ) {
      let bindKind: 'const' | 'let' | 'assign' = 'let'
      if (n.kind === 'const') {
        bindKind = 'const'
      } else if (n.kind === 'var') {
        bindKind = 'assign'
      }
      for (const d of n.declarations) {
        if (n.kind === 'var' && !d.init) {
          continue
        }
        let val: IR
        if (
          d.id.type === 'Identifier' &&
          plan.selfClosures.has(d.id.name) &&
          d.init &&
          (d.init.type === 'ArrowFunctionExpression' || d.init.type === 'FunctionExpression')
        ) {
          val = lowerFunctionExpr(env, d.init, false, d.id.name)
        } else {
          val = d.init ? lowerExpr(env, d.init) : ['undefined']
        }
        if (d.id.type === 'Identifier' && plan.hoistedVars.has(d.id.name)) {
          out.push(env.storeBinding(d.id, val))
        } else {
          out.push(...lowerBind(env, d.id, val, bindKind))
        }
      }
      continue
    }
    out.push(...lowerStatement(env, n))
  }

  return out
}

export function lowerSequence(env: ScopeEnv, nodes: Stmt[]): IR[] {
  const { plan, pre } = prepareNestedFunctions(env, nodes, lowerBind)
  return [...pre, ...lowerSeqItems(env, nodes, plan, 0)]
}
