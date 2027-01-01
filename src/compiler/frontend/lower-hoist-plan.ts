import type { Node, Function as OxcFunction, VariableDeclaration } from 'oxc-parser'

import type { Stmt } from './modules.ts'

export function walkRefs(node: unknown, refs: Set<string>, assigned: Set<string>) {
  if (!node || typeof node !== 'object') {
    return
  }

  if (Array.isArray(node)) {
    for (const item of node) {
      walkRefs(item, refs, assigned)
    }
    return
  }

  const n = node as Node

  if (n.type === 'Identifier') {
    refs.add(n.name)
    return
  }

  if (n.type === 'MemberExpression') {
    walkRefs(n.object, refs, assigned)
    if (n.computed) {
      walkRefs(n.property, refs, assigned)
    }
    return
  }

  if (n.type === 'Property') {
    if (n.computed) {
      walkRefs(n.key, refs, assigned)
    }
    walkRefs(n.value, refs, assigned)
    return
  }

  if (n.type === 'AssignmentExpression' && n.left.type === 'Identifier') {
    refs.add(n.left.name)
    assigned.add(n.left.name)
    walkRefs(n.right, refs, assigned)
    return
  }

  if (n.type === 'UpdateExpression' && n.argument.type === 'Identifier') {
    refs.add(n.argument.name)
    assigned.add(n.argument.name)
    return
  }

  for (const val of Object.values(n)) {
    if (val && typeof val === 'object') {
      walkRefs(val, refs, assigned)
    }
  }
}

export function walkClosureRefs(node: unknown, refs: Set<string>, insideFn = false) {
  if (!node || typeof node !== 'object') {
    return
  }

  if (Array.isArray(node)) {
    for (const item of node) {
      walkClosureRefs(item, refs, insideFn)
    }
    return
  }

  const n = node as Node

  if (n.type === 'TSDeclareFunction' || n.type === 'FunctionDeclaration') {
    return
  }

  if (n.type === 'ArrowFunctionExpression' || n.type === 'FunctionExpression') {
    const dummy = new Set<string>()
    walkRefs(n.body, refs, dummy)
    return
  }

  for (const val of Object.values(n)) {
    if (val && typeof val === 'object') {
      walkClosureRefs(val, refs, insideFn)
    }
  }
}

export function collectSelfClosures(
  nodes: Stmt[],
  allAssigned: Set<string>,
  siblingNames: Set<string>,
): Set<string> {
  const varInits = new Map<string, number>()

  for (const n of nodes) {
    if (n.type === 'VariableDeclaration' && n.kind === 'var') {
      for (const d of n.declarations) {
        if (d.id.type === 'Identifier' && d.init) {
          varInits.set(d.id.name, (varInits.get(d.id.name) ?? 0) + 1)
        }
      }
    }
  }

  const selfClosures = new Set<string>()

  for (const n of nodes) {
    if (n.type !== 'VariableDeclaration') {
      continue
    }
    if (n.kind !== 'const' && n.kind !== 'let' && n.kind !== 'var') {
      continue
    }
    for (const d of n.declarations) {
      if (
        d.id.type !== 'Identifier' ||
        !d.init ||
        (d.init.type !== 'ArrowFunctionExpression' && d.init.type !== 'FunctionExpression')
      ) {
        continue
      }
      const name = d.id.name
      if (siblingNames.has(name) || allAssigned.has(name)) {
        continue
      }
      if (n.kind === 'var' && varInits.get(name) !== 1) {
        continue
      }
      const bodyRefs = new Set<string>()
      walkRefs(d.init.body, bodyRefs, new Set())
      if (bodyRefs.has(name)) {
        selfClosures.add(name)
      }
    }
  }

  return selfClosures
}

