import { basename, dirname, relative, resolve } from 'node:path'
import type { Node, Function as OxcFunction } from 'oxc-parser'
import { inlineSmallFunctions, scanOptFlags } from '../midend/inline.ts'
import {
  type Compiled,
  type CompileOptions,
  type CompilerState,
  type IR,
  type LazyJsonEntry,
  needsCell,
  runtimeParams,
} from '../midend/ir.ts'
import { decomposeStructArrays } from '../midend/soa.ts'
import { scalarReplaceAggregates } from '../midend/sra.ts'
import { pruneUnreachableFunctions, treeShake } from '../midend/tree-shake.ts'
import { applyClassGenPush } from './class-gen-push.ts'
import { collectFeatures } from './features.ts'
import { compileAsyncFunction, compileTopLevelAsync } from './lower-async.ts'
import {
  collectDeclaredMethods,
  getClassCapHints,
  privateMangle,
  resetClassCapHints,
} from './lower-class.ts'
import { lowerExpr } from './lower-expr.ts'
import { nodeHasSuspend } from './lower-gen.ts'
import { hoistFunctionVars } from './lower-hoist.ts'
import { lowerBind, lowerSequence } from './lower-stmt.ts'
import { bindings, link, type Stmt, type Unit } from './modules.ts'
import { tryCompileRegexAot } from './regex-aot.ts'
import {
  emitRegexAotPayload,
  resetRegexAotRegistry,
  setRegexAotCompiler,
  setRegexAotEmitterEnabled,
} from './regex-aot-registry.ts'
import { ScopeEnv } from './scope.ts'
import { analyzeNativeTypes } from './type-infer.ts'

function emitClassHomeInits(env: ScopeEnv, code: IR[]) {
  if (!env.home) {
    return
  }

  const homeSlot = env.home.slot
  const keyOf = (item: { computed: boolean; key: Node }): IR =>
    (() => {
      if (item.computed) {
        return lowerExpr(env, item.key)
      }
      if (item.key.type === 'PrivateIdentifier') {
        return ['str', privateMangle(homeSlot, item.key.name)] as IR
      }
      if (item.key.type === 'Literal' && typeof item.key.value === 'string') {
        return ['str', item.key.value] as IR
      }
      return ['str', item.key.type === 'Identifier' ? item.key.name : ''] as IR
    })()

  for (const f of env.home.fields ?? []) {
    code.push(['defineOwn', keyOf(f), f.value ? lowerExpr(env, f.value) : ['undefined']])
  }

  for (const item of env.home.staticItems ?? []) {
    if (item.type === 'StaticBlock') {
      code.push(env.scoped(() => ['block', ...lowerSequence(env, item.body)]))
    } else {
      code.push(['defineOwn', keyOf(item), item.value ? lowerExpr(env, item.value) : ['undefined']])
    }
  }

  for (const cm of env.home.computedMembers ?? []) {
    code.push([
      'discard',
      [
        'builtin',
        'class_def_computed',
        ['num', homeSlot],
        ['bool', cm.isStatic],
        ['str', cm.kind],
        lowerExpr(env, cm.key),
        ['named', cm.id, cm.arity],
      ],
    ])
  }
}

function hasUnsafeParamDefault(n: Node | null | undefined, blocked: ReadonlySet<string>): boolean {
  if (!n || typeof n !== 'object') {
    return false
  }
  if (n.type === 'Identifier') {
    return n.name === 'arguments' || n.name === 'eval' || blocked.has(n.name)
  }
  for (const [k, v] of Object.entries(n)) {
    if (k === 'start' || k === 'end' || k === 'loc' || k === 'span') {
      continue
    }
    if (Array.isArray(v)) {
      for (const item of v) {
        if (
          item &&
          typeof item === 'object' &&
          'type' in item &&
          hasUnsafeParamDefault(item as Node, blocked)
        ) {
          return true
        }
      }
    } else if (v && typeof v === 'object' && 'type' in v) {
      if (hasUnsafeParamDefault(v as Node, blocked)) {
        return true
      }
    }
  }
  return false
}

function isSimpleObjectPatternParam(p: Node, laterNames: ReadonlySet<string>): boolean {
  if (p.type !== 'ObjectPattern') {
    return false
  }
  for (const prop of p.properties) {
    if (prop.type === 'RestElement' || prop.computed) {
      return false
    }
    const val = prop.value
    if (val.type === 'Identifier') {
      continue
    }
    if (val.type === 'AssignmentPattern') {
      if (hasUnsafeParamDefault(val.right, laterNames)) {
        return false
      }
      if (val.left.type !== 'Identifier' && !isSimpleObjectPatternParam(val.left, laterNames)) {
        return false
      }
      continue
    }
    if (val.type === 'ObjectPattern') {
      if (!isSimpleObjectPatternParam(val, laterNames)) {
        return false
      }
      continue
    }
    return false
  }
  return true
}

