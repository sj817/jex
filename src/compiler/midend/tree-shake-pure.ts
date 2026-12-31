import type { Comment } from 'oxc-parser'
import type { Compiled, IR } from './ir.ts'

const PURE_OPS = new Set([
  'num',
  'str',
  'bool',
  'null',
  'undefined',
  'bigint',
  'special',
  'closure',
  'selfClosure',
  'bindClosure',
  'named',
  'global',
])

const PURE_UNARY_BINARY = new Set([
  '+',
  '-',
  '*',
  '/',
  '%',
  '**',
  '&',
  '|',
  '^',
  '<<',
  '>>',
  '>>>',
  '~',
  '!',
  'neg',
  'pos',
  '===',
  '!==',
  '==',
  '!=',
  '<',
  '<=',
  '>',
  '>=',
  '?:',
  'typeof',
])

const PURE_BUILTINS = new Set([
  'regex_new',
  'setNew',
  'mapNew',
  'weakmap_new',
  'weakset_new',
  'symbol_for',
  'global_Symbol',
  'object_freeze',
  'proto_object',
  'proto_array',
  'proto_function',
  'global_this_obj',
])

const PURE_OBJ_ENTRIES = new Set(['prop', 'getter', 'setter', 'method', 'spread'])
const PURE_LAZY_KINDS = new Set(['&&', '||', '??'])
const NO_SIDE_EFFECTS_RE = /^[@#]__NO_SIDE_EFFECTS__$/
const BETWEEN_PURE_FN_RE = /^(?:\s|export\b|default\b|async\b)*$/

export function collectNoSideEffectsRanges(
  code: string,
  comments: readonly Comment[] | undefined,
): number[] {
  if (!comments || comments.length === 0 || code.length === 0) {
    return []
  }
  const ends: number[] = []
  for (const c of comments) {
    if (NO_SIDE_EFFECTS_RE.test(c.value.trim())) {
      ends.push(c.end)
    }
  }
  return ends
}

export function hasNoSideEffectsAnnotation(
  code: string,
  commentEnds: readonly number[],
  nodeStart: number,
): boolean {
  for (let i = commentEnds.length - 1; i >= 0; i--) {
    const end = commentEnds[i]
    if (end > nodeStart) {
      continue
    }
    const gap = code.slice(end, nodeStart)
    if (BETWEEN_PURE_FN_RE.test(gap)) {
      return true
    }
    if (gap.length > 64) {
      break
    }
  }
  return false
}

export function isPureExpr(
  ir: unknown,
  pureFnIds: ReadonlySet<number>,
  allowLocal = false,
): boolean {
  if (!Array.isArray(ir)) {
    return true
  }

  const op = ir[0]
  if (typeof op !== 'string') {
    return false
  }
  if (PURE_OPS.has(op)) {
    return true
  }
  if (allowLocal && op === 'local' && typeof ir[1] === 'number') {
    return true
  }

  if (op === 'lazy') {
    return (
      typeof ir[1] === 'string' &&
      PURE_LAZY_KINDS.has(ir[1]) &&
      ir.slice(2).every((x) => isPureExpr(x, pureFnIds, allowLocal))
    )
  }

  if (op === 'array' || op === 'object' || op === 'template') {
    for (let i = 1; i < ir.length; i++) {
      const item = ir[i]
      if (Array.isArray(item) && typeof item[0] === 'string' && PURE_OBJ_ENTRIES.has(item[0])) {
        if (!item.slice(1).every((x) => isPureExpr(x, pureFnIds, allowLocal))) {
          return false
        }
      } else if (!isPureExpr(item, pureFnIds, allowLocal)) {
        return false
      }
    }
    return true
  }

  if (op === 'builtin') {
    return (
      typeof ir[1] === 'string' &&
      PURE_BUILTINS.has(ir[1]) &&
      ir.slice(2).every((x) => isPureExpr(x, pureFnIds, allowLocal))
    )
  }

  if (op === 'call') {
    return (
      typeof ir[1] === 'number' &&
      pureFnIds.has(ir[1]) &&
      ir.slice(2).every((x) => isPureExpr(x, pureFnIds, allowLocal))
    )
  }

  if (PURE_UNARY_BINARY.has(op)) {
    return ir.slice(1).every((x) => isPureExpr(x, pureFnIds, allowLocal))
  }

  return false
}

function isParamSource(expr: unknown): boolean {
  return Array.isArray(expr) && (expr[0] === 'parameter' || expr[0] === 'rest')
}

function isPureParamInit(stmt: IR): boolean {
  if (stmt[0] !== 'init' || typeof stmt[1] !== 'number' || !Array.isArray(stmt[2])) {
    return false
  }
  if (isParamSource(stmt[2])) {
    return true
  }
  return stmt[2][0] === 'array' && stmt[2].length === 2 && isParamSource(stmt[2][1])
}

function isSingleReturnPureFn(fn: Compiled, pureFnIds: ReadonlySet<number>): boolean {
  if (fn[3]) {
    return false
  }
  const body = fn[2]
  let retStmt: IR | null = null
  for (const stmt of body) {
    if (isPureParamInit(stmt)) {
      continue
    }
    if (stmt[0] === 'return' && retStmt === null) {
      retStmt = stmt
      continue
    }
    return false
  }
  return retStmt !== null && isPureExpr(retStmt[1], pureFnIds, true)
}

export function inferPureFactoryFns(
  all: readonly Compiled[],
  initialPure: ReadonlySet<number>,
): Set<number> {
  const pure = new Set(initialPure)
  let changed = true

  for (let pass = 0; changed && pass < 4; pass++) {
    changed = false
    for (let id = 0; id < all.length; id++) {
      if (pure.has(id)) {
        continue
      }
      const fn = all[id]
      if (!fn) {
        continue
      }
      if (isSingleReturnPureFn(fn, pure)) {
        pure.add(id)
        changed = true
      }
    }
  }

  return pure
}