export function collectDeclNames(d: VariableDeclaration): string[] {
  const names: string[] = []
  const visit = (p: Node | null | undefined) => {
    if (!p) {
      return
    }
    if (p.type === 'Identifier') {
      names.push(p.name)
    } else if (p.type === 'AssignmentPattern') {
      visit(p.left)
    } else if (p.type === 'RestElement') {
      visit(p.argument)
    } else if (p.type === 'ArrayPattern') {
      for (const e of p.elements) {
        visit(e)
      }
    } else if (p.type === 'ObjectPattern') {
      for (const prop of p.properties) {
        visit(prop.type === 'RestElement' ? prop.argument : prop.value)
      }
    }
  }

  for (const item of d.declarations) {
    visit(item.id)
  }

  return names
}

function orderByDeps(fns: OxcFunction[], refsMap: Map<string, Set<string>>): OxcFunction[] {
  const byName = new Map<string, OxcFunction>()

  for (const f of fns) {
    if (f.id) {
      byName.set(f.id.name, f)
    }
  }

  const visited = new Set<string>()
  const out: OxcFunction[] = []
  const visit = (name: string) => {
    if (visited.has(name)) {
      return
    }
    visited.add(name)
    const refs = refsMap.get(name)
    if (refs) {
      for (const r of refs) {
        if (r !== name && byName.has(r)) {
          visit(r)
        }
      }
    }
    const fn = byName.get(name)
    if (fn) {
      out.push(fn)
    }
  }

  for (const f of fns) {
    if (f.id) {
      visit(f.id.name)
    }
  }

  return out
}

function pullTransitiveDecls(
  fnDecls: { fn: OxcFunction; idx: number; name: string }[],
  fnNames: Set<string>,
  fnRefs: Map<string, Set<string>>,
  varDeclIdx: Map<string, { idx: number; kind: string; simple: boolean }>,
  stmtRefs: Set<string>[],
  placedIdx: Map<string, number>,
  extFirstUse: Map<string, number>,
) {
  const fnIdxByName = new Map<string, number>()
  for (const f of fnDecls) {
    fnIdxByName.set(f.name, f.idx)
  }
  let pulled = true
  while (pulled) {
    pulled = false
    for (const f of fnDecls) {
      const pf = placedIdx.get(f.name) ?? f.idx
      for (const r of fnRefs.get(f.name) ?? []) {
        if (r === f.name || !fnNames.has(r)) {
          continue
        }
        const pr = placedIdx.get(r) ?? 0
        if (pr <= pf) {
          continue
        }
        const rDeclIdx = fnIdxByName.get(r) ?? 0
        let depIdx = -1
        for (const d of stmtRefs[rDeclIdx]) {
          const vd = varDeclIdx.get(d)
          if (vd && vd.idx < pr) {
            depIdx = Math.max(depIdx, vd.idx)
          }
        }
        const next = Math.max(pf, depIdx + 1)
        if (next < pr) {
          placedIdx.set(r, next)
          extFirstUse.set(r, Math.min(extFirstUse.get(r) ?? next, next))
          pulled = true
        }
      }
    }
  }
}

function colocateMutualDecls(
  fnDecls: { fn: OxcFunction; idx: number; name: string }[],
  fnRefs: Map<string, Set<string>>,
  placedIdx: Map<string, number>,
  extFirstUse: Map<string, number>,
) {
  let changed = true
  while (changed) {
    changed = false
    for (const a of fnDecls) {
      for (const b of fnDecls) {
        if (a.name === b.name) {
          continue
        }
        if (!fnRefs.get(a.name)?.has(b.name) || !fnRefs.get(b.name)?.has(a.name)) {
          continue
        }
        const pa = placedIdx.get(a.name) ?? 0
        const pb = placedIdx.get(b.name) ?? 0
        const hi = Math.max(pa, pb)
        if (pa !== hi && hi <= (extFirstUse.get(a.name) ?? hi)) {
          placedIdx.set(a.name, hi)
          changed = true
        }
        if (pb !== hi && hi <= (extFirstUse.get(b.name) ?? hi)) {
          placedIdx.set(b.name, hi)
          changed = true
        }
      }
    }
  }
}

