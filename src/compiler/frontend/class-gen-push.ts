import type {
  AssignmentPattern,
  CallExpression,
  Class,
  Expression,
  Function as FnNode,
  ForOfStatement,
  MethodDefinition,
  Node,
  Statement,
} from 'oxc-parser'
import {
  clone,
  EMIT,
  hasYield,
  matchCall,
  mkArrow,
  mkCall,
  mkConst,
  mkHasFn,
  mkIf,
  mkMem,
  mkRet,
  nid,
  PFX,
  rewriteForOf,
  rewriteStmt,
  STOP,
  unparen,
  wrapPipe,
} from './class-gen-push-rewrite.ts'
import {
  getUnitSafety,
  isId,
  isNode,
  mkBlock,
  mkExprStmt,
  mkId,
  nd,
  type Rec,
  walk,
} from './inline-class-gen-ast.ts'
import type { Unit } from './modules.ts'

export interface ClassGenPushStats {
  classes: number
  methods: number
  consumers: number
}

interface GenEntry {
  name: string
  md: MethodDefinition
  fn: FnNode
}

function safeVal(expr: Expression, subs: Set<string>): boolean {
  const u = unparen(expr)
  if (u.type === 'YieldExpression') {
    const c = u.delegate && u.argument ? matchCall(u.argument) : null
    if (!c || hasYield(c.args)) {
      return false
    }
    subs.add(c.name)
    return true
  }

  if (u.type === 'BinaryExpression') {
    return safeVal(u.left as Expression, subs) && safeVal(u.right as Expression, subs)
  }
  return !hasYield(u)
}

function analyzeGen(fn: FnNode): Set<string> | null {
  if (!fn.generator || fn.async || !fn.body) {
    return null
  }
  if (
    !fn.params.every(
      (p) =>
        p.type === 'Identifier' ||
        (p.type === 'AssignmentPattern' && (p as AssignmentPattern).left.type === 'Identifier'),
    )
  ) {
    return null
  }

  const subs = new Set<string>()
  const okY = new Set<Rec>()
  let ok = true
  const mark = (node: unknown) =>
    walk(node, (y) => {
      if (y.type === 'YieldExpression') {
        okY.add(y)
      }
      return undefined
    })

  walk(fn.body.body, (n) => {
    if (!ok) {
      return false
    }
    if (
      n.type === 'TryStatement' ||
      n.type === 'WithStatement' ||
      n.type === 'Super' ||
      n.type === 'FunctionDeclaration' ||
      n.type === 'FunctionExpression' ||
      n.type === 'ClassDeclaration' ||
      n.type === 'ClassExpression' ||
      (n.type === 'Identifier' && n.name === 'arguments') ||
      (n.type === 'CallExpression' && isId(n.callee) && n.callee.name === 'eval')
    ) {
      ok = false
      return false
    }

    if (n.type === 'ExpressionStatement' && isNode(n.expression)) {
      const e = unparen(n.expression as unknown as Expression)
      if (e.type === 'YieldExpression') {
        if (e.delegate ? !safeVal(e, subs) : Boolean(e.argument && hasYield(e.argument))) {
          ok = false
          return false
        }
        okY.add(e as unknown as Rec)
      } else if (e.type === 'AssignmentExpression' && hasYield(e.right)) {
        if (hasYield(e.left) || !safeVal(e.right, subs)) {
          ok = false
          return false
        }
        mark(e.right)
      }
    } else if (n.type === 'ReturnStatement' && isNode(n.argument)) {
      const a = unparen(n.argument as unknown as Expression)
      if (a.type === 'YieldExpression') {
        if (!a.delegate || !safeVal(a, subs)) {
          ok = false
          return false
        }
        okY.add(a as unknown as Rec)
      }
    } else if (n.type === 'VariableDeclarator' && isNode(n.init) && hasYield(n.init)) {
      if (!isId(n.id) || !safeVal(n.init as unknown as Expression, subs)) {
        ok = false
        return false
      }
      mark(n.init)
    } else if (n.type === 'YieldExpression' && !okY.has(n)) {
      ok = false
      return false
    }
    return undefined
  })
  return ok ? subs : null
}

