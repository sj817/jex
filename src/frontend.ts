import {
  type Directive,
  type MemberExpression,
  type Node,
  type Function as OxcFunction,
  parseSync,
  type Statement,
} from 'oxc-parser'

type IR = [string, ...(number | boolean | string | IR)[]]
type Slot = { pending: true } | { pending?: false; slot: number; constant: boolean }
type Stmt = Statement | Directive
type Compiled = [number, number, IR[]]
// This bridge only handles syntax and names. Source identifiers never become Zig text.
export function lower(file: string, source: string, { noArc = false } = {}) {
  function fail(n: { start?: number; type?: string }, msg = n.type): never {
    const lines = source.slice(0, n?.start ?? 0).split('\n')
    throw Error(`${file}:${lines.length}:${lines[lines.length - 1].length + 1}  ${msg}`)
  }
  const ast = parseSync(file, source, { showSemanticErrors: true })
  if (ast.errors.length) {
    const err = ast.errors[0]
    fail({ start: err.labels?.[0]?.start }, err.message)
  }
  const functions = new Map<string, { id: number; n: OxcFunction }>()
  const main: Stmt[] = []
  for (const n of ast.program.body) {
    if (['TSInterfaceDeclaration', 'TSTypeAliasDeclaration'].includes(n.type)) continue
    if (n.type !== 'FunctionDeclaration') {
      main.push(n)
      continue
    }
    if (n.async || n.generator || !n.id || !n.body) fail(n, 'expected a synchronous named function')
    if (functions.has(n.id.name)) fail(n, 'duplicate function')
    functions.set(n.id.name, { id: functions.size + 1, n })
  }

  const globals = new Set(
    main
      .filter((n) => n.type === 'VariableDeclaration')
      .flatMap((n) => n.declarations.map((d) => (d.id.type === 'Identifier' ? d.id.name : ''))),
  )
  function compile(params: OxcFunction['params'], body: Stmt[]): Compiled {
    let count = 0
    const scopes = [new Map<string, Slot>()]
    const current = () => scopes[scopes.length - 1]
    const lookup = (name: string) => scopes.findLast((s) => s.has(name))?.get(name)
    function declare(n: Node, constant: boolean) {
      if (
        n.type !== 'Identifier' ||
        ('optional' in n && n.optional) ||
        ('decorators' in n && n.decorators?.length)
      )
        fail(n, 'expected a plain identifier')
      if (current().has(n.name)) fail(n, `duplicate binding ${n.name}`)
      const slot = count++
      current().set(n.name, { slot, constant })
      return slot
    }
    for (const p of params) declare(p, false)

    function member(n: MemberExpression): [IR, IR] {
      if (n.optional || n.property.type === 'PrivateIdentifier') fail(n)
      return [expr(n.object), n.computed ? expr(n.property) : ['str', n.property.name]]
    }
    function expr(n: Node | null): IR {
      if (!n) throw Error('missing expression')
      switch (n.type) {
        case 'Literal':
          if ('regex' in n || 'bigint' in n) fail(n, 'unsupported literal')
          if (n.value === null) return ['null']
          if (typeof n.value === 'string' && n.value.isWellFormed()) return ['str', n.value]
          if (typeof n.value === 'boolean') return ['bool', n.value]
          if (typeof n.value === 'number' && Number.isFinite(n.value)) return ['num', n.value]
          return fail(n, 'unsupported literal')
        case 'Identifier': {
          const ref = lookup(n.name)
          if (ref?.pending) fail(n, 'binding used before initialization')
          if (ref) return ['local', ref.slot]
          if (n.name === 'undefined' && !globals.has(n.name) && !functions.has(n.name))
            return ['undefined']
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
          if (
            obj.type === 'MemberExpression' &&
            obj.object.type === 'Identifier' &&
            obj.object.name === 'process' &&
            !lookup('process') &&
            !globals.has('process') &&
            !functions.has('process') &&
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
            !globals.has('console') &&
            !functions.has('console') &&
            c.property.name === 'log'
          )
            return ['log', ...n.arguments.map(expr)]
          if (c.type !== 'Identifier' || lookup(c.name)) fail(n, 'only direct calls supported')
          const fn = functions.get(c.name)
          if (!fn) fail(n, `unsupported call ${c.name}`)
          if (fn.n.params.length !== n.arguments.length)
            fail(n, `expected ${fn.n.params.length} arguments`)
          return ['call', fn.id, ...n.arguments.map(expr)]
        }
        default:
          fail(n)
      }
    }
    function effect(n: Node): IR {
      if (n.type !== 'UpdateExpression' && n.type !== 'AssignmentExpression')
        return ['discard', expr(n)]
      const target = n.type === 'UpdateExpression' ? n.argument : n.left
      if (target.type === 'MemberExpression') {
        if (noArc) fail(target, 'property writes require ARC')
        if (n.operator !== '=') fail(n, 'only simple property assignment supported')
        return ['write', ...member(target), expr(n.right)]
      }
      if (target.type !== 'Identifier') fail(target)
      const ref = lookup(target.name)
      if (!ref || ref.pending || ref.constant) fail(target, 'expected a mutable local')
      const op = n.operator
      if (!['=', '++', '--', '+=', '-=', '*=', '/=', '%='].includes(op))
        fail(n, `unsupported assignment ${op}`)
      const rhs: IR = n.type === 'AssignmentExpression' ? expr(n.right) : ['num', 1]
      return ['set', ref.slot, op === '=' ? rhs : [op[0], ['local', ref.slot], rhs]]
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
            return ['init', declare(d.id, n.kind === 'const'), init]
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
    const code = sequence(body)
    return [params.length, count, code]
  }
  return [
    compile([], main),
    ...Array.from(functions.values(), ({ n }) => compile(n.params, n.body?.body ?? [])),
  ]
}