function lowerParamPrologue(env: ScopeEnv, realParams: readonly Node[]): IR[] {
  const hasRest = realParams.at(-1)?.type === 'RestElement'
  const canDeferObjParams =
    !hasRest &&
    realParams.some((p) => p.type === 'ObjectPattern') &&
    realParams.every((p, i) => {
      if (p.type === 'Identifier') {
        return true
      }
      if (p.type !== 'ObjectPattern') {
        return false
      }
      const laterNames = new Set<string>()
      for (let j = i + 1; j < realParams.length; j++) {
        for (const id of bindings(realParams[j])) {
          laterNames.add(id.name)
        }
      }
      return isSimpleObjectPatternParam(p, laterNames)
    })

  if (!canDeferObjParams) {
    return realParams.flatMap((p, i) =>
      p.type === 'RestElement'
        ? lowerBind(env, p.argument, ['rest', i], 'let')
        : lowerBind(env, p, ['parameter', i], 'let'),
    )
  }

  const code: IR[] = []
  const deferred: { pattern: Node; slot: number }[] = []

  for (let i = 0; i < realParams.length; i++) {
    const p = realParams[i]
    if (p.type === 'Identifier') {
      code.push(...lowerBind(env, p, ['parameter', i], 'let'))
    } else {
      const tmp = env.allocSlot()
      code.push(['init', tmp, ['parameter', i]])
      deferred.push({ pattern: p, slot: tmp })
    }
  }

  for (const item of deferred) {
    code.push(...lowerBind(env, item.pattern, ['local', item.slot], 'let'))
    code.push(['set', item.slot, ['undefined']])
  }

  return code
}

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
    options.hasArguments,
    options.selfFns,
    options.sharedCaptured,
  )
  const paramNames = new Set<string>()

  for (const p of realParams) {
    env.reserve(p)
    for (const id of bindings(p)) {
      paramNames.add(id.name)
    }
  }

  const code: IR[] = lowerParamPrologue(env, realParams)

  if (options.top) {
    for (const id of unit.varGlobals) {
      code.push(['globalInit', id, ['undefined']])
    }
  } else if (Array.isArray(body)) {
    code.push(...hoistFunctionVars(env, body, paramNames))
  }

  emitClassHomeInits(env, code)

  if (Array.isArray(body)) {
    code.push(...lowerSequence(env, body))
  } else {
    code.push(['return', lowerExpr(env, body)])
  }

  if (env.home?.kind === 'ctor' && env.home.derived && !env.ready) {
    unit.fail(
      Array.isArray(body) ? (body[0] ?? unit.body[0]) : body,
      'derived constructor must call super()',
    )
  }

  for (const [name, slot] of env.selfSlots) {
    const sf = env.selfFns.get(name)
    if (sf) {
      code.unshift(['init', slot.slot, ['selfClosure', sf.id, sf.arity]])
    }
  }

  if (env.argumentsSlot) {
    const argRef = env.argumentsSlot
    const argInit: IR = ['init', argRef.slot, ['rest', 0]]
    env.fixups.push(() => {
      if (needsCell(argRef, env.state.noArc)) {
        argInit[2] = ['array', ['rest', 0]]
      }
    })
    code.unshift(argInit)
  }

  return [fixed, env.count, code]
}

function collectReferencedGlobals(functions: Compiled[]): Set<number> {
  const used = new Set<number>()
  function walk(ir: IR) {
    const op = ir[0]
    if (
      (op === 'global' || op === 'globalSet' || op === 'stepGlobal') &&
      typeof ir[1] === 'number'
    ) {
      used.add(ir[1])
    }
    for (const item of ir) {
      if (Array.isArray(item)) {
        walk(item)
      }
    }
  }

  for (const fn of functions) {
    for (const stmt of fn[2]) {
      walk(stmt)
    }
    if (fn[3]) {
      for (const st of fn[3]) {
        for (const stmt of st[2]) {
          walk(stmt)
        }
      }
    }
  }

  return used
}

export type LowerOptions = {
  readonly noArc?: boolean
  readonly builtinCompat?: boolean
  readonly strictAcyclic?: boolean
}

