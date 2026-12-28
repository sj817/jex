import type { Node, Function as OxcFunction } from 'oxc-parser'
import { collectFeatures } from './features.ts'
import type { Compiled, CompileOptions, CompilerState, IR } from './ir.ts'
import { compileAsyncFunction } from './lower-async.ts'
import { lowerExpr } from './lower-expr.ts'
import { lowerBind, lowerSequence } from './lower-stmt.ts'
import { link, type Stmt, type Unit } from './modules.ts'
import { ScopeEnv } from './scope.ts'

function compileFunction(
  state: CompilerState,
  unit: Unit,
  params: OxcFunction['params'],
  body: Stmt[] | Node,
  options: CompileOptions = {},
): Compiled {
  if (options.isAsync) {
    if (state.noArc) {
      const site = Array.isArray(body) ? (body[0] ?? unit.body[0] ?? {}) : body
      unit.fail(site, 'Promise and async require ARC')
    }
    return compileAsyncFunction(state, unit, params, body, options)
  }
  const fixed = params.length - Number(params.at(-1)?.type === 'RestElement')
  const env = new ScopeEnv(state, unit, options.top, options.outer, options.captures, options.home)
  for (const p of params) env.reserve(p)
  const code: IR[] = params.flatMap((p, i) =>
    p.type === 'RestElement'
      ? lowerBind(env, p.argument, ['rest', i], 'let')
      : lowerBind(env, p, ['parameter', i], 'let'),
  )
  for (const f of env.home?.fields ?? []) {
    if (f.key.type !== 'Identifier') unit.fail(f)
    code.push(['define', ['str', f.key.name], f.value ? lowerExpr(env, f.value) : ['undefined']])
  }
  let restBody = body
  if (Array.isArray(restBody) && !env.ready && env.home) {
    const first = restBody[0]
    if (
      first?.type !== 'ExpressionStatement' ||
      first.expression.type !== 'CallExpression' ||
      first.expression.callee.type !== 'Super'
    )
      unit.fail(first ?? unit.body[0], 'derived constructor must start with super()')
    code.push([
      'discard',
      [
        'invoke',
        ['target', 'base', env.home.slot, ['undefined'], ['str', '']],
        ...first.expression.arguments.map((a) => lowerExpr(env, a)),
      ],
    ])
    env.ready = true
    restBody = restBody.slice(1)
  }
  if (Array.isArray(restBody)) code.push(...lowerSequence(env, restBody))
  else code.push(['return', lowerExpr(env, restBody)])
  env.runFixups()
  return [fixed, env.count, code]
}

function collectClassMethods(units: Unit[]): Set<string> {
  const classMethods = new Set<string>()
  for (const module of units)
    for (const n of module.body)
      if (n.type === 'ClassDeclaration')
        for (const m of n.body.body)
          if (m.type === 'MethodDefinition' && m.key.type === 'Identifier')
            classMethods.add(m.key.name)
  return classMethods
}

function pruneFunctions(entry: Compiled, all: Compiled[], nextId: number) {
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
  for (const fn of functions) {
    for (const stmt of fn[2]) rewrite(stmt)
    if (fn.length === 4) {
      for (const st of fn[3]) for (const stmt of st[2]) rewrite(stmt)
    }
  }
  return { functions, removed: nextId - ids.size }
}

// This bridge only handles syntax and names. Source identifiers never become Zig text.
export function lower(file: string, source?: string, { noArc = false } = {}) {
  const graph = link(file, source)
  const state: CompilerState = {
    noArc,
    control: false,
    exceptions: false,
    classMethods: collectClassMethods(graph.units),
    builtinWrappers: new Map(),
    all: [],
    nextId: graph.functions,
    compile: (unit, params, body, options) => compileFunction(state, unit, params, body, options),
  }
  // Keep every module initializer in dependency order. Only omit function
  // bodies unreachable from their calls. Even unused code is validated first.
  const entry: Compiled = [0, 0, []]
  for (const unit of graph.units) {
    const [, slots, body] = compileFunction(state, unit, [], unit.body, { top: true })
    entry[1] = Math.max(entry[1], slots)
    entry[2].push(['block', ...body])
    for (const { id, n } of unit.functions) {
      if (n.async && state.noArc) unit.fail(n, 'Promise and async require ARC')
      state.all[id] = compileFunction(state, unit, n.params, n.body?.body ?? [], {
        isAsync: n.async,
      })
    }
  }
  const { functions, removed } = pruneFunctions(entry, state.all, state.nextId)
  const features = collectFeatures(functions)
  const needsEx = state.exceptions || features.bigint || features.symbol
  return {
    functions,
    features,
    control: state.control || needsEx,
    exceptions: needsEx,
    globals: graph.globals,
    modules: graph.units.length,
    removed,
  }
}
