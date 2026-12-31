import type {
  ForInStatement,
  ForOfStatement,
  ForStatement,
  LabeledStatement,
  Node,
  SwitchStatement,
  TryStatement,
  VariableDeclaration,
} from 'oxc-parser'
import { type IR, needsCell } from '../midend/ir.ts'
import { lowerAssignment, lowerPatternAssign } from './lower-assign.ts'
import { lowerClassDeclaration, lowerClassExpression } from './lower-class.ts'
import { lowerExpr } from './lower-expr.ts'
import { emitNestedFnBucket, type NestedFnPlan, prepareNestedFunctions } from './lower-hoist.ts'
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
  if (kind === 'assign') return lowerPatternAssign(env, n, value, lowerExpr)
  if (n.type === 'AssignmentPattern')
    return lowerBind(env, n.left, ['lazy', 'default', value, lowerExpr(env, n.right)], kind)
  if (n.type === 'Identifier') {
    env.current().delete(n.name)
    if (env.moduleScope()) {
      const b = env.unit.names.get(n.name)
      if (b?.kind !== 'value') env.unit.fail(n)
      return [['globalInit', b.id, value]]
    }
    const ref = env.declare(n, kind === 'const')
    const decl: IR = ['init', ref.slot, value]
    env.fixups.push(() => {
      if (needsCell(ref, env.state.noArc)) decl[2] = ['array', value]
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
  if (n.type === 'SequenceExpression')
    return ['block', ...n.expressions.map((e) => lowerEffect(env, e))]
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

function isLoopNode(n: Stmt): boolean {
  let cur: Stmt = n
  while (cur.type === 'LabeledStatement') cur = cur.body
  return (
    cur.type === 'WhileStatement' ||
    cur.type === 'DoWhileStatement' ||
    cur.type === 'ForStatement' ||
    cur.type === 'ForOfStatement' ||
    cur.type === 'ForInStatement'
  )
}

function withLabels(ir: IR, ids: number[]): IR {
  return ids.length ? [...ir, ['loopLabels', ...ids]] : ir
}

function lowerLabeled(env: ScopeEnv, n: LabeledStatement): IR[] {
  const name = n.label.name
  if (env.labels.some((l) => l.name === name)) env.unit.fail(n, `duplicate label ${name}`)
  const id = env.nextLabelId++
  const isLoop = isLoopNode(n.body)
  env.state.control = true
  env.labels.push({ name, id, isLoop })
  if (isLoop) {
    env.pendingLoopLabels.push(id)
    const out = lowerStatement(env, n.body)
    env.labels.pop()
    return out
  }
  const body = lowerBlock(env, n.body)
  env.labels.pop()
  return [['labeled', id, body]]
}

function lowerForIn(env: ScopeEnv, n: ForInStatement): IR[] {
  const labelIds = env.takeLoopLabels()
  return env.scoped(() => {
    const left = n.left
    const isDecl = left.type === 'VariableDeclaration'
    if (isDecl && left.kind !== 'const' && left.kind !== 'let' && left.kind !== 'var')
      env.unit.fail(n, 'expected for-in with let, const or var')
    const pattern = isDecl ? left.declarations[0].id : left
    if (isDecl && left.kind !== 'var') env.reserve(pattern)
    const source: IR = ['builtin', 'forin_keys', lowerExpr(env, n.right)]
    const slot = env.allocSlot()
    const bindKind: 'const' | 'let' | 'assign' =
      isDecl && left.kind === 'const' ? 'const' : isDecl && left.kind === 'let' ? 'let' : 'assign'
    const bindStmts: IR[] = isDecl
      ? lowerBind(env, pattern, ['local', slot], bindKind)
      : pattern.type === 'MemberExpression'
        ? [
            [
              'write',
              lowerExpr(env, pattern.object),
              pattern.computed
                ? lowerExpr(env, pattern.property)
                : ['str', pattern.property.type === 'Identifier' ? pattern.property.name : ''],
              ['local', slot],
            ],
          ]
        : lowerBind(env, pattern, ['local', slot], 'assign')
    return [
      withLabels(
        ['each', slot, source, ['block', ...bindStmts, lowerBlock(env, n.body)]],
        labelIds,
      ),
    ]
  })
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
  const disc = lowerExpr(env, n.discriminant)
  const seenLex = new Set<string>()
  const branches: IR = ['switch', disc]
  for (const c of n.cases) {
    for (const s of c.consequent) {
      if (s.type === 'VariableDeclaration' && s.kind !== 'var') {
        for (const d of s.declarations) {
          if (d.id.type === 'Identifier') {
            if (seenLex.has(d.id.name)) env.unit.fail(s, `duplicate binding ${d.id.name}`)
            seenLex.add(d.id.name)
          }
        }
      }
    }
    const testIr: IR = c.test ? lowerExpr(env, c.test) : ['none']
    const bodyIr = env.scoped<IR>(() => ['block', ...lowerSequence(env, c.consequent)])
    branches.push(['case', testIr, bodyIr])
  }
  return [branches]
}

function lowerForOf(env: ScopeEnv, n: ForOfStatement): IR[] {
  const labelIds = env.takeLoopLabels()
  return env.scoped(() => {
    const left = n.left
    if (
      n.await ||
      left.type !== 'VariableDeclaration' ||
      (left.kind !== 'const' && left.kind !== 'let' && left.kind !== 'using')
    )
      env.unit.fail(n, 'expected for-of with let, const or using')
    const pattern = left.declarations[0].id
    env.reserve(pattern)
    const source = lowerExpr(env, n.right)
    const slot = env.allocSlot()
    if (left.kind === 'using') {
      if (pattern.type !== 'Identifier') env.unit.fail(pattern, 'using requires an identifier')
      env.state.control = env.state.exceptions = true
      const initIr = lowerBind(
        env,
        pattern,
        ['builtin', 'dispose_check', ['local', slot], ['bool', false]],
        'const',
      )
      const ref = env.lookup(pattern.name)
      const valIr: IR = ref && !ref.pending ? env.load(ref) : ['local', slot]
      return [
        withLabels(
          [
            'each',
            slot,
            source,
            ['block', ...initIr, ['tryDispose', valIr, lowerBlock(env, n.body)]],
          ],
          labelIds,
        ),
      ]
    }
    return [
      withLabels(
        [
          'each',
          slot,
          source,
          [
            'block',
            ...lowerBind(env, pattern, ['local', slot], left.kind),
            lowerBlock(env, n.body),
          ],
        ],
        labelIds,
      ),
    ]
  })
}

function lowerFor(env: ScopeEnv, n: ForStatement): IR[] {
  const labelIds = env.takeLoopLabels()
  return env.scoped(() => {
    const init = !n.init
      ? []
      : n.init.type === 'VariableDeclaration'
        ? lowerSequence(env, [n.init])
        : [lowerEffect(env, n.init)]
    const loop = lowerBlock(env, n.body)
    const update: IR = ['block']
    const updateEff = n.update ? lowerEffect(env, n.update) : null
    // Each for-let iteration gets a fresh binding before the update.
    for (const ref of env.current().values()) {
      if (!ref.pending && needsCell(ref, env.state.noArc))
        update.push(['set', ref.slot, ['array', env.load(ref)]])
    }
    if (updateEff) update.push(updateEff)
    return [
      [
        'block',
        ...init,
        withLabels(
          ['while', n.test ? lowerExpr(env, n.test) : ['bool', true], loop, update],
          labelIds,
        ),
      ],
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
    case 'LabeledStatement':
      return lowerLabeled(env, n)
    case 'BreakStatement':
    case 'ContinueStatement': {
      env.state.control = true
      const isBreak = n.type === 'BreakStatement'
      if (n.label) {
        const target = env.labels.findLast((l) => l.name === n.label?.name)
        if (!target) env.unit.fail(n, `unknown label ${n.label.name}`)
        if (!isBreak && !target.isLoop) env.unit.fail(n, 'continue target must be a loop')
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
      if (n.declare) return []
      if (!env.moduleScope() && n.id) {
        const existing = env.lookup(n.id.name)
        const clsExpr = lowerClassExpression(env, n)
        if (existing && !existing.pending) return [env.storeBinding(n.id, clsExpr)]
        return lowerBind(env, n.id, clsExpr, 'let')
      }
      return lowerClassDeclaration(env, n)
    case 'ExportDefaultDeclaration': {
      const d = n.declaration
      if (d.type === 'Identifier' && env.unit.names.get(d.name)?.kind === 'fn') return []
      const b = env.unit.names.get('#default')
      if (b?.kind !== 'value') env.unit.fail(n)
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
      if (n.declare) return []
      if (!['const', 'let', 'var'].includes(n.kind))
        env.unit.fail(n, 'only const, let and var supported')
      if (n.kind === 'var')
        return n.declarations.flatMap((d) =>
          d.init ? lowerBind(env, d.id, lowerExpr(env, d.init), 'assign') : [],
        )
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
        if (!env.home?.derived || env.home.kind !== 'ctor' || env.ready)
          env.unit.fail(n, 'unexpected super()')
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
      if (env.noReturn) env.unit.fail(n, 'return is not allowed in static block')
      return [['return', n.argument ? lowerExpr(env, n.argument) : ['undefined']]]
    case 'IfStatement': {
      const staticGuard = evalStaticTypeofGuard(env, n.test)
      if (staticGuard === true) return lowerStatement(env, n.consequent)
      if (staticGuard === false) return n.alternate ? lowerStatement(env, n.alternate) : []
      if (isFalsyTypeofChain(env, n.test))
        return [
          ['discard', lowerExpr(env, n.test)],
          ...(n.alternate ? lowerStatement(env, n.alternate) : []),
        ]
      const parts: IR = ['if', lowerExpr(env, n.test), lowerBlock(env, n.consequent)]
      if (n.alternate) parts.push(lowerBlock(env, n.alternate))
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

function lowerSyncUsing(env: ScopeEnv, decl: VariableDeclaration, idx: number, rest: Stmt[]): IR[] {
  if (decl.kind === 'await using') env.unit.fail(decl, 'await using requires an async function')
  if (idx >= decl.declarations.length) return lowerSeqItems(env, rest)
  const d = decl.declarations[idx]
  if (d.id.type !== 'Identifier' || !d.init)
    env.unit.fail(d, 'using requires an identifier with initializer')
  env.state.control = env.state.exceptions = true
  const checked: IR = ['builtin', 'dispose_check', lowerExpr(env, d.init), ['bool', false]]
  const initStmts = lowerBind(env, d.id, checked, 'const')
  const valRef = env.lookup(d.id.name)
  const b = env.unit.names.get(d.id.name)
  const valIr: IR =
    valRef && !valRef.pending
      ? env.load(valRef)
      : b?.kind === 'value'
        ? ['global', b.id]
        : env.unit.fail(d)
  const tail = lowerSyncUsing(env, decl, idx + 1, rest)
  return [...initStmts, ['tryDispose', valIr, ['block', ...tail]]]
}

function lowerSeqItems(
  env: ScopeEnv,
  nodes: Stmt[],
  plan: NestedFnPlan | null = null,
  offset = 0,
): IR[] {
  const out: IR[] = []
  for (let i = 0; i < nodes.length; i++) {
    const absIdx = offset + i
    if (plan) out.push(...emitNestedFnBucket(env, absIdx, plan, lowerBind))
    const n = nodes[i]
    if (n.type === 'TSDeclareFunction' || n.type === 'FunctionDeclaration') continue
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
      const bindKind = n.kind === 'const' ? 'const' : n.kind === 'var' ? 'assign' : 'let'
      for (const d of n.declarations) {
        if (n.kind === 'var' && !d.init) continue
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
