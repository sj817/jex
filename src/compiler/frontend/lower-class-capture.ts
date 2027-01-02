import type { IR, Local, Slot } from '../midend/ir.ts'
import type { ScopeEnv } from './scope.ts'

export type ClassCaptureCtx = {
  outer: (name: string) => Slot | undefined
  captures: IR[]
  sharedCaptured: Map<string, Local>
  capSlots: number[]
}

export function makeClassCaptureCtx(env: ScopeEnv): ClassCaptureCtx | null {
  if (env.moduleScope()) {
    return null
  }

  return {
    outer: (name) => (name === '#this' ? undefined : env.lookup(name, true)),
    captures: [],
    sharedCaptured: new Map<string, Local>(),
    capSlots: [],
  }
}

export function ensureClassCapSlots(env: ScopeEnv, ctx: ClassCaptureCtx): number[] {
  while (ctx.capSlots.length < ctx.captures.length) {
    ctx.capSlots.push(env.state.globals++)
  }

  return ctx.capSlots
}

export function rewriteClassEnvRefs(node: unknown, capSlots: readonly number[]): void {
  if (!Array.isArray(node)) {
    return
  }

  const tag = node[0]

  if (tag === 'env' && typeof node[1] === 'number') {
    const slot = capSlots[node[1]]
    if (slot !== undefined) {
      node.splice(0, 2, 'global', slot)
    }
    return
  }

  if ((tag === 'closure' || tag === 'bindClosure') && node.length > 3) {
    for (let i = 3; i < node.length; i++) {
      rewriteClassEnvRefs(node[i], capSlots)
    }
    return
  }

  for (let i = 1; i < node.length; i++) {
    rewriteClassEnvRefs(node[i], capSlots)
  }
}

export function scheduleClassCaptureRewrite(
  env: ScopeEnv,
  capCtx: ClassCaptureCtx | null | undefined,
  body: IR[],
): void {
  if (!capCtx || capCtx.captures.length === 0) {
    return
  }

  const capSlots = ensureClassCapSlots(env, capCtx)
  env.fixups.push(() => rewriteClassEnvRefs(body, capSlots))
}

export function wrapClassWithCaptures(
  env: ScopeEnv,
  ctx: ClassCaptureCtx | null,
  definition: IR,
  line: number,
  col = 1,
): IR {
  if (!ctx || ctx.captures.length === 0) {
    return definition
  }

  const capSlots = ensureClassCapSlots(env, ctx)
  const wrapId = ++env.state.nextId
  env.state.fnMeta[wrapId] = ['capturedClassExpr', env.unit.file, line, col]
  const body: IR[] = capSlots.map((slot, i) => ['globalInit', slot, ['parameter', i]])
  body.push(['return', definition])
  env.state.all[wrapId] = [capSlots.length, 0, body]

  return ['call', wrapId, ...ctx.captures]
}