function classifySiblingBuckets(
  before: Map<number, OxcFunction[]>,
  fnNames: Set<string>,
  fnRefs: Map<string, Set<string>>,
  placedIdx: Map<string, number>,
  mutated: Set<string>,
  predeclared: Set<string>,
): Set<number> {
  const fnSiblingBuckets = new Set<number>()
  for (const [idx, bucket] of before) {
    const ordered = orderByDeps(bucket, fnRefs)
    before.set(idx, ordered)
    const bucketNames = new Set(ordered.map((f) => f.id?.name ?? ''))
    let hasMutualInBucket = false
    const seen = new Set<string>()
    for (const fn of ordered) {
      const name = fn.id?.name ?? ''
      for (const r of fnRefs.get(name) ?? []) {
        if (r === name || !fnNames.has(r)) {
          continue
        }
        const rIdx = placedIdx.get(r) ?? 0
        if (rIdx === idx && !seen.has(r) && bucketNames.has(r)) {
          hasMutualInBucket = true
        } else if (rIdx > idx) {
          predeclared.add(r)
        }
      }
      seen.add(name)
    }
    if (
      hasMutualInBucket &&
      ordered.every(
        (f) =>
          f.id &&
          !f.async &&
          !f.generator &&
          !mutated.has(f.id.name) &&
          !predeclared.has(f.id.name),
      )
    ) {
      fnSiblingBuckets.add(idx)
    } else if (hasMutualInBucket) {
      const seen2 = new Set<string>()
      for (const fn of ordered) {
        const name = fn.id?.name ?? ''
        for (const r of fnRefs.get(name) ?? []) {
          if (r !== name && bucketNames.has(r) && !seen2.has(r)) {
            predeclared.add(r)
          }
        }
        seen2.add(name)
      }
    }
  }
  return fnSiblingBuckets
}

export function placeFnDecls(
  fnDecls: { fn: OxcFunction; idx: number; name: string }[],
  varDeclIdx: Map<string, { idx: number; kind: string; simple: boolean }>,
  stmtRefs: Set<string>[],
  allAssigned: Set<string>,
  hoistedVars: Set<string>,
) {
  const fnNames = new Set(fnDecls.map((f) => f.name))
  const fnRefs = new Map<string, Set<string>>()
  for (const f of fnDecls) {
    fnRefs.set(f.name, stmtRefs[f.idx])
  }
  const before = new Map<number, OxcFunction[]>()
  const predeclared = new Set<string>()
  const mutated = new Set<string>()
  const placedIdx = new Map<string, number>()
  const extFirstUse = new Map<string, number>()
  for (const f of fnDecls) {
    if (allAssigned.has(f.name)) {
      mutated.add(f.name)
    }
    let firstUse = f.idx
    for (let i = 0; i < f.idx; i++) {
      if (stmtRefs[i].has(f.name)) {
        firstUse = i
        break
      }
    }
    extFirstUse.set(f.name, firstUse)
    let depIdx = -1
    for (const r of stmtRefs[f.idx]) {
      const vd = varDeclIdx.get(r)
      if (vd && vd.idx < firstUse) {
        depIdx = Math.max(depIdx, vd.idx)
      }
    }
    placedIdx.set(f.name, firstUse < f.idx ? Math.max(depIdx + 1, 0) : f.idx)
  }
  pullTransitiveDecls(fnDecls, fnNames, fnRefs, varDeclIdx, stmtRefs, placedIdx, extFirstUse)
  colocateMutualDecls(fnDecls, fnRefs, placedIdx, extFirstUse)
  for (const f of fnDecls) {
    const target = placedIdx.get(f.name) ?? f.idx
    for (const r of stmtRefs[f.idx]) {
      const vd = varDeclIdx.get(r)
      if (vd?.simple && vd.idx >= target) {
        hoistedVars.add(r)
      }
    }
    const bucket = before.get(target) ?? []
    bucket.push(f.fn)
    before.set(target, bucket)
  }
  const fnSiblingBuckets = classifySiblingBuckets(
    before,
    fnNames,
    fnRefs,
    placedIdx,
    mutated,
    predeclared,
  )
  return { before, predeclared, mutated, fnSiblingBuckets }
}