function tryArrayFrom(call: CallExpression, push: ReadonlySet<string>): Expression | null {
  if (call.optional || call.arguments.length !== 1 || call.arguments[0]?.type === 'SpreadElement') {
    return null
  }

  const c = call.callee
  if (
    c.type !== 'MemberExpression' ||
    c.computed ||
    c.optional ||
    !isId(c.object) ||
    c.object.name !== 'Array' ||
    !isId(c.property) ||
    c.property.name !== 'from'
  ) {
    return null
  }

  const m = matchCall(call.arguments[0] as Expression, push)
  if (!m) {
    return null
  }
  const rp = nid('__jex_ar_')
  const aps = m.args.map((_, i) => nid(`__jex_aa_${i}_`))
  const aids = aps.map((p) => mkId(p, call))
  const arr = nid('__jex_out_')
  const vn = nid('__jex_v_')
  const cb = mkArrow(
    [vn],
    [mkExprStmt(mkCall(mkMem(mkId(arr, call), 'push', call), [mkId(vn, call)], call), call)],
    call,
  )

  const fast = [
    mkConst(arr, nd<Expression>('ArrayExpression', call, { elements: [] }), call),
    mkExprStmt(mkCall(mkMem(mkId(rp, call), PFX + m.name, call), [cb, ...aids], call), call),
    mkRet(mkId(arr, call), call),
  ]
  const body = [
    mkIf(mkHasFn(mkId(rp, call), PFX + m.name, call), fast, null, call),
    mkRet(
      mkCall(
        mkMem(mkId('Array', call), 'from', call),
        [mkCall(mkMem(mkId(rp, call), m.name, call), aids, call)],
        call,
      ),
      call,
    ),
  ]
  return mkCall(
    mkArrow([rp, ...aps], body, call),
    [m.recv, ...m.args.map((a) => wrapPipe(a, push))],
    call,
  )
}

function patchConsumers(
  node: unknown,
  push: ReadonlySet<string>,
  onStop: () => void,
  stats: ClassGenPushStats,
): void {
  if (Array.isArray(node)) {
    for (let i = 0; i < node.length; i++) {
      const it = node[i]
      const rw =
        isNode(it) && it.type === 'ForOfStatement'
          ? rewriteForOf(it as unknown as ForOfStatement, push, onStop, true)
          : null
      if (rw) {
        node[i] = rw
        stats.consumers++
      } else {
        patchConsumers(it, push, onStop, stats)
      }
    }
    return
  }

  if (!isNode(node)) {
    return
  }
  for (const k of Object.keys(node)) {
    if (k === 'start' || k === 'end' || k === 'loc' || k === 'type') {
      continue
    }
    const v = node[k]
    let rw: Statement | Expression | null = null
    if (isNode(v)) {
      if (v.type === 'CallExpression') {
        rw = tryArrayFrom(v as unknown as CallExpression, push)
      } else if (v.type === 'ForOfStatement') {
        rw = rewriteForOf(v as unknown as ForOfStatement, push, onStop, true)
      }
    }
    if (rw) {
      node[k] = rw
      stats.consumers++
    } else if (v && typeof v === 'object') {
      patchConsumers(v, push, onStop, stats)
    }
  }
}

