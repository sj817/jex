import { dirname, isAbsolute, relative, resolve } from 'node:path'
import { fileURLToPath } from 'node:url'
import {
  type CallExpression,
  type Expression,
  type Node,
  type Program,
  type VariableDeclaration,
  visitorKeys,
} from 'oxc-parser'

export type Edit = { start: number; end: number; text: string }

export type ReqCandidate = {
  baseFile: string
  stmt: VariableDeclaration
  staticCalls: CallExpression[]
  pureStatic: boolean
}

export const IDENT_RE = /^[$_A-Za-z][$_A-Za-z0-9]*$/
const LEAF_RE = /^(?:Identifier|BreakStatement|ContinueStatement|MetaProperty)$/
const ESM_STMT_RE = /^(?:Import|Export(?:Named|Default|All))Declaration$/
const URL_SCHEME_RE = /^[A-Za-z][A-Za-z0-9+.-]*:/
const WIN_DRIVE_RE = /^[A-Za-z]:[/]/
const STATIC_EXT_RE = /^.(?:[cm]?[jt]s|tsx|json)$/i

export const isNode = (v: unknown): v is Node =>
  v !== null && typeof v === 'object' && typeof (v as { type?: unknown }).type === 'string'

export function unwrap(expr: Expression): Expression {
  let cur = expr
  while (cur.type === 'ParenthesizedExpression') {
    cur = cur.expression
  }
  return cur
}

export function staticStr(n: Node | null | undefined): string | null {
  if (!n) {
    return null
  }
  if (n.type === 'Literal' && typeof n.value === 'string') {
    return n.value
  }
  if (n.type === 'TemplateLiteral' && n.expressions.length === 0 && n.quasis.length === 1) {
    return n.quasis[0].value.cooked ?? null
  }
  return null
}

export function tryResolveBaseArg(arg: Expression, file: string): string | null {
  const u = unwrap(arg)

  if (
    u.type === 'MemberExpression' &&
    !u.computed &&
    u.object.type === 'MetaProperty' &&
    u.object.meta.name === 'import' &&
    u.object.property.name === 'meta' &&
    u.property.type === 'Identifier' &&
    (u.property.name === 'url' || u.property.name === 'filename')
  ) {
    return file
  }

  const s = staticStr(u)
  if (s === null) {
    return null
  }

  if (s.startsWith('file:')) {
    try {
      return fileURLToPath(s)
    } catch {
      return null
    }
  }

  return isAbsolute(s) ? resolve(s) : null
}

export function isStaticBundleableSpec(spec: string): boolean {
  if (!spec) {
    return false
  }
  if (spec.startsWith('node:')) {
    return true
  }
  if (URL_SCHEME_RE.test(spec) && !WIN_DRIVE_RE.test(spec)) {
    return false
  }

  const slash = Math.max(spec.lastIndexOf('/'), spec.lastIndexOf('\\'))
  const lastSeg = spec.slice(slash + 1)
  if (lastSeg.toLowerCase().endsWith('.node')) {
    return false
  }

  const isPath =
    spec === '.' ||
    spec === '..' ||
    spec.startsWith('./') ||
    spec.startsWith('../') ||
    spec.startsWith('/') ||
    WIN_DRIVE_RE.test(spec)
  if (!isPath) {
    return true
  }

  const dot = lastSeg.lastIndexOf('.')
  if (dot <= 0) {
    return true
  }
  if (/\.d\.[cm]?ts$/i.test(lastSeg)) {
    return false
  }

  return STATIC_EXT_RE.test(lastSeg.slice(dot))
}

export function resolveReqSpec(spec: string, file: string, baseFile: string): string {
  if (baseFile === file) {
    return spec
  }
  if (spec === '.' || spec === '..' || spec.startsWith('./') || spec.startsWith('../')) {
    const abs = resolve(dirname(baseFile), spec)
    const rel = relative(dirname(file), abs).replace(/\\/g, '/')
    return rel.startsWith('.') ? rel : `./${rel}`
  }
  return spec
}

function collectPatternNames(n: Node | null | undefined, out: Set<string>): void {
  if (!n) {
    return
  }
  if (n.type === 'Identifier') {
    out.add(n.name)
  } else if (n.type === 'ObjectPattern') {
    for (const p of n.properties) {
      collectPatternNames(p.type === 'RestElement' ? p.argument : p.value, out)
    }
  } else if (n.type === 'ArrayPattern') {
    for (const e of n.elements) {
      if (e) {
        collectPatternNames(e.type === 'RestElement' ? e.argument : e, out)
      }
    }
  } else if (n.type === 'AssignmentPattern') {
    collectPatternNames(n.left, out)
  } else if (n.type === 'RestElement') {
    collectPatternNames(n.argument, out)
  } else if (n.type === 'TSParameterProperty') {
    collectPatternNames(n.parameter, out)
  }
}

