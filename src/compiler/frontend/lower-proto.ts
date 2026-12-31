import type { Node, Function as OxcFunction } from 'oxc-parser'
import {
  hasOuterCapture,
  isProtoAliasInit,
  makeClassDecl,
  matchProtoMethodAssign,
  tryConvertProtoIife,
} from './lower-proto-match.ts'
import { unwrapParens, type WalkRefsFn } from './lower-proto-sibling.ts'
import type { Stmt } from './modules.ts'

export { collectNonAdjacentSiblingGroups } from './lower-proto-sibling.ts'

function matchDirectProtoCtor(
  nodes: readonly Node[],
  i: number,
  name?: string,
): {
  ctorName: string
  protoName: string
  fn: OxcFunction
  endIdx: number
  methods: { key: string; fn: OxcFunction }[]
} | null {
  if (i + 2 >= nodes.length) {
    return null
  }

  const s0 = nodes[i] as Stmt
  const s1 = nodes[i + 1] as Stmt

  if (s0.type !== 'VariableDeclaration' || s0.kind !== 'var' || s0.declarations.length !== 1) {
    return null
  }

  if (s1.type !== 'VariableDeclaration' || s1.kind !== 'var' || s1.declarations.length !== 1) {
    return null
  }

  const d0 = s0.declarations[0]
  const d1 = s1.declarations[0]
  const fn = unwrapParens(d0.init)

  if (
    d0.id.type !== 'Identifier' ||
    fn?.type !== 'FunctionExpression' ||
    fn.async ||
    fn.generator
  ) {
    return null
  }

  if (name && d0.id.name !== name) {
    return null
  }

  if (d1.id.type !== 'Identifier' || !isProtoAliasInit(d1.init, d0.id.name)) {
    return null
  }

  const methods: { key: string; fn: OxcFunction }[] = []
  let j = i + 2

  while (j < nodes.length) {
    const sj = nodes[j] as Stmt
    if (sj.type !== 'ExpressionStatement') {
      break
    }
    const m = matchProtoMethodAssign(sj.expression, d1.id.name)
    if (!m) {
      break
    }
    methods.push(m)
    j++
  }

  return methods.length
    ? { ctorName: d0.id.name, protoName: d1.id.name, fn, endIdx: j, methods }
    : null
}

function rewriteDirectProtoCtors(
  nodes: Stmt[],
  allAssigned: Set<string>,
  stmtRefs: Set<string>[],
  declCount: Map<string, number>,
  walkRefs: WalkRefsFn,
): void {
  const outerNames = new Set(declCount.keys())
  let i = 0

  while (i + 2 < nodes.length) {
    const hit = matchDirectProtoCtor(nodes, i)
    if (
      !hit ||
      allAssigned.has(hit.ctorName) ||
      declCount.get(hit.ctorName) !== 1 ||
      allAssigned.has(hit.protoName) ||
      declCount.get(hit.protoName) !== 1
    ) {
      i++
      continue
    }
    let protoUsedAfter = false
    for (let k = hit.endIdx; k < nodes.length; k++) {
      if (stmtRefs[k].has(hit.protoName)) {
        protoUsedAfter = true
      }
    }
    if (protoUsedAfter) {
      i++
      continue
    }
    const cls = makeClassDecl(hit.ctorName, hit.fn, hit.methods)
    if (hasOuterCapture(cls, outerNames, walkRefs)) {
      i++
      continue
    }
    const r = new Set<string>()
    walkRefs(cls, r, new Set())
    nodes.splice(i, hit.endIdx - i, cls)
    stmtRefs.splice(i, hit.endIdx - i, r)
    i++
  }
}

export function rewriteEs5ProtoIifes(
  nodes: Stmt[],
  allAssigned: Set<string>,
  stmtRefs: Set<string>[],
  walkRefs: WalkRefsFn,
): void {
  const declCount = new Map<string, number>()

  for (const n of nodes) {
    if (n.type !== 'VariableDeclaration') {
      continue
    }
    for (const d of n.declarations) {
      if (d.id.type === 'Identifier') {
        declCount.set(d.id.name, (declCount.get(d.id.name) ?? 0) + 1)
      }
    }
  }

  const outerNames = new Set(declCount.keys())

  for (let i = 0; i < nodes.length; i++) {
    const n = nodes[i]
    if (n.type !== 'VariableDeclaration' || n.kind !== 'var') {
      continue
    }
    const replaced: Stmt[] = []
    let changed = false
    for (const d of n.declarations) {
      if (
        d.id.type === 'Identifier' &&
        !allAssigned.has(d.id.name) &&
        declCount.get(d.id.name) === 1
      ) {
        const cls = tryConvertProtoIife(d.id.name, d.init)
        if (cls && !hasOuterCapture(cls, outerNames, walkRefs)) {
          replaced.push(cls)
          changed = true
          continue
        }
      }
      replaced.push({ ...n, declarations: [d] })
    }
    if (!changed) {
      continue
    }
    const newRefs = replaced.map((st) => {
      const r = new Set<string>()
      walkRefs(st, r, new Set())
      return r
    })
    nodes.splice(i, 1, ...replaced)
    stmtRefs.splice(i, 1, ...newRefs)
    i += replaced.length - 1
  }

  rewriteDirectProtoCtors(nodes, allAssigned, stmtRefs, declCount, walkRefs)
}

export function isEs5ProtoVar(
  nodes: readonly Node[],
  name: string,
  walkRefs?: WalkRefsFn,
): boolean {
  const outerNames = new Set<string>()

  for (const n of nodes) {
    const st = n as Stmt
    if (st.type !== 'VariableDeclaration') {
      continue
    }
    for (const d of st.declarations) {
      if (d.id.type === 'Identifier') {
        outerNames.add(d.id.name)
      }
    }
  }

  for (let i = 0; i < nodes.length; i++) {
    const n = nodes[i] as Stmt
    if (n.type !== 'VariableDeclaration' || n.kind !== 'var') {
      continue
    }
    for (const d of n.declarations) {
      if (d.id.type === 'Identifier' && d.id.name === name) {
        const cls = tryConvertProtoIife(name, d.init)
        if (cls && (!walkRefs || !hasOuterCapture(cls, outerNames, walkRefs))) {
          return true
        }
      }
    }
    const hit = matchDirectProtoCtor(nodes, i, name)
    if (hit) {
      const cls = makeClassDecl(name, hit.fn, hit.methods)
      if (!walkRefs || !hasOuterCapture(cls, outerNames, walkRefs)) {
        return true
      }
    }
  }

  return false
}