export function applyClassGenPush(graph: { units: Unit[]; globals: number }): ClassGenPushStats {
  const stats: ClassGenPushStats = { classes: 0, methods: 0, consumers: 0 }

  const plan: { unit: Unit; cls: Class; methods: GenEntry[] }[] = []
  const push = new Set<string>()

  for (const unit of graph.units) {
    const safety = getUnitSafety(unit)
    walk(unit.body, (n) => {
      if (
        (n.type !== 'ClassDeclaration' && n.type !== 'ClassExpression') ||
        (n as unknown as Class).superClass ||
        (n as unknown as Class).decorators?.length ||
        !(n as unknown as Class).id?.name
      ) {
        return undefined
      }
      const cls = n as unknown as Class
      const clsName = cls.id?.name
      if (!clsName || safety.subclassed.has(clsName) || safety.mutatedProps.has('*')) {
        return undefined
      }

      const existing = new Set<string>()
      const selfMut = new Set<string>()
      walk(cls.body.body, (x) => {
        if (
          x.type === 'AssignmentExpression' &&
          isNode(x.left) &&
          x.left.type === 'MemberExpression' &&
          !x.left.computed &&
          isNode(x.left.object) &&
          x.left.object.type === 'ThisExpression' &&
          isId(x.left.property)
        ) {
          selfMut.add(x.left.property.name)
        }
        return undefined
      })

      const cands = new Map<string, { entry: GenEntry; deps: Set<string> }>()
      for (const m of cls.body.body) {
        if (
          m.type !== 'MethodDefinition' ||
          (m as MethodDefinition).computed ||
          (m as MethodDefinition).key.type !== 'Identifier'
        ) {
          continue
        }
        const md = m as MethodDefinition
        const name = (md.key as { name: string }).name
        existing.add(name)
        if (
          md.kind === 'method' &&
          !md.static &&
          md.value.generator &&
          !md.value.async &&
          md.value.body &&
          !safety.mutatedProps.has(name) &&
          !selfMut.has(name)
        ) {
          const deps = analyzeGen(md.value)
          if (deps) {
            cands.set(name, { entry: { name, md, fn: md.value }, deps })
          }
        }
      }

      for (const name of [...cands.keys()]) {
        if (existing.has(PFX + name)) {
          cands.delete(name)
        }
      }

      let changed = true
      while (changed) {
        changed = false
        for (const [name, c] of [...cands.entries()]) {
          if ([...c.deps].some((d) => !cands.has(d))) {
            cands.delete(name)
            changed = true
          }
        }
      }

      if (cands.size > 0) {
        const methods = [...cands.values()].map((c) => c.entry)
        plan.push({ unit, cls, methods })
        for (const em of methods) {
          push.add(em.name)
        }
      }
      return undefined
    })
  }

  if (plan.length === 0) {
    return stats
  }

  const stopId = graph.globals++
  const stopUnits = new Set<Unit>()
  const u0 = graph.units[0]
  if (u0) {
    stopUnits.add(u0)
    const sp = (u0.body[0] ?? { start: 0, end: 0 }) as Node
    u0.body.unshift(
      mkConst(
        STOP,
        nd<Expression>('ObjectExpression', sp, { properties: [] }),
        sp,
      ) as Unit['body'][number],
    )
  }

  for (const item of plan) {
    let need = false
    for (const em of item.methods) {
      if (!em.fn.body) {
        continue
      }
      const body = clone(em.fn.body.body).flatMap((st) =>
        rewriteStmt(st, push, () => {
          need = true
        }),
      )
      const fn = nd<FnNode>('FunctionExpression', em.fn, {
        id: null,
        generator: false,
        async: false,
        expression: false,
        params: [mkId(EMIT, em.md), ...clone(em.fn.params)],
        body: mkBlock(body, em.fn.body),
      })
      item.cls.body.body.push(
        nd<MethodDefinition>('MethodDefinition', em.md, {
          kind: 'method',
          static: false,
          computed: false,
          key: mkId(PFX + em.name, em.md),
          value: fn,
        }),
      )
      stats.methods++
    }
    if (need) {
      stopUnits.add(item.unit)
    }
    stats.classes++
  }

  for (const unit of graph.units) {
    let need = false
    patchConsumers(
      unit.body,
      push,
      () => {
        need = true
      },
      stats,
    )
    for (const f of unit.functions) {
      if (f.n.body) {
        patchConsumers(
          f.n.body,
          push,
          () => {
            need = true
          },
          stats,
        )
      }
    }
    if (need) {
      stopUnits.add(unit)
    }
  }

  for (const unit of stopUnits) {
    unit.names.set(STOP, { kind: 'value', id: stopId, mutable: false })
  }
  return stats
}
