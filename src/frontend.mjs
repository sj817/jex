import { parseSync } from 'oxc-parser'

// This bridge only handles syntax and names. Source identifiers never become Zig text.
export function lower(file, source, { noArc = false } = {}) {
  function fail(n, msg = n.type) {
    const lines = source.slice(0, n?.start ?? 0).split('\n')
    throw Error(file + ':' + lines.length + ':' + (lines.at(-1).length + 1) + '  ' + msg)
  }
  const ast = parseSync(file, source, { showSemanticErrors: true })
  if (ast.errors.length) {
    const err = ast.errors[0]
    fail({ start: err.labels?.[0]?.start }, err.message)
  }
  const functions = new Map()
  const main = []
  for (const n of ast.program.body) {
    if (['TSInterfaceDeclaration', 'TSTypeAliasDeclaration'].includes(n.type)) continue
    if (n.type !== 'FunctionDeclaration') { main.push(n); continue }
    if (n.async || n.generator || !n.id || !n.body) fail(n, 'expected a synchronous named function')
    if (functions.has(n.id.name)) fail(n, 'duplicate function')
    functions.set(n.id.name, { id: functions.size + 1, n })
  }

  const globals = new Set(main.filter(n => n.type === 'VariableDeclaration')
    .flatMap(n => n.declarations.map(d => d.id.name)))
  function compile(params, body) {
    let count = 0
    const scopes = [new Map()]
    const lookup = name => scopes.findLast(s => s.has(name))?.get(name)
    function declare(n, constant) {
      if (n.type !== 'Identifier' || n.optional || n.decorators?.length) fail(n, 'expected a plain identifier')
      if (scopes.at(-1).has(n.name)) fail(n, 'duplicate binding ' + n.name)
      const slot = count++
      scopes.at(-1).set(n.name, { slot, constant })
      return slot
    }
    for (const p of params) declare(p, false)

    function member(n) {
      if (n.optional || n.property.type === 'PrivateIdentifier') fail(n)
      return [expr(n.object), n.computed ? expr(n.property) : ['str', n.property.name]]
    }
    function expr(n) {
      switch (n.type) {
        case 'Literal':
          if (n.regex || n.bigint != null) fail(n, 'unsupported literal')
          if (n.value === null) return ['null']
          if (typeof n.value === 'string' && n.value.isWellFormed()) return ['str', n.value]
          if (typeof n.value === 'boolean') return ['bool', n.value]
          if (Number.isFinite(n.value)) return ['num', n.value]
          fail(n, 'unsupported literal')
          break
        case 'Identifier': {
          const ref = lookup(n.name)
          if (ref?.pending) fail(n, 'binding used before initialization')
          if (ref) return ['local', ref.slot]
          if (n.name === 'undefined' && !globals.has(n.name) && !functions.has(n.name)) return ['undefined']
          fail(n, 'unknown binding ' + n.name)
          break
        }
        case 'TSAsExpression': case 'TSSatisfiesExpression': case 'TSNonNullExpression':
        case 'TSTypeAssertion': case 'ParenthesizedExpression': return expr(n.expression)
        case 'UnaryExpression':
          if (!['!', '-', '+'].includes(n.operator)) fail(n, 'unsupported unary ' + n.operator)
          return [n.operator === '-' ? 'neg' : n.operator === '+' ? 'pos' : '!', expr(n.argument)]
        case 'BinaryExpression':
          if (!['+','-','*','/','%','<','<=','>','>=','===','!=='].includes(n.operator))
            fail(n, 'unsupported operator ' + n.operator)
          return [n.operator, expr(n.left), expr(n.right)]
        case 'ConditionalExpression': return ['?:', expr(n.test), expr(n.consequent), expr(n.alternate)]
        case 'ArrayExpression':
          if (n.elements.some(e => !e || e.type === 'SpreadElement')) fail(n, 'expected dense array')
          return ['array', ...n.elements.map(expr)]
        case 'ObjectExpression': {
          const keys = new Set()
          const pairs = []
          for (const p of n.properties) {
            if (p.type !== 'Property' || p.method || p.computed || p.kind !== 'init')
              fail(p, 'expected plain data property')
            const key = p.key.type === 'Identifier' ? p.key.name : p.key.value
            if (typeof key !== 'string' || !key.isWellFormed() || key === '__proto__' || keys.has(key))
              fail(p, 'expected unique string key without __proto__')
            keys.add(key)
            pairs.push(['str', key], expr(p.value))
          }
          return ['object', ...pairs]
        }
        case 'MemberExpression': {
          const obj = n.object
          if (obj.type === 'MemberExpression' && obj.object.name === 'process'
            && !lookup('process') && !globals.has('process') && !functions.has('process') && !obj.computed
            && obj.property.name === 'argv' && n.computed && n.property.type === 'Literal'
            && Number.isSafeInteger(n.property.value) && n.property.value >= 2)
            return ['argv', n.property.value - 1]
          return ['get', ...member(n)]
        }
        case 'CallExpression': {
          const c = n.callee
          if (c.type === 'MemberExpression' && !c.computed && c.object.name === 'console'
            && !lookup('console') && !globals.has('console') && !functions.has('console') && c.property.name === 'log')
            return ['log', ...n.arguments.map(expr)]
          if (c.type !== 'Identifier' || lookup(c.name)) fail(n, 'only direct calls supported')
          const fn = functions.get(c.name)
          if (!fn) fail(n, 'unsupported call ' + c.name)
          if (fn.n.params.length !== n.arguments.length) fail(n, 'expected ' + fn.n.params.length + ' arguments')
          return ['call', fn.id, ...n.arguments.map(expr)]
        }
        default: fail(n)
      }
    }
    function effect(n) {
      if (!['UpdateExpression', 'AssignmentExpression'].includes(n.type)) return ['discard', expr(n)]
      const target = n.argument ?? n.left
      if (target.type === 'MemberExpression') {
        if (noArc) fail(target, 'property writes require ARC')
        if (n.operator !== '=') fail(n, 'only simple property assignment supported')
        return ['write', ...member(target), expr(n.right)]
      }
      const ref = lookup(target.name)
      if (!ref || ref.constant || ref.pending) fail(target, 'expected a mutable local')
      const op = n.operator
      if (!['=', '++','--','+=','-=','*=','/=','%='].includes(op)) fail(n, 'unsupported assignment ' + op)
      const rhs = n.right ? expr(n.right) : ['num', 1]
      return ['set', ref.slot, op === '=' ? rhs : [op[0], ['local', ref.slot], rhs]]
    }
    function scoped(cb) {
      scopes.push(new Map())
      const result = cb()
      scopes.pop()
      return result
    }
    function block(n) { return ['block', ...statement(n)] }
    function statement(n) {
      switch (n.type) {
        case 'EmptyStatement': return []
        case 'BlockStatement': return scoped(() => [['block', ...sequence(n.body)]])
        case 'VariableDeclaration':
          if (!['const', 'let'].includes(n.kind) || n.declare) fail(n, 'only const and let supported')
          return n.declarations.map(d => {
            const init = d.init ? expr(d.init) : ['undefined']
            scopes.at(-1).delete(d.id.name)
            return ['init', declare(d.id, n.kind === 'const'), init]
          })
        case 'ExpressionStatement': return [effect(n.expression)]
        case 'ReturnStatement': return [['return', n.argument ? expr(n.argument) : ['undefined']]]
        case 'IfStatement': {
          const parts = ['if', expr(n.test), block(n.consequent)]
          if (n.alternate) parts.push(block(n.alternate))
          return [parts]
        }
        case 'WhileStatement': return [['while', expr(n.test), block(n.body)]]
        case 'ForStatement': return scoped(() => {
          const init = !n.init ? [] : n.init.type === 'VariableDeclaration' ? sequence([n.init]) : [effect(n.init)]
          const loop = block(n.body)
          if (n.update) loop.push(effect(n.update))
          return [['block', ...init, ['while', n.test ? expr(n.test) : ['bool', true], loop]]]
        })
        default: fail(n)
      }
    }
    function sequence(nodes) {
      for (const n of nodes) if (n.type === 'VariableDeclaration') {
        for (const d of n.declarations) {
          const name = d.id.name
          if (scopes.at(-1).has(name)) fail(d, 'duplicate binding ' + name)
          scopes.at(-1).set(name, {pending: true})
        }
      }
      return nodes.flatMap(statement)
    }
    const code = sequence(body)
    return [params.length, count, code]
  }
  return [compile([], main), ...Array.from(functions.values(), ({n}) => compile(n.params, n.body.body))]
}
