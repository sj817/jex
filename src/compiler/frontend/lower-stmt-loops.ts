import type {
  ForInStatement,
  ForOfStatement,
  ForStatement,
  LabeledStatement,
  SwitchStatement,
  TryStatement,
  VariableDeclaration,
} from 'oxc-parser'
import { type IR, needsCell } from '../midend/ir.ts'
import { tryFuseSyncGenForOf } from './inline-sync-gen-forof.ts'
import { lowerExpr } from './lower-expr.ts'
import {
  lowerBind,
  lowerBlock,
  lowerEffect,
  lowerSeqItems,
  lowerSequence,
  lowerStatement,
} from './lower-stmt.ts'
import type { Stmt } from './modules.ts'
import type { ScopeEnv } from './scope.ts'

function isLoopNode(n: Stmt): boolean {
  let cur: Stmt = n
  while (cur.type === 'LabeledStatement') {
    cur = cur.body
  }
  return (
    cur.type === 'WhileStatement' ||
    cur.type === 'DoWhileStatement' ||
    cur.type === 'ForStatement' ||
    cur.type === 'ForOfStatement' ||
    cur.type === 'ForInStatement'
  )
}

export function withLabels(ir: IR, ids: number[]): IR {
  return ids.length ? [...ir, ['loopLabels', ...ids]] : ir
}

