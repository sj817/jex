import type { MemberExpression, Node, Function as OxcFunction } from 'oxc-parser'
import { link, type Stmt, type Unit } from './modules.ts'

type IR = [string, ...(number | boolean | string | IR)[]]
type BindingState = { captured: boolean; written: boolean }
type Local = {
  pending?: false
  slot: number
  constant: boolean
  env?: boolean
  state: BindingState
}
type Slot = { pending: true } | Local
type Compiled = [number, number, IR[]]
const mathConstants = new Map(
  Object.entries({
    E: Math.E,
    PI: Math.PI,
    LN2: Math.LN2,
    LN10: Math.LN10,
    LOG2E: Math.LOG2E,
    LOG10E: Math.LOG10E,
    SQRT2: Math.SQRT2,
    SQRT1_2: Math.SQRT1_2,
  }),
)
const mathCalls = new Set([
  'abs',
  'ceil',
  'floor',
  'trunc',
  'round',
  'sqrt',
  'pow',
  'min',
  'max',
  'sign',
  'sin',
  'cos',
  'exp',
  'log',
  'log2',
  'log10',
])
const methods = new Set([
  'map',
  'filter',
  'reduce',
  'forEach',
  'some',
  'every',
  'find',
  'findIndex',
  'at',
  'slice',
  'substring',
  'includes',
  'startsWith',
  'endsWith',
  'indexOf',
  'trim',
  'toUpperCase',
  'toLowerCase',
  'charAt',
  'charCodeAt',
  'join',
  'push',
  'pop',
  'split',
])
// This bridge only handles syntax and names. Source identifiers never become Zig text.
export function lower(file: string, source?: string, { noArc = false } = {}) {
  const graph = link(file, source)
  const all: Compiled[] = []
  let nextId = graph.functions
  function raw(ref: Local): IR {
    return [ref.env ? 'env' : 'local', ref.slot]
  }
  function compile(
    unit: Unit,
    params: OxcFunction['params'],
    body: Stmt[] | Node,
    top = false,
    outer?: (name: string) => Slot | undefined,
    captures: IR[] = [],
  ): Compiled {
    const fail: Unit['fail'] = unit.fail
    const names = unit.names
    const moduleScope = () => top && scopes.length === 1
    let count = 0
    const scopes = [new Map<string, Slot>()]
    const current = () => scopes[scopes.length - 1]
    const captured = new Map<string, Local>()
    const fixups: (() => void)[] = []
    const lookup = (name: string): Slot | undefined => {
      const local = scopes.findLast((s) => s.has(name))?.get(name) ?? captured.get(name)
      if (local) return local
      const parent = outer?.(name)
      if (!parent || parent.pending) return parent
      parent.state.captured = true
      const ref: Local = { ...parent, env: true, slot: captures.length }
      captures.push(raw(parent))
      captured.set(name, ref)
      return ref
    }
    // All lexical references share a state record, including transitive
    // captures. Decide which bindings need a cell after the whole scope is known.
    function load(ref: Local): IR {
      const op = raw(ref)
      fixups.push(() => {
        if (ref.state.captured && !ref.constant && !noArc)
          op.splice(0, 2, 'get', raw(ref), ['num', 0])
      })
      return op
    }
    function builtin(n: Node, name: string) {
      return n.type === 'Identifier' && n.name === name && !lookup(name) && !names.has(name)
    }
    function declare(n: Node, constant: boolean) {
      if (
        n.type !== 'Identifier' ||
        ('optional' in n && n.optional) ||
        ('decorators' in n && n.decorators?.length)
      )
        fail(n, 'expected a plain identifier')
      if (current().has(n.name)) fail(n, `duplicate binding ${n.name}`)
      const slot = count++
      const ref: Local = { slot, constant, state: { captured: false, written: false } }
      current().set(n.name, ref)
      fixups.push(() => {
        if (noArc && ref.state.captured && ref.state.written)
          fail(n, 'shared mutable capture requires ARC')
      })
      return ref
    }
    const parameters = params.map((p) => declare(p, false))
    function namespace(n: MemberExpression) {
      if (n.object.type !== 'Identifier' || lookup(n.object.name)) return
      const ns = names.get(n.object.name)
      if (ns?.kind !== 'namespace') return
      const key =
        !n.computed && n.property.type === 'Identifier'
          ? n.property.name
          : n.computed && n.property.type === 'Literal'
            ? n.property.value
            : null
      if (typeof key !== 'string') fail(n, 'expected static namespace key')
      const b = ns.exports.get(key)
      if (!b) fail(n, `missing or ambiguous export ${key}`)
      return b
    }

    function member(n: MemberExpression): [IR, IR] {
      if (n.optional || n.property.type === 'PrivateIdentifier') fail(n)
      return [expr(n.object), n.computed ? expr(n.property) : ['str', n.property.name]]
    }
    function expr(n: Node | null): IR {
      if (!n) throw Error('missing expression')
      switch (n.type) {
        case 'ArrowFunctionExpression':
        case 'FunctionExpression': {
          if (n.async || n.generator || n.id || !n.body)
            fail(n, 'expected a synchronous anonymous function')
          const id = ++nextId
          const values: IR[] = []
          all[id] = compile(
            unit,
            n.params,
            n.body.type === 'BlockStatement' ? n.body.body : n.body,
            false,
            lookup,
            values,
          )
          return ['closure', id, n.params.length, ...values]
        }
        case 'Literal':
          if ('regex' in n || 'bigint' in n) fail(n, 'unsupported literal')
          if (n.value === null) return ['null']
          if (typeof n.value === 'string' && n.value.isWellFormed()) return ['str', n.value]
          if (typeof n.value === 'boolean') return ['bool', n.value]
          if (typeof n.value === 'number' && Number.isFinite(n.value)) return ['num', n.value]
          return fail(n, 'unsupported literal')
        case 'UpdateExpression':
          return assignment(n)
        case 'Identifier': {
          const ref = lookup(n.name)
          if (ref?.pending) fail(n, 'binding used before initialization')
          if (ref) return load(ref)
          const binding = names.get(n.name)
          if (binding?.kind === 'fn') return ['named', binding.id, binding.n.params.length]
          if (binding?.kind === 'value') return ['global', binding.id]
          if (n.name === 'undefined' && !binding) return ['undefined']
          if (!binding && (n.name === 'NaN' || n.name === 'Infinity')) return ['special', n.name]
          return fail(n, `unknown binding ${n.name}`)
        }
        case 'TSAsExpression':
        case 'TSSatisfiesExpression':
        case 'TSNonNullExpression':
        case 'TSTypeAssertion':
        case 'ParenthesizedExpression':
          return expr(n.expression)
        case 'UnaryExpression':
          if (!['!', '-', '+'].includes(n.operator)) fail(n, `unsupported unary ${n.operator}`)
          return [n.operator === '-' ? 'neg' : n.operator === '+' ? 'pos' : '!', expr(n.argument)]
        case 'BinaryExpression':
          if (!['+', '-', '*', '/', '%', '<', '<=', '>', '>=', '===', '!=='].includes(n.operator))
            fail(n, `unsupported operator ${n.operator}`)
          return [n.operator, expr(n.left), expr(n.right)]
        case 'ConditionalExpression':
          return ['?:', expr(n.test), expr(n.consequent), expr(n.alternate)]
        case 'ArrayExpression':
          if (n.elements.some((e) => !e || e.type === 'SpreadElement'))
            fail(n, 'expected dense array')
          return ['array', ...n.elements.map(expr)]
        case 'ObjectExpression': {
          const keys = new Set<string>()
          const pairs: IR[] = []
          for (const p of n.properties) {
            if (p.type !== 'Property' || p.method || p.computed || p.kind !== 'init')
              fail(p, 'expected plain data property')
            const key =
              p.key.type === 'Identifier'
                ? p.key.name
                : p.key.type === 'Literal'
                  ? p.key.value
                  : null
            if (
              typeof key !== 'string' ||
              !key.isWellFormed() ||
              key === '__proto__' ||
              keys.has(key)
            )
              fail(p, 'expected unique string key without __proto__')
            keys.add(key)
            pairs.push(['str', key], expr(p.value))
          }
          return ['object', ...pairs]
        }
        case 'MemberExpression': {
          const obj = n.object
          if (builtin(obj, 'Math') && !n.computed && n.property.type === 'Identifier') {
            const value = mathConstants.get(n.property.name)
            if (value === undefined) fail(n, 'unsupported Math member')
            return ['num', value]
          }
          const b = namespace(n)
          if (b?.kind === 'fn') return ['named', b.id, b.n.params.length]
          if (b?.kind === 'value') return ['global', b.id]
          if (
            obj.type === 'MemberExpression' &&
            obj.object.type === 'Identifier' &&
            obj.object.name === 'process' &&
            !lookup('process') &&
            !names.has('process') &&
            !obj.computed &&
            obj.property.name === 'argv' &&
            n.computed &&
            n.property.type === 'Literal' &&
            typeof n.property.value === 'number' &&
            Number.isSafeInteger(n.property.value) &&
            n.property.value >= 2
          )
            return ['argv', n.property.value - 1]
          return ['get', ...member(n)]
        }
        case 'CallExpression': {
          const c = n.callee
          if (
            c.type === 'MemberExpression' &&
            !c.computed &&
            c.object.type === 'Identifier' &&
            c.object.name === 'console' &&
            !lookup('console') &&
            !names.has('console') &&
            c.property.name === 'log'
          )
            return ['log', ...n.arguments.map(expr)]
          const ns = c.type === 'MemberExpression' ? namespace(c) : undefined
          if (
            !ns &&
            c.type === 'MemberExpression' &&
            !c.computed &&
            c.property.type === 'Identifier'
          ) {
            const name = c.property.name
            if (builtin(c.object, 'Math')) {
              if (!mathCalls.has(name)) fail(n, `unsupported Math.${name}`)
              return ['math', name, ...n.arguments.map(expr)]
            }
            if (builtin(c.object, 'Array') && name === 'isArray')
              return ['isArray', ...n.arguments.map(expr)]
            if (!methods.has(name)) fail(n, `unsupported method .${name}`)
            if (noArc && (name === 'push' || name === 'pop')) fail(n, 'array mutation requires ARC')
            return ['method', name, expr(c.object), ...n.arguments.map(expr)]
          }
          const fn =
            c.type === 'MemberExpression'
              ? ns
              : c.type === 'Identifier' && !lookup(c.name)
                ? names.get(c.name)
                : undefined
          if (fn?.kind !== 'fn') {
            if (c.type === 'Identifier' && !lookup(c.name) && !names.has(c.name))
              fail(n, `unsupported call ${c.name}`)
            return ['invoke', expr(c), ...n.arguments.map(expr)]
          }
          return ['call', fn.id, ...n.arguments.map(expr)]
        }
        default:
          fail(n)
      }
    }
    function effect(n: Node): IR {
      return n.type === 'AssignmentExpression' ? assignment(n) : ['discard', expr(n)]
    }
    function assignment(
      n: Extract<Node, { type: 'AssignmentExpression' | 'UpdateExpression' }>,
    ): IR {
      const target = n.type === 'UpdateExpression' ? n.argument : n.left
      if (target.type === 'MemberExpression') {
        if (namespace(target)) fail(target, 'cannot write to a module namespace')
        if (noArc) fail(target, 'property writes require ARC')
        if (n.operator !== '=') fail(n, 'only simple property assignment supported')
        return ['write', ...member(target), expr(n.right)]
      }
      if (target.type !== 'Identifier') fail(target)
      const ref = lookup(target.name)
      const b = names.get(target.name)
      const globalSlot =
        b?.kind === 'value' && b.mutable && unit.own.has(target.name) ? b.id : undefined
      if (ref?.pending || ref?.constant || (!ref && globalSlot === undefined))
        fail(target, 'expected a mutable local')
      const op = n.operator
      if (n.type === 'UpdateExpression') {
        if (!ref) {
          if (globalSlot === undefined) fail(target)
          return ['stepGlobal', globalSlot, op === '++', n.prefix]
        }
        ref.state.written = true
        const step: IR = ['stepLocal', ref.slot, op === '++', n.prefix]
        fixups.push(() => {
          if (ref.state.captured && !noArc) step.splice(0, 2, 'stepCell', raw(ref))
        })
        return step
      }
      if (!['=', '+=', '-=', '*=', '/=', '%='].includes(op)) fail(n, `unsupported assignment ${op}`)
      const rhs = expr(n.right)
      if (ref) {
        ref.state.written = true
        const value: IR = op === '=' ? rhs : [op[0], load(ref), rhs]
        const store: IR = ['set', ref.slot, value]
        fixups.push(() => {
          if (ref.state.captured && !noArc) store.splice(0, 3, 'write', raw(ref), ['num', 0], value)
        })
        return store
      }
      if (globalSlot === undefined) fail(target)
      return ['globalSet', globalSlot, op === '=' ? rhs : [op[0], ['global', globalSlot], rhs]]
    }
    function scoped(cb: () => IR[]): IR[] {
      scopes.push(new Map())
      const result = cb()
      scopes.pop()
      return result
    }
    function block(n: Stmt): IR {
      return ['block', ...statement(n)]
    }
    function statement(n: Stmt): IR[] {
      switch (n.type) {
        case 'ExportDefaultDeclaration': {
          const d = n.declaration
          if (d.type === 'Identifier' && names.get(d.name)?.kind === 'fn') return []
          const b = names.get('#default')
          if (b?.kind !== 'value') fail(n)
          return [['globalInit', b.id, expr(d)]]
        }
        case 'EmptyStatement':
          return []
        case 'BlockStatement':
          return scoped(() => [['block', ...sequence(n.body)]])
        case 'VariableDeclaration':
          if (!['const', 'let'].includes(n.kind) || n.declare)
            fail(n, 'only const and let supported')
          return n.declarations.map((d) => {
            if (d.id.type !== 'Identifier') fail(d.id)
            const init: IR = d.init ? expr(d.init) : ['undefined']
            current().delete(d.id.name)
            if (moduleScope()) {
              const b = names.get(d.id.name)
              if (b?.kind !== 'value') fail(d)
              return ['globalInit', b.id, init]
            }
            const ref = declare(d.id, n.kind === 'const')
            const decl: IR = ['init', ref.slot, init]
            fixups.push(() => {
              if (ref.state.captured && !ref.constant && !noArc) decl[2] = ['array', init]
            })
            return decl
          })
        case 'ExpressionStatement':
          return [effect(n.expression)]
        case 'ReturnStatement':
          return [['return', n.argument ? expr(n.argument) : ['undefined']]]
        case 'IfStatement': {
          const parts: IR = ['if', expr(n.test), block(n.consequent)]
          if (n.alternate) parts.push(block(n.alternate))
          return [parts]
        }
        case 'WhileStatement':
          return [['while', expr(n.test), block(n.body)]]
        case 'ForStatement':
          return scoped(() => {
            const init = !n.init
              ? []
              : n.init.type === 'VariableDeclaration'
                ? sequence([n.init])
                : [effect(n.init)]
            const loop = block(n.body)
            // Each for-let iteration gets a fresh binding before the update.
            for (const ref of current().values()) {
              if (!ref.pending && !ref.constant && ref.state.captured && !noArc)
                loop.push(['set', ref.slot, ['array', load(ref)]])
            }
            if (n.update) loop.push(effect(n.update))
            return [['block', ...init, ['while', n.test ? expr(n.test) : ['bool', true], loop]]]
          })
        default:
          fail(n)
      }
    }
    function sequence(nodes: Stmt[]) {
      for (const n of nodes)
        if (n.type === 'VariableDeclaration') {
          for (const d of n.declarations) {
            if (d.id.type !== 'Identifier') fail(d.id)
            const name = d.id.name
            if (current().has(name)) fail(d, `duplicate binding ${name}`)
            current().set(name, { pending: true })
          }
        }
      return nodes.flatMap(statement)
    }
    const code: IR[] = Array.isArray(body) ? sequence(body) : [['return', expr(body)]]
    for (const finish of fixups) finish()
    for (const ref of parameters)
      if (ref.state.captured && !noArc) code.unshift(['set', ref.slot, ['array', raw(ref)]])
    return [params.length, count, code]
  }
  // Keep every module initializer in dependency order. Only omit function
  // bodies unreachable from their calls. Even unused code is validated first.
  const entry: Compiled = [0, 0, []]
  for (const unit of graph.units) {
    const [, slots, body] = compile(unit, [], unit.body, true)
    entry[1] = Math.max(entry[1], slots)
    entry[2].push(['block', ...body])
    for (const { id, n } of unit.functions) all[id] = compile(unit, n.params, n.body?.body ?? [])
  }
  const functions = [entry]
  const ids = new Map<number, number>()
  function rewrite(ir: IR) {
    if (['call', 'named', 'closure'].includes(ir[0]) && typeof ir[1] === 'number') {
      const old = ir[1]
      const id = ids.get(old) ?? functions.length
      if (!ids.has(old)) {
        ids.set(old, id)
        functions.push(all[old])
      }
      ir[1] = id
    }
    for (const item of ir) if (Array.isArray(item)) rewrite(item)
  }
  for (const fn of functions) for (const stmt of fn[2]) rewrite(stmt)
  return {
    functions,
    globals: graph.globals,
    modules: graph.units.length,
    removed: nextId - ids.size,
  }
}
