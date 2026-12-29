import type { Node, Function as OxcFunction } from 'oxc-parser'
import { collectFeatures } from './features.ts'
import {
  type Compiled,
  type CompileOptions,
  type CompilerState,
  type FnMeta,
  type IR,
  runtimeParams,
} from './ir.ts'
import { compileAsyncFunction, compileTopLevelAsync } from './lower-async.ts'
import { collectDeclaredMethods, privateMangle } from './lower-class.ts'
import { lowerExpr } from './lower-expr.ts'
import { nodeHasSuspend } from './lower-gen.ts'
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
  if (options.isAsync || options.isGenerator) {
    if (state.noArc) {
      const site = Array.isArray(body) ? (body[0] ?? unit.body[0] ?? {}) : body
      unit.fail(
        site,
        options.isGenerator && !options.isAsync
          ? 'generators require ARC'
          : 'Promise and async require ARC',
      )
    }
    return compileAsyncFunction(state, unit, params, body, options)
  }
  const realParams = runtimeParams(params)
  const fixed = realParams.length - Number(realParams.at(-1)?.type === 'RestElement')
  const env = new ScopeEnv(
    state,
    unit,
    options.top,
    options.outer,
    options.captures,
    options.home,
    options.privates,
    options.hasThis,
    options.noReturn,
    options.classSelfs,
    options.selfFn,
  )
  for (const p of realParams) env.reserve(p)
  const code: IR[] = realParams.flatMap((p, i) =>
    p.type === 'RestElement'
      ? lowerBind(env, p.argument, ['rest', i], 'let')
      : lowerBind(env, p, ['parameter', i], 'let'),
  )
  if (env.home) {
    const homeSlot = env.home.slot
    for (const f of env.home.fields ?? []) {
      if (f.key.type !== 'Identifier' && f.key.type !== 'PrivateIdentifier') unit.fail(f)
      const key =
        f.key.type === 'PrivateIdentifier' ? privateMangle(homeSlot, f.key.name) : f.key.name
      code.push(['defineOwn', ['str', key], f.value ? lowerExpr(env, f.value) : ['undefined']])
    }
    for (const item of env.home.staticItems ?? []) {
      if (item.type === 'StaticBlock') {
        code.push(env.scoped(() => ['block', ...lowerSequence(env, item.body)]))
      } else {
        if (item.key.type !== 'Identifier' && item.key.type !== 'PrivateIdentifier') unit.fail(item)
        const key =
          item.key.type === 'PrivateIdentifier'
            ? privateMangle(homeSlot, item.key.name)
            : item.key.name
        code.push([
          'defineOwn',
          ['str', key],
          item.value ? lowerExpr(env, item.value) : ['undefined'],
        ])
      }
    }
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
  if (env.selfSlot && options.selfFn) {
    code.unshift([
      'init',
      env.selfSlot.slot,
      ['selfClosure', options.selfFn.id, options.selfFn.arity],
    ])
  }
  env.runFixups()
  return [fixed, env.count, code]
}

function pruneFunctions(
  entry: Compiled,
  entryMeta: FnMeta,
  all: Compiled[],
  allMeta: FnMeta[],
  nextId: number,
) {
  const functions = [entry]
  const fnMeta: FnMeta[] = [entryMeta]
  const ids = new Map<number, number>()
  function rewrite(ir: IR) {
    if (['call', 'named', 'closure', 'selfClosure'].includes(ir[0]) && typeof ir[1] === 'number') {
      const old = ir[1]
      const id = ids.get(old) ?? functions.length
      if (!ids.has(old)) {
        ids.set(old, id)
        functions.push(all[old])
        fnMeta.push(allMeta[old] ?? ['', entryMeta[1], 1])
      }
      ir[1] = id
    }
    for (const item of ir) if (Array.isArray(item)) rewrite(item)
  }
  for (const fn of functions) {
    for (const stmt of fn[2]) rewrite(stmt)
    if (fn[3]) {
      for (const st of fn[3]) for (const stmt of st[2]) rewrite(stmt)
    }
  }
  return { functions, fnMeta, removed: nextId - ids.size }
}

// This bridge only handles syntax and names. Source identifiers never become Zig text.
export function lower(file: string, source?: string, { noArc = false } = {}) {
  const graph = link(file, source)
  const declared = collectDeclaredMethods(graph.units)
  const state: CompilerState = {
    noArc,
    control: false,
    exceptions: false,
    hasAccessors: false,
    globals: graph.globals,
    classMethods: declared.classMethods,
    objectMethods: declared.objectMethods,
    builtinWrappers: new Map(),
    all: [],
    fnMeta: [],
    nextId: graph.functions,
    compile: (unit, params, body, options) => compileFunction(state, unit, params, body, options),
  }
  // Keep every module initializer in dependency order. Only omit function
  // bodies unreachable from their calls. Even unused code is validated first.
  const hasTopAwait = graph.units.some((u) => u.body.some((s) => nodeHasSuspend(s)))
  let entry: Compiled
  if (hasTopAwait) {
    if (noArc) {
      const site = graph.units.find((u) => u.body.some((s) => nodeHasSuspend(s)))?.body[0] ?? {}
      graph.units[0].fail(site, 'Promise and async require ARC')
    }
    entry = compileTopLevelAsync(state, graph.units)
  } else {
    entry = [0, 0, []]
    for (const unit of graph.units) {
      const [, slots, body] = compileFunction(state, unit, [], unit.body, { top: true })
      entry[1] = Math.max(entry[1], slots)
      entry[2].push(['block', ...body])
    }
  }
  for (const unit of graph.units) {
    for (const { id, n } of unit.functions) {
      if (n.async && state.noArc) unit.fail(n, 'Promise and async require ARC')
      if (n.generator && state.noArc) unit.fail(n, 'generators require ARC')
      state.fnMeta[id] = [n.id?.name ?? '', unit.file, unit.lineOf(n.start)]
      state.all[id] = compileFunction(state, unit, n.params, n.body?.body ?? [], {
        hasThis: true,
        isAsync: n.async,
        isGenerator: n.generator,
      })
    }
  }
  const entryFile = graph.units.at(-1)?.file ?? file
  const { functions, fnMeta, removed } = pruneFunctions(
    entry,
    ['', entryFile, 1],
    state.all,
    state.fnMeta,
    state.nextId,
  )
  const features = collectFeatures(functions)
  const needsEx = state.exceptions || features.bigint || features.symbol
  return {
    functions,
    fnMeta,
    features,
    control: state.control || needsEx,
    exceptions: needsEx,
    hasAccessors: state.hasAccessors,
    globals: state.globals,
    modules: graph.units.length,
    removed,
  }
}