export function lowerLabeled(env: ScopeEnv, n: LabeledStatement): IR[] {
  const name = n.label.name

  if (env.labels.some((l) => l.name === name)) {
    env.unit.fail(n, `duplicate label ${name}`)
  }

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

export function lowerForIn(env: ScopeEnv, n: ForInStatement): IR[] {
  const labelIds = env.takeLoopLabels()
  return env.scoped(() => {
    const left = n.left
    const isDecl = left.type === 'VariableDeclaration'

    if (isDecl && left.kind !== 'const' && left.kind !== 'let' && left.kind !== 'var') {
      env.unit.fail(n, 'expected for-in with let, const or var')
    }

    const pattern = isDecl ? left.declarations[0].id : left

    if (isDecl && left.kind !== 'var') {
      env.reserve(pattern)
    }

    const source: IR = ['builtin', 'forin_keys', lowerExpr(env, n.right)]
    const slot = env.allocSlot()
    let bindKind: 'const' | 'let' | 'assign' = 'assign'
    if (isDecl && left.kind === 'const') {
      bindKind = 'const'
    } else if (isDecl && left.kind === 'let') {
      bindKind = 'let'
    }
    let bindStmts: IR[]
    if (isDecl) {
      bindStmts = lowerBind(env, pattern, ['local', slot], bindKind)
    } else if (pattern.type === 'MemberExpression') {
      const keyIr: IR = pattern.computed
        ? lowerExpr(env, pattern.property)
        : ['str', pattern.property.type === 'Identifier' ? pattern.property.name : '']
      bindStmts = [['write', lowerExpr(env, pattern.object), keyIr, ['local', slot]]]
    } else {
      bindStmts = lowerBind(env, pattern, ['local', slot], 'assign')
    }

    return [
      withLabels(
        ['each', slot, source, ['block', ...bindStmts, lowerBlock(env, n.body)]],
        labelIds,
      ),
    ]
  })
}

export function lowerTry(env: ScopeEnv, n: TryStatement): IR[] {
  env.state.control = true
  const body = lowerBlock(env, n.block)
  const handler = n.handler
  const caught: IR = handler
    ? env.scoped<IR>(() => {
        const param = handler.param
        if (param) {
          env.reserve(param)
        }
        const init: IR[] = param
          ? lowerBind(env, param, ['caught'], 'let')
          : [['discard', ['caught']]]
        return ['block', ...init, lowerBlock(env, handler.body)]
      })
    : ['none']
  return [['try', body, caught, n.finalizer ? lowerBlock(env, n.finalizer) : ['none']]]
}

export function lowerSwitch(env: ScopeEnv, n: SwitchStatement): IR[] {
  env.state.control = true
  const disc = lowerExpr(env, n.discriminant)
  const seenLex = new Set<string>()
  const branches: IR = ['switch', disc]

  for (const c of n.cases) {
    for (const s of c.consequent) {
      if (s.type === 'VariableDeclaration' && s.kind !== 'var') {
        for (const d of s.declarations) {
          if (d.id.type === 'Identifier') {
            if (seenLex.has(d.id.name)) {
              env.unit.fail(s, `duplicate binding ${d.id.name}`)
            }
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

export function lowerForOf(env: ScopeEnv, n: ForOfStatement): IR[] {
  const labelIds = env.takeLoopLabels()
  return env.scoped(() => {
    const left = n.left

    if (n.await) {
      env.unit.fail(n, 'expected for-of with let, const or using')
    }

    const isDecl = left.type === 'VariableDeclaration'
    const isAssignTarget = !isDecl || left.kind === 'var'

    if (
      isDecl &&
      left.kind !== 'const' &&
      left.kind !== 'let' &&
      left.kind !== 'using' &&
      left.kind !== 'var'
    ) {
      env.unit.fail(n, 'expected for-of with let, const or using')
    }

    if (isDecl && labelIds.length === 0 && (left.kind === 'const' || left.kind === 'let')) {
      const fused = tryFuseSyncGenForOf(env, n, left)
      if (fused) {
        return fused
      }
    }

    const pattern = isDecl ? left.declarations[0].id : left
    if (!isAssignTarget) {
      env.reserve(pattern)
    }
    const source = lowerExpr(env, n.right)
    const slot = env.allocSlot()

    if (isAssignTarget) {
      const assignStmts: IR[] =
        pattern.type === 'Identifier'
          ? [env.storeBinding(pattern, ['local', slot])]
          : lowerBind(env, pattern, ['local', slot], 'assign')
      return [
        withLabels(
          ['each', slot, source, ['block', ...assignStmts, lowerBlock(env, n.body)]],
          labelIds,
        ),
      ]
    }

    if (left.kind === 'using') {
      if (pattern.type !== 'Identifier') {
        env.unit.fail(pattern, 'using requires an identifier')
      }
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
            ...lowerBind(env, pattern, ['local', slot], left.kind === 'const' ? 'const' : 'let'),
            lowerBlock(env, n.body),
          ],
        ],
        labelIds,
      ),
    ]
  })
}

export function lowerFor(env: ScopeEnv, n: ForStatement): IR[] {
  const labelIds = env.takeLoopLabels()
  return env.scoped(() => {
    let init: IR[] = []
    if (n.init) {
      init =
        n.init.type === 'VariableDeclaration'
          ? lowerSequence(env, [n.init])
          : [lowerEffect(env, n.init)]
    }
    const loop = lowerBlock(env, n.body)
    const update: IR = ['block']
    const updateEff = n.update ? lowerEffect(env, n.update) : null

    // Each for-let iteration gets a fresh binding before the update.
    for (const ref of env.current().values()) {
      if (!ref.pending && needsCell(ref, env.state.noArc)) {
        update.push(['set', ref.slot, ['array', env.load(ref)]])
      }
    }

    if (updateEff) {
      update.push(updateEff)
    }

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

export function lowerSyncUsing(
  env: ScopeEnv,
  decl: VariableDeclaration,
  idx: number,
  rest: Stmt[],
): IR[] {
  if (decl.kind === 'await using') {
    env.unit.fail(decl, 'await using requires an async function')
  }

  if (idx >= decl.declarations.length) {
    return lowerSeqItems(env, rest)
  }

  const d = decl.declarations[idx]

  if (d.id.type !== 'Identifier' || !d.init) {
    env.unit.fail(d, 'using requires an identifier with initializer')
  }

  env.state.control = env.state.exceptions = true
  const checked: IR = ['builtin', 'dispose_check', lowerExpr(env, d.init), ['bool', false]]
  const initStmts = lowerBind(env, d.id, checked, 'const')
  const valRef = env.lookup(d.id.name)
  const b = env.unit.names.get(d.id.name)
  let valIr: IR
  if (valRef && !valRef.pending) {
    valIr = env.load(valRef)
  } else if (b?.kind === 'value') {
    valIr = ['global', b.id]
  } else {
    env.unit.fail(d)
  }
  const tail = lowerSyncUsing(env, decl, idx + 1, rest)

  return [...initStmts, ['tryDispose', valIr, ['block', ...tail]]]
}
