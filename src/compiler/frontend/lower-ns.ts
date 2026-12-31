import type { Node, Function as OxcFunction } from 'oxc-parser'
import type { Stmt } from './modules.ts'

function asNsTarget(
  x: unknown,
  ns: string,
  map: Map<string, string>,
): Record<string, unknown> | null {
  const c = x as Record<string, unknown> | null
  if (c?.type !== 'MemberExpression' || c.computed) {
    return null
  }
  const obj = c.object as Node
  const prop = c.property as Node
  if (obj.type !== 'Identifier' || obj.name !== ns || prop.type !== 'Identifier') {
    return null
  }
  const target = map.get(prop.name)
  return target ? { type: 'Identifier', name: target, start: c.start, end: c.end } : null
}

function hasNsMutation(node: unknown, ns: string, map: Map<string, string>): boolean {
  if (!node || typeof node !== 'object') {
    return false
  }

  if (Array.isArray(node)) {
    return node.some((x) => hasNsMutation(x, ns, map))
  }

  const n = node as Record<string, unknown>

  if (n.type === 'AssignmentExpression' && asNsTarget(n.left, ns, map)) {
    return true
  }

  if (
    (n.type === 'UpdateExpression' || (n.type === 'UnaryExpression' && n.operator === 'delete')) &&
    asNsTarget(n.argument, ns, map)
  ) {
    return true
  }

  return Object.values(n).some((v) => v && typeof v === 'object' && hasNsMutation(v, ns, map))
}

function rewriteNs(
  node: unknown,
  ns: string,
  map: Map<string, string>,
  walkRefs: (node: unknown, refs: Set<string>, assigned: Set<string>) => void,
): boolean {
  if (!node || typeof node !== 'object') {
    return false
  }

  if (Array.isArray(node)) {
    let ch = false
    for (let i = 0; i < node.length; i++) {
      const r = asNsTarget(node[i], ns, map)
      if (r) {
        node[i] = r
        ch = true
      } else if (rewriteNs(node[i], ns, map, walkRefs)) {
        ch = true
      }
    }
    return ch
  }

  const n = node as Record<string, unknown>

  if (
    n.type === 'ArrowFunctionExpression' ||
    n.type === 'FunctionExpression' ||
    n.type === 'FunctionDeclaration'
  ) {
    const params = new Set<string>()
    walkRefs(n.params, params, new Set())
    const id = n.id as Node | null | undefined
    if (params.has(ns) || (id?.type === 'Identifier' && id.name === ns)) {
      return false
    }
  }

  let ch = false

  for (const [k, v] of Object.entries(n)) {
    if (!v || typeof v !== 'object') {
      continue
    }
    const r = asNsTarget(v, ns, map)
    if (r) {
      n[k] = r
      ch = true
    } else if (rewriteNs(v, ns, map, walkRefs)) {
      ch = true
    }
  }

  return ch
}

export function rewriteNamespaceSelfRefs(
  nodes: Stmt[],
  fnDecls: { fn: OxcFunction; idx: number; name: string }[],
  allAssigned: Set<string>,
  stmtRefs: Set<string>[],
  walkRefs: (node: unknown, refs: Set<string>, assigned: Set<string>) => void,
): void {
  const fnNames = new Set(fnDecls.filter((f) => !allAssigned.has(f.name)).map((f) => f.name))
  const decls = new Map<string, number>()

  for (const n of nodes) {
    if (n.type !== 'VariableDeclaration') {
      continue
    }
    for (const d of n.declarations) {
      if (d.id.type === 'Identifier') {
        decls.set(d.id.name, (decls.get(d.id.name) ?? 0) + 1)
      }
    }
  }

  for (const n of nodes) {
    if (n.type !== 'VariableDeclaration') {
      continue
    }
    for (const d of n.declarations) {
      if (d.id.type !== 'Identifier' || d.init?.type !== 'ObjectExpression') {
        continue
      }
      if (!d.init.properties.length) {
        continue
      }
      const ns = d.id.name
      if (allAssigned.has(ns) || decls.get(ns) !== 1) {
        continue
      }
      const map = new Map<string, string>()
      let ok = true
      for (const p of d.init.properties) {
        if (
          p.type !== 'Property' ||
          p.kind !== 'init' ||
          p.computed ||
          p.value.type !== 'Identifier' ||
          !fnNames.has(p.value.name) ||
          p.key.type !== 'Identifier'
        ) {
          ok = false
          break
        }
        map.set(p.key.name, p.value.name)
      }
      if (!ok || !map.size || hasNsMutation(nodes, ns, map)) {
        continue
      }
      const members = new Set(map.values())
      for (const fd of fnDecls) {
        if (!members.has(fd.name) || !fd.fn.body || !stmtRefs[fd.idx].has(ns)) {
          continue
        }
        if (!rewriteNs(fd.fn.body, ns, map, walkRefs)) {
          continue
        }
        const r = new Set<string>()
        walkRefs(fd.fn.body, r, new Set())
        stmtRefs[fd.idx] = r
      }
    }
  }
}