// This bridge only handles syntax and names. Source identifiers never become Zig text.
export function lower(
  file: string,
  source?: string,
  { noArc = false, builtinCompat = true, strictAcyclic = false }: LowerOptions = {},
) {
  resetRegexAotRegistry()
  resetClassCapHints()
  setRegexAotCompiler((_id, p, f) => {
    const c = tryCompileRegexAot(p, f)
    return c && c.capCount <= 15 ? c : null
  })
  setRegexAotEmitterEnabled(true)
  const graph = link(file, source, { builtinCompat })
  applyClassGenPush(graph)
  const declared = collectDeclaredMethods(graph.units)
  const state: CompilerState = {
    noArc,
    control: false,
    exceptions: false,
    hasAccessors: false,
    globals: graph.globals,
    classMethods: declared.classMethods,
    objectMethods: declared.objectMethods,
    hasDynamicMethods: declared.hasDynamicMethods,
    builtinWrappers: new Map(),
    all: [],
    fnMeta: [],
    nextId: graph.functions,
    fixups: [],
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
      if (n.async && state.noArc) {
        unit.fail(n, 'Promise and async require ARC')
      }
      if (n.generator && state.noArc) {
        unit.fail(n, 'generators require ARC')
      }
      const [fnLine, fnCol] = unit.locOf(n.start)
      state.fnMeta[id] = [n.id?.name ?? '', unit.file, fnLine, fnCol]
      state.all[id] = compileFunction(state, unit, n.params, n.body?.body ?? [], {
        hasThis: true,
        hasArguments: true,
        isAsync: n.async,
        isGenerator: n.generator,
      })
    }
  }

  for (const finish of state.fixups) {
    finish()
  }

  const entryFile = graph.units.at(-1)?.file ?? file
  const norm = (s: string) => s.replaceAll('\\', '/')
  const sanitize = (raw: string): string => {
    const nm = norm(raw).indexOf('node_modules/')
    if (nm >= 0) {
      return norm(raw).slice(nm)
    }
    const cwdRel = norm(relative(process.cwd(), resolve(raw)))
    if (cwdRel && !cwdRel.startsWith('..')) {
      return cwdRel
    }
    const entRel = norm(relative(dirname(resolve(entryFile)), resolve(raw)))
    if (entRel && !entRel.startsWith('..')) {
      return entRel
    }
    return basename(raw)
  }
  const sanMeta = state.fnMeta.map((m) =>
    m ? ([m[0], sanitize(m[1]), m[2], m[3] ?? 1] as [string, string, number, number]) : m,
  )
  const pureFnIds = new Set<number>()

  for (const unit of graph.units) {
    if (unit.noSideEffectsFns) {
      for (const id of unit.noSideEffectsFns) {
        pureFnIds.add(id)
      }
    }
  }

  const initialShake = treeShake(
    entry,
    ['', sanitize(entryFile), 1, 1],
    state.all,
    sanMeta,
    state.nextId,
    pureFnIds,
    hasTopAwait,
  )
  const optFlags = scanOptFlags(initialShake.functions, state.noArc, state.hasAccessors)
  inlineSmallFunctions(initialShake.functions, optFlags)
  const { functions, fnMeta, removed } = pruneUnreachableFunctions(
    initialShake.functions,
    initialShake.fnMeta,
    state.nextId,
  )
  scalarReplaceAggregates(functions, optFlags)
  decomposeStructArrays(functions, optFlags)
  const usedGlobals = graph.lazyJson.length > 0 ? collectReferencedGlobals(functions) : null
  const lazyJson: readonly LazyJsonEntry[] = usedGlobals
    ? graph.lazyJson.filter(([id]) => usedGlobals.has(id))
    : []
  const features = collectFeatures(functions)

  if (lazyJson.length > 0) {
    features.json = true
  }
  const nativeMeta = analyzeNativeTypes(functions, {
    hasBigInt: features.bigint,
    hasSymbol: features.symbol,
  })
  const needsEx = state.exceptions || features.bigint || features.symbol

  return {
    functions,
    fnMeta,
    features: { ...features, strict_acyclic: strictAcyclic },
    nativeMeta,
    lazyJson,
    control: state.control || needsEx,
    exceptions: needsEx,
    hasAccessors: state.hasAccessors,
    globals: state.globals,
    modules: graph.units.length,
    entryPath: entryFile,
    moduleFiles: graph.units.map((u) => u.file),
    regexAotZig: emitRegexAotPayload(),
    classCapHints: getClassCapHints(),
    removed,
  }
}