function scopeNames(n: Node): Set<string> | null {
  const s = new Set<string>()
  const addStmts = (stmts: readonly Node[]) => {
    for (const st of stmts) {
      if (st.type === 'VariableDeclaration') {
        for (const d of st.declarations) {
          collectPatternNames(d.id, s)
        }
      } else if ((st.type === 'FunctionDeclaration' || st.type === 'ClassDeclaration') && st.id) {
        s.add(st.id.name)
      }
    }
  }

  if (n.type === 'BlockStatement' || n.type === 'StaticBlock') {
    addStmts(n.body)
  } else if (n.type === 'CatchClause') {
    collectPatternNames(n.param, s)
  } else if (n.type === 'ClassExpression' && n.id) {
    s.add(n.id.name)
  } else if (n.type === 'SwitchStatement') {
    for (const c of n.cases) {
      addStmts(c.consequent)
    }
  } else if (
    n.type === 'FunctionDeclaration' ||
    n.type === 'FunctionExpression' ||
    n.type === 'ArrowFunctionExpression'
  ) {
    if (n.id) {
      s.add(n.id.name)
    }
    for (const p of n.params) {
      collectPatternNames(p, s)
    }
  } else if (n.type === 'ForStatement' && n.init?.type === 'VariableDeclaration') {
    addStmts([n.init])
  } else if (
    (n.type === 'ForInStatement' || n.type === 'ForOfStatement') &&
    n.left.type === 'VariableDeclaration'
  ) {
    addStmts([n.left])
  } else {
    return null
  }

  return s
}

export function isCreateRequireCall(
  expr: Expression,
  crFns: ReadonlySet<string>,
  modObjs: ReadonlySet<string>,
): CallExpression | null {
  const u = unwrap(expr)

  if (u.type !== 'CallExpression' || u.optional) {
    return null
  }

  if (u.callee.type === 'Identifier' && crFns.has(u.callee.name)) {
    return u
  }

  if (
    u.callee.type === 'MemberExpression' &&
    !u.callee.computed &&
    !u.callee.optional &&
    u.callee.object.type === 'Identifier' &&
    modObjs.has(u.callee.object.name) &&
    u.callee.property.type === 'Identifier' &&
    u.callee.property.name === 'createRequire'
  ) {
    return u
  }

  return null
}

export function usesRuntimeModuleFeatures(ast: Program): boolean {
  let found = false
  const visit = (n: Node | null | undefined): void => {
    if (!n || found) {
      return
    }

    if (n.type === 'ImportDeclaration' && n.importKind !== 'type') {
      if (n.source.value === 'node:module' || n.source.value === 'module') {
        for (const s of n.specifiers) {
          if (s.type !== 'ImportSpecifier' || s.importKind === 'type') {
            continue
          }
          const imp = s.imported.type === 'Literal' ? s.imported.value : s.imported.name
          if (imp === 'registerHooks' || imp === '_extensions' || imp === '_cache') {
            found = true
            return
          }
        }
      }
      return
    }

    if (n.type === 'MemberExpression') {
      let k: string | null = null
      if (!n.computed && n.property.type === 'Identifier') {
        k = n.property.name
      } else if (n.computed) {
        k = staticStr(n.property)
      }
      if (k === '_extensions' || k === '_cache' || k === 'registerHooks') {
        found = true
        return
      }
    }

    if (n.type.startsWith('TS')) {
      return
    }

    const rec = n as unknown as Record<string, unknown>

    for (const key of visitorKeys[n.type] ?? []) {
      const c = rec[key]
      for (const x of Array.isArray(c) ? c : [c]) {
        if (isNode(x)) {
          visit(x)
        }
      }
    }
  }

  for (const stmt of ast.body) {
    visit(stmt)
  }

  return found
}

export function walkChildren(
  n: Node,
  scopes: Set<string>[],
  pat: boolean,
  cb: (child: Node, scopes: Set<string>[], childPat: boolean) => void,
): void {
  if (n.type.startsWith('TS') || LEAF_RE.test(n.type) || ESM_STMT_RE.test(n.type)) {
    return
  }

  const inP = pat || n.type === 'ObjectPattern' || n.type === 'ArrayPattern'
  const added = scopeNames(n)

  if (added) {
    scopes.push(added)
  }
  const rec = n as unknown as Record<string, unknown>
  const uncomp = 'computed' in n && !n.computed

  for (const k of visitorKeys[n.type] ?? []) {
    if (k === 'label' || ((k === 'property' || k === 'key') && uncomp)) {
      continue
    }
    if (k === 'id' && n.type !== 'VariableDeclarator') {
      continue
    }
    const cPat =
      /^(?:params|param|id)$/.test(k) ||
      (k === 'left' && n.type === 'AssignmentPattern') ||
      (inP && k !== 'key' && k !== 'right' && n.type !== 'MemberExpression')
    const c = rec[k]
    for (const x of Array.isArray(c) ? c : [c]) {
      if (isNode(x)) {
        cb(x, scopes, cPat)
      }
    }
  }

  if (added) {
    scopes.pop()
  }
}
