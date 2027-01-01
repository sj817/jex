import { dirname } from 'node:path'
import { pathToFileURL } from 'node:url'
import type {
  CallExpression,
  MemberExpression,
  MetaProperty,
  Node,
  TaggedTemplateExpression,
} from 'oxc-parser'
import {
  arrayMutations,
  bufferMutations,
  collectionMutations,
  dateMutations,
  eventMutations,
  type IR,
  streamNetMethods,
} from '../midend/ir.ts'
import type { ScopeEnv } from './scope.ts'

export function lowerMetaProperty(env: ScopeEnv, n: MetaProperty): IR {
  if (n.meta.name !== 'import' || n.property.name !== 'meta') {
    env.unit.fail(n, 'unsupported meta property')
  }
  return [
    'object',
    ['str', 'url'],
    ['str', pathToFileURL(env.unit.file).href],
    ['str', 'dirname'],
    ['str', dirname(env.unit.file)],
    ['str', 'filename'],
    ['str', env.unit.file],
  ]
}

export function lowerImportMetaMember(env: ScopeEnv, n: MemberExpression): IR | null {
  if (
    n.object.type !== 'MetaProperty' ||
    n.object.meta.name !== 'import' ||
    n.object.property.name !== 'meta' ||
    n.computed ||
    n.property.type !== 'Identifier'
  ) {
    return null
  }
  const prop = n.property.name
  if (prop === 'url') {
    return ['str', pathToFileURL(env.unit.file).href]
  }
  if (prop === 'dirname') {
    return ['str', dirname(env.unit.file)]
  }
  if (prop === 'filename') {
    return ['str', env.unit.file]
  }
  return null
}

export function buildTemplateObject(env: ScopeEnv, n: TaggedTemplateExpression): IR {
  const cooked: IR[] = []
  const raw: IR[] = []

  for (const q of n.quasi.quasis) {
    if (!q.value.raw.isWellFormed()) {
      env.unit.fail(q, 'invalid template literal')
    }
    raw.push(['str', q.value.raw])
    if (q.value.cooked === null || q.value.cooked === undefined) {
      cooked.push(['undefined'])
    } else {
      if (!q.value.cooked.isWellFormed()) {
        env.unit.fail(q, 'invalid template literal')
      }
      cooked.push(['str', q.value.cooked])
    }
  }

  return ['builtin', 'template_obj', ['array', ...cooked], ['array', ...raw]]
}

export function lowerTaggedTemplate(
  env: ScopeEnv,
  n: TaggedTemplateExpression,
  evalTag: (tag: Node) => IR,
  evalArgs: () => IR[],
): IR {
  const tag = n.tag
  const tmpl = buildTemplateObject(env, n)

  if (
    tag.type === 'MemberExpression' &&
    !tag.computed &&
    tag.property.type === 'Identifier' &&
    tag.property.name === 'raw' &&
    env.builtin(tag.object, 'String')
  ) {
    env.state.control = env.state.exceptions = true
    return ['builtin', 'string_raw', tmpl, ...evalArgs()]
  }

  const ns = tag.type === 'MemberExpression' ? env.namespace(tag) : undefined

  if (
    !ns &&
    tag.type === 'MemberExpression' &&
    !tag.computed &&
    tag.property.type === 'Identifier'
  ) {
    env.state.control = env.state.exceptions = true
    const recv = evalTag(tag.object)
    return ['method', tag.property.name, recv, tmpl, ...evalArgs()]
  }

  let fn: typeof ns
  if (tag.type === 'MemberExpression') {
    fn = ns
  } else if (tag.type === 'Identifier' && !env.lookup(tag.name)) {
    fn = env.unit.names.get(tag.name)
  }
  let bfn: Extract<NonNullable<typeof fn>, { kind: 'builtin_fn' }> | undefined
  if (fn?.kind === 'builtin_fn') {
    bfn = fn
  } else if (fn?.kind === 'namespace') {
    bfn = fn.call
  }

  if (bfn) {
    if (bfn.needsArc && env.state.noArc) {
      env.unit.fail(n, bfn.arcMsg ?? 'Promise and async require ARC')
    }
    if (bfn.throws) {
      env.state.control = env.state.exceptions = true
    }
    return ['builtin', bfn.op, tmpl, ...evalArgs()]
  }

  if (fn?.kind === 'fn') {
    return ['call', fn.id, tmpl, ...evalArgs()]
  }

  const callee = evalTag(tag)

  return ['invoke', callee, tmpl, ...evalArgs()]
}

export function checkNoArcMethod(env: ScopeEnv, n: CallExpression, name: string): void {
  if (arrayMutations.has(name)) {
    env.unit.fail(n, 'array mutation requires ARC')
  }

  if (collectionMutations.has(name)) {
    env.unit.fail(n, 'collection mutation requires ARC')
  }

  if (dateMutations.has(name)) {
    env.unit.fail(n, 'date mutation requires ARC')
  }

  if (bufferMutations.has(name)) {
    env.unit.fail(n, 'buffer mutation requires ARC')
  }

  if (eventMutations.has(name)) {
    env.unit.fail(n, 'event mutation requires ARC')
  }

  if (name === 'append') {
    env.unit.fail(n, 'URLSearchParams mutation requires ARC')
  }

  if (name === 'encodeInto') {
    env.unit.fail(n, 'TextEncoder.encodeInto requires ARC')
  }

  if (name === 'update' || name === 'digest') {
    env.unit.fail(n, 'stateful crypto Hash/Hmac requires ARC')
  }

  if (
    name === 'text' ||
    name === 'json' ||
    name === 'bytes' ||
    name === 'arrayBuffer' ||
    name === 'blob'
  ) {
    env.unit.fail(n, 'Promise and async require ARC')
  }

  if (name === 'kill') {
    env.unit.fail(n, 'child_process.spawn requires ARC')
  }

  if (streamNetMethods.has(name)) {
    env.unit.fail(n, 'stream and network methods require ARC')
  }

  if (['listen', 'on', 'setHeader', 'removeHeader', 'writeHead', 'end'].includes(name)) {
    env.unit.fail(n, 'node:http requires ARC')
  }

  if (name === 'next') {
    env.unit.fail(n, 'iterator mutation requires ARC')
  }

  if (name === 'transfer' || name === 'transferToFixedLength' || name === 'resize') {
    env.unit.fail(n, 'ArrayBuffer.transfer requires ARC')
  }

  if (name === 'take' || name === 'drop' || name === 'toArray') {
    env.unit.fail(n, 'Iterator helpers require ARC')
  }
}
