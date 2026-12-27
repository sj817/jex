import type { MemberExpression, Node, Function as OxcFunction } from 'oxc-parser'
import { bindings, link, type Stmt, type Unit } from './modules.ts'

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
type Field = import('oxc-parser').PropertyDefinition
type ClassScope = {
  slot: number
  derived: boolean
  kind: 'ctor' | 'method' | 'fields'
  fields?: Field[]
}
function callbackArity(params: OxcFunction['params']) {
  return params.at(-1)?.type === 'RestElement' ? 4 : params.length
}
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
const jsonCalls = new Set(['parse', 'stringify'])
const objectCalls = new Set(['keys', 'values', 'entries', 'fromEntries', 'assign', 'hasOwn', 'is'])
const arrayCalls = new Set(['isArray', 'from', 'of'])
const collectionMutations = new Set(['set', 'add', 'delete', 'clear'])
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
  'set',
  'get',
  'has',
  'delete',
  'clear',
  'add',
  'keys',
  'values',
  'entries',
  'next',
])
// This bridge only handles syntax and names. Source identifiers never become Zig text.
export function lower(file: string, source?: string, { noArc = false } = {}) {
  const graph = link(file, source)
  let control = false
  let exceptions = false
  const classMethods = new Set<string>()
  for (const module of graph.units)
    for (const n of module.body)
      if (n.type === 'ClassDeclaration')
        for (const m of n.body.body)
          if (m.type === 'MethodDefinition' && m.key.type === 'Identifier')
            classMethods.add(m.key.name)
  const all: Compiled[] = []
  let nextId = graph.functions
  function raw(ref: Local): IR {
    if (ref.slot === -1) return ['receiver']
    return [ref.env ? 'env' : 'local', ref.slot]
  }
  function compile(
    unit: Unit,
    params: OxcFunction['params'],
    body: Stmt[] | Node,
    top = false,
    outer?: (name: string) => Slot | undefined,
    captures: IR[] = [],
    home?: ClassScope,
  ): Compiled {
    const fail: Unit['fail'] = unit.fail
    const names = unit.names
    const moduleScope = () => top && scopes.length === 1
    const fixed = params.length - Number(params.at(-1)?.type === 'RestElement')
    let count = 0
    const scopes = [new Map<string, Slot>()]
    const current = () => scopes[scopes.length - 1]
    let ready = !(home?.kind === 'ctor' && home.derived)
    if (home)
      current().set('#this', {
        slot: -1,
        constant: true,
        state: { captured: false, written: false },
      })
    const captured = new Map<string, Local>()
    const fixups: (() => void)[] = []
    const lookup = (name: string): Slot | undefined => {
      if (name === '#this' && !ready) fail(unit.body[0], 'this before super()')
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
    function reserve(pattern: Node) {
      for (const { name } of bindings(pattern)) {
        if (current().has(name)) fail(pattern, `duplicate binding ${name}`)
        current().set(name, { pending: true })
      }
    }
    function bind(n: Node, value: IR, kind: 'const' | 'let' | 'assign'): IR[] {
      if (n.type === 'AssignmentPattern')
        return bind(n.left, ['lazy', 'default', value, expr(n.right)], kind)
      if (n.type === 'Identifier') {
        if (kind === 'assign') return [storeBinding(n, value)]
        current().delete(n.name)
        if (moduleScope()) {
          const b = names.get(n.name)
          if (b?.kind !== 'value') fail(n)
          return [['globalInit', b.id, value]]
        }
        const ref = declare(n, kind === 'const')
        const decl: IR = ['init', ref.slot, value]
        fixups.push(() => {
          if (ref.state.captured && !ref.constant && !noArc) decl[2] = ['array', value]
        })
        return [decl]
      }
      if (n.type !== 'ArrayPattern' && n.type !== 'ObjectPattern') fail(n, 'unsupported binding')
      const slot = count++
      const base: IR = ['local', slot]
      const code: IR[] = [
        ['init', slot, [n.type === 'ArrayPattern' ? 'asArray' : 'asObject', value]],
      ]
      if (n.type === 'ArrayPattern') {
        n.elements.forEach((e, i) => {
          if (!e) return
          if (e.type === 'RestElement')
            code.push(...bind(e.argument, ['method', 'slice', base, ['num', i]], kind))
          else code.push(...bind(e, ['get', base, ['num', i]], kind))
        })
      } else {
        const keys: IR[] = []
        for (const p of n.properties) {
          if (p.type === 'RestElement') {
            code.push(...bind(p.argument, ['omit', base, ...keys], kind))
            continue
          }
          if (p.computed) fail(p, 'computed pattern key')
          const key =
            p.key.type === 'Identifier' ? p.key.name : p.key.type === 'Literal' ? p.key.value : null
          if (typeof key !== 'string' || !key.isWellFormed()) fail(p, 'expected string key')
          keys.push(['str', key])
          code.push(...bind(p.value, ['get', base, ['str', key]], kind))
        }
      }
      code.push(['set', slot, ['undefined']])
      return code
    }
    const replacements = new Map<Node, IR>()
    function chain(root: Node): IR {
      const steps: Node[] = []
      let cursor = root
      while (cursor.type === 'MemberExpression' || cursor.type === 'CallExpression') {
        if (cursor.optional)
          steps.unshift(cursor.type === 'MemberExpression' ? cursor.object : cursor.callee)
        cursor = cursor.type === 'MemberExpression' ? cursor.object : cursor.callee
      }
      function next(i: number): IR {
        const base = steps[i]
        if (!base) return expr(root)
        const value = expr(base)
        const slot = count++
        replacements.set(base, ['local', slot])
        const result = next(i + 1)
        replacements.delete(base)
        return ['guard', slot, value, result]
      }
      return next(0)
    }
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
      if (n.property.type === 'PrivateIdentifier') fail(n)
      return [expr(n.object), n.computed ? expr(n.property) : ['str', n.property.name]]
    }
    function classDeclaration(n: import('oxc-parser').Class): IR[] {
      if (!moduleScope() || !n.id || n.abstract || n.declare || n.decorators?.length)
        fail(n, 'expected concrete module class')
      const binding = names.get(n.id.name)
      if (binding?.kind !== 'value') fail(n)
      const slot = binding.id
      const derived = !!n.superClass
      if (
        n.superClass &&
        n.superClass.type !== 'Identifier' &&
        n.superClass.type !== 'MemberExpression'
      )
        fail(n, 'expected named superclass')
      const definition: IR = [
        'class',
        slot,
        n.superClass ? expr(n.superClass) : ['undefined'],
        derived,
      ]
      const fields: Field[] = []
      const statics: Field[] = []
      const seen = new Set<string>()
      for (const m of n.body.body) {
        if (
          (m.type !== 'MethodDefinition' && m.type !== 'PropertyDefinition') ||
          m.computed ||
          m.key.type !== 'Identifier' ||
          m.decorators?.length
        )
          fail(m, 'expected public class member with a static name')
        const key = m.key.name
        const label = (m.static ? 'static:' : 'instance:') + key
        if (seen.has(label) || key === '__proto__') fail(m, 'duplicate or unsupported member')
        seen.add(label)
        if (m.type === 'PropertyDefinition') {
          if (m.declare) continue
          const dest = m.static ? statics : fields
          dest.push(m)
          continue
        }
        if (!('kind' in m)) fail(m, 'expected class method')
        const fn = m.value
        if (
          (m.kind !== 'constructor' && m.kind !== 'method') ||
          fn.async ||
          fn.generator ||
          !fn.body
        )
          fail(m, 'expected synchronous method')
        const ctor = m.kind === 'constructor'
        const id = ++nextId
        all[id] = compile(unit, fn.params, fn.body.body, false, undefined, [], {
          slot,
          derived,
          kind: ctor ? 'ctor' : 'method',
        })
        definition.push([
          'member',
          ctor ? 'ctor' : m.static ? 'static_method' : 'method',
          ['str', key],
          ['named', id, callbackArity(fn.params)],
        ])
      }
      for (const list of [fields, statics]) {
        if (!list.length) continue
        const id = ++nextId
        all[id] = compile(unit, [], [], false, undefined, [], {
          slot,
          derived,
          kind: 'fields',
          fields: list,
        })
        definition.push([
          'member',
          list === fields ? 'fields' : 'statics',
          ['str', ''],
          ['named', id, 0],
        ])
      }
      return [
        ['globalInit', slot, definition],
        ['initialize', slot],
      ]
    }
    function expr(n: Node | null): IR {
      if (!n) throw Error('missing expression')
      const replacement = replacements.get(n)
      if (replacement) return replacement
      switch (n.type) {
        case 'ThisExpression': {
          const self = lookup('#this')
          if (!self || self.pending) fail(n, 'this requires a class method')
          return load(self)
        }
        case 'NewExpression':
          if (builtin(n.callee, 'Error')) return makeError(n.arguments, n)
          if (builtin(n.callee, 'Map')) {
            if (n.arguments.length) control = exceptions = true
            return ['builtin', 'mapNew', ...n.arguments.map(expr)]
          }
          if (builtin(n.callee, 'Set')) {
            if (n.arguments.length) control = exceptions = true
            return ['builtin', 'setNew', ...n.arguments.map(expr)]
          }
          return [
            'invoke',
            ['target', 'construct', 0, expr(n.callee), ['str', '']],
            ...n.arguments.map(expr),
          ]
        case 'ChainExpression':
          return chain(n.expression)
        case 'LogicalExpression':
          return ['lazy', n.operator, expr(n.left), expr(n.right)]
        case 'SpreadElement':
          return ['spread', expr(n.argument)]
        case 'TemplateLiteral': {
          let result: IR = ['str', '']
          for (const [i, q] of n.quasis.entries()) {
            if (!q.value.cooked?.isWellFormed()) fail(q, 'invalid template literal')
            if (i) result = ['+', result, expr(n.expressions[i - 1])]
            if (q.value.cooked) result = ['+', result, ['str', q.value.cooked]]
          }
          return result
        }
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
            n.type === 'ArrowFunctionExpression'
              ? lookup
              : (name) => (name === '#this' ? undefined : lookup(name)),
            values,
          )
          return ['closure', id, callbackArity(n.params), ...values]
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
          if (binding?.kind === 'fn') return ['named', binding.id, callbackArity(binding.n.params)]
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
          if (n.operator === 'typeof') {
            const x = n.argument
            if (x.type === 'Identifier' && !lookup(x.name) && !names.has(x.name)) {
              if (['Error', 'Array', 'Map', 'Set', 'Object'].includes(x.name))
                return ['str', 'function']
              if (['Math', 'JSON', 'console', 'process'].includes(x.name)) return ['str', 'object']
              if (!['Infinity', 'NaN'].includes(x.name)) return ['str', 'undefined']
            }
            return ['typeof', expr(x)]
          }
          if (n.operator === 'void') return ['void', expr(n.argument)]
          if (!['!', '-', '+'].includes(n.operator)) fail(n, `unsupported unary ${n.operator}`)
          return [n.operator === '-' ? 'neg' : n.operator === '+' ? 'pos' : '!', expr(n.argument)]
        case 'BinaryExpression':
          if (n.operator === 'instanceof') {
            if (builtin(n.right, 'Error')) return ['isError', expr(n.left)]
            if (builtin(n.right, 'Map')) return ['isKind', 'map', expr(n.left)]
            if (builtin(n.right, 'Set')) return ['isKind', 'set', expr(n.left)]
            if (builtin(n.right, 'Array')) return ['isKind', 'array', expr(n.left)]
            if (builtin(n.right, 'Object')) return ['isObjectInstance', expr(n.left)]
            return ['instance', expr(n.left), expr(n.right)]
          }
          if (!['+', '-', '*', '/', '%', '<', '<=', '>', '>=', '===', '!=='].includes(n.operator))
            fail(n, `unsupported operator ${n.operator}`)
          return [n.operator, expr(n.left), expr(n.right)]
        case 'ConditionalExpression':
          return ['?:', expr(n.test), expr(n.consequent), expr(n.alternate)]
        case 'ArrayExpression':
          if (n.elements.some((e) => !e)) fail(n, 'expected dense array')
          return ['array', ...n.elements.map(expr)]
        case 'ObjectExpression': {
          const keys = new Set<string>()
          const pairs: IR[] = []
          for (const p of n.properties) {
            if (p.type === 'SpreadElement') {
              pairs.push(expr(p))
              continue
            }
            if (p.type !== 'Property' || p.method || p.computed || p.kind !== 'init')
              fail(p, 'expected plain data property')
            const rawKey =
              p.key.type === 'Identifier'
                ? p.key.name
                : p.key.type === 'Literal'
                  ? p.key.value
                  : null
            const key =
              typeof rawKey === 'number' && Number.isFinite(rawKey) ? String(rawKey) : rawKey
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
          if (b?.kind === 'fn') return ['named', b.id, callbackArity(b.n.params)]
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
          if (builtin(c, 'Error')) return makeError(n.arguments, n)
          if (builtin(c, 'Map')) fail(n, 'Map requires new')
          if (builtin(c, 'Set')) fail(n, 'Set requires new')
          if (c.type === 'MemberExpression' && c.object.type === 'Super') {
            if (!home?.derived || !ready || c.computed || c.property.type !== 'Identifier')
              fail(c, 'expected super.method()')
            return [
              'invoke',
              ['target', 'parent_method', home.slot, ['receiver'], ['str', c.property.name]],
              ...n.arguments.map(expr),
            ]
          }
          if (replacements.has(c)) return ['invoke', expr(c), ...n.arguments.map(expr)]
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
            if (builtin(c.object, 'JSON')) {
              if (!jsonCalls.has(name)) fail(n, `unsupported JSON.${name}`)
              control = exceptions = true
              return ['builtin', `json_${name}`, ...n.arguments.map(expr)]
            }
            if (builtin(c.object, 'Object')) {
              if (!objectCalls.has(name)) fail(n, `unsupported Object.${name}`)
              if (
                noArc &&
                name === 'assign' &&
                !(n.arguments.length > 0 && n.arguments[0].type === 'ObjectExpression')
              )
                fail(n, 'Object.assign mutation requires ARC')
              if (name !== 'is') control = exceptions = true
              return ['builtin', `object_${name}`, ...n.arguments.map(expr)]
            }
            if (builtin(c.object, 'Array')) {
              if (!arrayCalls.has(name)) fail(n, `unsupported Array.${name}`)
              if (name === 'isArray') return ['isArray', ...n.arguments.map(expr)]
              if (name === 'from') control = exceptions = true
              return ['builtin', `array_${name}`, ...n.arguments.map(expr)]
            }
            if (!methods.has(name) && !classMethods.has(name)) {
              if (c.optional) return ['invoke', expr(c), ...n.arguments.map(expr)]
              fail(n, `unsupported method .${name}`)
            }
            if (noArc && !classMethods.has(name)) {
              if (name === 'push' || name === 'pop') fail(n, 'array mutation requires ARC')
              if (collectionMutations.has(name)) fail(n, 'collection mutation requires ARC')
              if (name === 'next') fail(n, 'iterator mutation requires ARC')
            }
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
    function makeError(args: Node[], site: Node): IR {
      if (args.length > 1 || args[0]?.type === 'SpreadElement')
        fail(site, 'Error accepts one message')
      return ['errorObject', args.length ? expr(args[0]) : ['undefined']]
    }
    function effect(n: Node): IR {
      if (n.type === 'ParenthesizedExpression') return effect(n.expression)
      if (
        n.type === 'AssignmentExpression' &&
        n.operator === '=' &&
        (n.left.type === 'ArrayPattern' || n.left.type === 'ObjectPattern')
      )
        return ['block', ...bind(n.left, expr(n.right), 'assign')]
      return n.type === 'AssignmentExpression' ? assignment(n) : ['discard', expr(n)]
    }
    function storeBinding(target: Extract<Node, { type: 'Identifier' }>, value: IR): IR {
      const ref = lookup(target.name)
      const b = names.get(target.name)
      if (!ref && b?.kind === 'value' && b.mutable && unit.own.has(target.name))
        return ['globalSet', b.id, value]
      if (!ref || ref.pending || ref.constant) fail(target, 'expected a mutable local')
      ref.state.written = true
      const store: IR = ['set', ref.slot, value]
      fixups.push(() => {
        if (ref.state.captured && !noArc) store.splice(0, 3, 'write', raw(ref), ['num', 0], value)
      })
      return store
    }
    function assignment(
      n: Extract<Node, { type: 'AssignmentExpression' | 'UpdateExpression' }>,
    ): IR {
      const target = n.type === 'UpdateExpression' ? n.argument : n.left
      if (target.type === 'MemberExpression') {
        if (namespace(target)) fail(target, 'cannot write to a module namespace')
        const field =
          !target.computed && target.property.type === 'Identifier'
            ? target.property.name
            : undefined
        const own = target.object.type === 'ThisExpression' && field !== undefined
        if (own && home?.kind === 'ctor' && ready && n.operator === '=')
          return ['define', ['str', field], expr(n.right)]
        if (noArc) fail(target, 'property writes require ARC')
        if (n.type === 'UpdateExpression' && field !== undefined)
          return ['stepField', expr(target.object), ['str', field], n.operator === '++', n.prefix]
        if (
          field !== undefined &&
          ['+=', '-=', '*=', '/=', '%='].includes(n.operator) &&
          n.type === 'AssignmentExpression'
        ) {
          // Keep the original receiver even if the right operand rebinds it.
          const slot = count++
          const base: IR = ['local', slot]
          const key: IR = ['str', field]
          return [
            'block',
            ['init', slot, expr(target.object)],
            ['write', base, key, [n.operator[0], ['get', base, key], expr(n.right)]],
          ]
        }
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
      return storeBinding(target, op === '=' ? rhs : [op[0], expr(target), rhs])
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
        case 'ThrowStatement':
          control = exceptions = true
          return [['throw', expr(n.argument)]]
        case 'TryStatement': {
          control = true
          const body = block(n.block)
          const handler = n.handler
          const caught: IR = handler
            ? scoped(() => {
                const param = handler.param
                if (param) reserve(param)
                const init: IR[] = param
                  ? bind(param, ['caught'], 'let')
                  : [['discard', ['caught']]]
                return [['block', ...init, block(handler.body)]]
              })[0]
            : ['none']
          return [['try', body, caught, n.finalizer ? block(n.finalizer) : ['none']]]
        }
        case 'BreakStatement':
        case 'ContinueStatement':
          if (n.label) fail(n, 'labels are not supported')
          control = true
          return [[n.type === 'BreakStatement' ? 'stop' : 'next']]
        case 'DoWhileStatement':
          control = true
          return [['do', expr(n.test), block(n.body)]]
        case 'SwitchStatement': {
          control = true
          const branches: IR = ['switch', expr(n.discriminant)]
          for (const c of n.cases) {
            for (const s of c.consequent)
              if (s.type === 'VariableDeclaration') fail(s, 'wrap case declarations in a block')
            branches.push([
              'case',
              c.test ? expr(c.test) : ['none'],
              ['block', ...sequence(c.consequent)],
            ])
          }
          return [branches]
        }
        case 'ClassDeclaration':
          return classDeclaration(n)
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
          return n.declarations.flatMap((d) =>
            bind(d.id, d.init ? expr(d.init) : ['undefined'], n.kind === 'const' ? 'const' : 'let'),
          )
        case 'ForOfStatement':
          return scoped(() => {
            const left = n.left
            if (
              n.await ||
              left.type !== 'VariableDeclaration' ||
              (left.kind !== 'const' && left.kind !== 'let')
            )
              fail(n, 'expected for-of with let or const')
            const pattern = left.declarations[0].id
            reserve(pattern)
            const source = expr(n.right)
            const slot = count++
            return [
              [
                'each',
                slot,
                source,
                ['block', ...bind(pattern, ['local', slot], left.kind), block(n.body)],
              ],
            ]
          })
        case 'ExpressionStatement':
          return [effect(n.expression)]
        case 'ReturnStatement':
          if (home?.kind === 'ctor' && n.argument) fail(n, 'constructor return value')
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
            const update: IR = ['block']
            // Each for-let iteration gets a fresh binding before the update.
            for (const ref of current().values()) {
              if (!ref.pending && !ref.constant && ref.state.captured && !noArc)
                update.push(['set', ref.slot, ['array', load(ref)]])
            }
            if (n.update) update.push(effect(n.update))
            return [
              ['block', ...init, ['while', n.test ? expr(n.test) : ['bool', true], loop, update]],
            ]
          })
        default:
          fail(n)
      }
    }
    function sequence(nodes: Stmt[]) {
      for (const n of nodes)
        if (n.type === 'VariableDeclaration') {
          for (const d of n.declarations) {
            reserve(d.id)
          }
        }
      return nodes.flatMap(statement)
    }
    params.forEach(reserve)
    const code: IR[] = params.flatMap((p, i) =>
      p.type === 'RestElement'
        ? bind(p.argument, ['rest', i], 'let')
        : bind(p, ['parameter', i], 'let'),
    )
    for (const f of home?.fields ?? []) {
      if (f.key.type !== 'Identifier') fail(f)
      code.push(['define', ['str', f.key.name], f.value ? expr(f.value) : ['undefined']])
    }
    if (Array.isArray(body) && !ready && home) {
      const first = body[0]
      if (
        first?.type !== 'ExpressionStatement' ||
        first.expression.type !== 'CallExpression' ||
        first.expression.callee.type !== 'Super'
      )
        fail(first ?? unit.body[0], 'derived constructor must start with super()')
      code.push([
        'discard',
        [
          'invoke',
          ['target', 'base', home.slot, ['undefined'], ['str', '']],
          ...first.expression.arguments.map(expr),
        ],
      ])
      ready = true
      body = body.slice(1)
    }
    if (Array.isArray(body)) code.push(...sequence(body))
    else code.push(['return', expr(body)])
    for (const finish of fixups) finish()
    return [fixed, count, code]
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
    control,
    exceptions,
    globals: graph.globals,
    modules: graph.units.length,
    removed: nextId - ids.size,
  }
}
