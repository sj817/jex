import type { Class, MethodDefinition, Node, Statement } from 'oxc-parser'

export const MAX_AOT_INST_CAP = 16

export interface ClassShapeInfo {
  readonly name: string | null
  readonly superName: string | null
  readonly ownFields: ReadonlySet<string>
  readonly ownFieldCount: number
  readonly initPropCount: number
}

export function clampInstPropCap(count: number): number {
  if (!Number.isFinite(count) || count <= 0) {
    return 0
  }
  return Math.min(MAX_AOT_INST_CAP, Math.trunc(count))
}

function unwrapExpr(n: Node): Node {
  let cur = n
  while (
    cur.type === 'ParenthesizedExpression' ||
    cur.type === 'TSAsExpression' ||
    cur.type === 'TSSatisfiesExpression' ||
    cur.type === 'TSNonNullExpression' ||
    cur.type === 'TSTypeAssertion' ||
    cur.type === 'TSInstantiationExpression'
  ) {
    cur = cur.expression
  }
  return cur
}

function extractSuperName(superClass: Node | null | undefined): string | null {
  if (!superClass) {
    return null
  }
  const unwrapped = unwrapExpr(superClass)
  return unwrapped.type === 'Identifier' ? unwrapped.name : null
}

function collectCtorThisFields(stmts: readonly Statement[], out: Set<string>): void {
  for (const stmt of stmts) {
    if (stmt.type !== 'ExpressionStatement') {
      continue
    }
    const expr = stmt.expression
    if (expr.type !== 'AssignmentExpression' || expr.operator !== '=') {
      continue
    }
    if (expr.left.type !== 'MemberExpression' || expr.left.computed) {
      continue
    }
    if (unwrapExpr(expr.left.object).type !== 'ThisExpression') {
      continue
    }
    const prop = expr.left.property
    if (prop.type === 'Identifier') {
      if (prop.name !== '__proto__' && prop.name !== 'constructor') {
        out.add(prop.name)
      }
    } else if (prop.type === 'PrivateIdentifier') {
      out.add(`#${prop.name}`)
    }
  }
}

function collectDeclaredInstanceFields(n: Class, out: Set<string>): MethodDefinition | null {
  let ctor: MethodDefinition | null = null

  for (const member of n.body.body) {
    if (member.type === 'PropertyDefinition') {
      if (member.static || member.declare || member.computed) {
        continue
      }
      if (member.key.type === 'Identifier') {
        if (member.key.name !== '__proto__' && member.key.name !== 'constructor') {
          out.add(member.key.name)
        }
      } else if (member.key.type === 'PrivateIdentifier') {
        out.add(`#${member.key.name}`)
      }
    } else if (
      member.type === 'MethodDefinition' &&
      member.kind === 'constructor' &&
      !member.static &&
      member.value.type !== 'TSEmptyBodyFunctionExpression' &&
      member.value.body
    ) {
      ctor = member
    }
  }

  return ctor
}

export function analyzeClassShape(
  n: Class,
  knownClasses?: ReadonlyMap<string, ClassShapeInfo>,
): ClassShapeInfo {
  const ownFields = new Set<string>()
  const ctor = collectDeclaredInstanceFields(n, ownFields)
  if (ctor?.value.body) {
    collectCtorThisFields(ctor.value.body.body, ownFields)
  }
  const name = n.id ? n.id.name : null
  const superName = extractSuperName(n.superClass)
  const parentInfo = superName && knownClasses ? knownClasses.get(superName) : undefined
  const inheritedCount = parentInfo ? parentInfo.initPropCount : 0
  const ownFieldCount = ownFields.size
  const initPropCount = clampInstPropCap(inheritedCount + ownFieldCount)
  return { name, superName, ownFields, ownFieldCount, initPropCount }
}

function unwrapClassDecl(node: Node): Class | null {
  if (node.type === 'ClassDeclaration') {
    return node
  }
  if (node.type === 'ExportNamedDeclaration' && node.declaration?.type === 'ClassDeclaration') {
    return node.declaration
  }
  if (node.type === 'ExportDefaultDeclaration' && node.declaration?.type === 'ClassDeclaration') {
    return node.declaration
  }
  return null
}

export function collectModuleClassShapes(
  body: readonly Node[],
  prior?: ReadonlyMap<string, ClassShapeInfo>,
): Map<string, ClassShapeInfo> {
  const result = new Map<string, ClassShapeInfo>(prior)
  const decls: Class[] = []

  for (const stmt of body) {
    const cls = unwrapClassDecl(stmt)
    if (cls?.id) {
      decls.push(cls)
    }
  }

  // Up to decls.length + 1 passes resolve forward-declared inheritance chains deterministically.
  const maxPasses = Math.max(1, decls.length + 1)

  for (let pass = 0; pass < maxPasses; pass++) {
    let changed = false
    for (const cls of decls) {
      const info = analyzeClassShape(cls, result)
      if (!info.name) {
        continue
      }
      const prev = result.get(info.name)
      if (!prev || prev.initPropCount !== info.initPropCount) {
        result.set(info.name, info)
        changed = true
      }
    }
    if (!changed) {
      break
    }
  }

  return result
}
