import type { DirectShardSig } from './fn-abi-emit.ts'

const BS = String.fromCharCode(92)
const NL = String.fromCharCode(10)

export const SHARD_BLOCK_TOKENS: readonly string[] = [
  '@import(',
  'comptime ',
  'var flow:',
  ':Flow',
  'GeneratorOps',
  'AsyncFrame',
  'Iterator.',
  'String.',
  'Pack.pattern',
  'Class.Target',
  'Class.createExpr',
  'V.makeCol',
  'Collection.frame',
  'Collection.void',
  'Collection.makeForOf',
  'RtHelpers.bindClosure',
  'RtHelpers.selfClosure',
  'Callable.make',
  'Builtins.call(',
  'Builtins.method(',
  'Builtins.math(',
  'Flow.isKind(',
  'Collection.propEqStrLitFast(',
  'Class.invoke(',
  'jex_init_',
  'jex_step_',
  'jex_native_',
  'jex_bool_',
  'jex_raw_',
  'globals[',
  'str(',
  'log(',
]

export function hasShardBlocker(body: string): boolean {
  for (const tok of SHARD_BLOCK_TOKENS) {
    if (body.includes(tok)) {
      return true
    }
  }
  return false
}

const DIRECT_FN_RE = new RegExp(
  `^fn${BS}s+(jex_direct_${BS}d+)${BS}s*${BS}(([^)]*)${BS})${BS}s*V${BS}s*${BS}{`,
)

export function parseShardableDirect(decl: string, name: string | null): DirectShardSig | null {
  if (!name?.startsWith('jex_direct_')) {
    return null
  }

  const m = DIRECT_FN_RE.exec(decl)
  if (!m) {
    return null
  }
  const paramsRaw = m[2].trim()

  const paramNames: string[] = []
  const paramTypes: string[] = []
  if (paramsRaw.length > 0) {
    const parts = paramsRaw.split(',')
    if (parts.length > 6) {
      return null
    }
    for (const part of parts) {
      const seg = part.trim().split(':')
      if (seg.length !== 2) {
        return null
      }
      const pn = seg[0].trim()
      const pt = seg[1].trim()
      if (!/^[A-Za-z_][A-Za-z0-9_]*$/.test(pn)) {
        return null
      }
      if (pt !== 'V' && pt !== 'u64') {
        return null
      }
      paramNames.push(pn)
      paramTypes.push('u64')
    }
  }

  const body = decl.slice(decl.indexOf('{') + 1)
  if (hasShardBlocker(body)) {
    return null
  }
  return { name, paramNames, paramTypes, retType: 'u64' }
}

const SIMPLE_TOKEN_REMAPS: ReadonlyArray<readonly [string, string]> = [
  ['CallStack.push(', 'abi.jex_rt_call_stack_push('],
  ['CallStack.pop(', 'abi.jex_rt_call_stack_pop('],
  ['Flow.checked(', 'abi.jex_rt_flow_checked('],
  ['Flow.caught(', 'abi.jex_rt_flow_caught('],
  ['Flow.ignore(', 'abi.jex_rt_flow_ignore('],
  ['Flow.typeNameBorrowed(', 'abi.jex_rt_flow_type_name_borrowed('],
  ['Flow.typeName(', 'abi.jex_rt_flow_type_name('],
  ['Flow.isKind(', 'abi.jex_rt_flow_is_kind('],
  ['Collection.getStrBorrowedIC(', 'abi.jex_rt_col_get_str_borrowed_ic('],
  ['Collection.setStrBorrowedIC(', 'abi.jex_rt_col_set_str_borrowed_ic('],
  ['Collection.getStrIC(', 'abi.jex_rt_col_get_str_ic('],
  ['Collection.setStrIC(', 'abi.jex_rt_col_set_str_ic('],
  ['Collection.getStrNumIC(', 'abi.jex_rt_col_get_str_num_ic('],
  ['Collection.setStrNumIC(', 'abi.jex_rt_col_set_str_num_ic('],
  ['Collection.getNumBorrowed(', 'abi.jex_rt_col_get_num_borrowed('],
  ['Collection.setNumBorrowed(', 'abi.jex_rt_col_set_num_borrowed('],
  ['Collection.getNum(', 'abi.jex_rt_col_get_num('],
  ['Collection.setNum(', 'abi.jex_rt_col_set_num('],
  ['Collection.getLengthBorrowed(', 'abi.jex_rt_col_get_length_borrowed('],
  ['Collection.getLength(', 'abi.jex_rt_col_get_length('],
  ['Collection.propTruthIC(', 'abi.jex_rt_col_prop_truth_ic('],
  ['Collection.propEqStrLitFast(', 'abi.jex_rt_col_prop_eq_str_lit_fast('],
  ['Collection.stepField(', 'abi.jex_rt_col_step_field('],
  ['Collection.appendPropInPlace(', 'abi.jex_rt_col_append_prop_in_place('],
  ['Collection.getBorrowed(', 'abi.jex_rt_col_get_borrowed('],
  ['Collection.setBorrowed(', 'abi.jex_rt_col_set_borrowed('],
  ['Collection.define(', 'abi.jex_rt_col_define('],
  ['Collection.make(', 'abi.jex_rt_col_make('],
  ['Collection.get(', 'abi.jex_rt_col_get('],
  ['Collection.set(', 'abi.jex_rt_col_set('],
  ['Builtins.release(', 'abi.jex_rt_builtin_release('],
  ['Builtins.arg(', 'abi.jex_rt_builtin_arg('],
  ['Builtins.call(', 'abi.jex_rt_builtin_call('],
  ['Builtins.method(', 'abi.jex_rt_builtin_method('],
  ['Builtins.math(', 'abi.jex_rt_builtin_math('],
  ['Builtins.isArray(', 'abi.jex_rt_builtin_is_array('],
  ['Builtins.pushFast(', 'abi.jex_rt_builtin_push_fast('],
  ['Builtins.charCodeAtFast(', 'abi.jex_rt_builtin_char_code_at_fast('],
  ['LangOps.looseEqBorrowed(', 'abi.jex_rt_loose_eq_borrowed('],
  ['LangOps.looseEqual(', 'abi.jex_rt_loose_eq('],
  ['LangOps.hasProp(', 'abi.jex_rt_has_prop('],
  ['LangOps.deleteProp(', 'abi.jex_rt_delete_prop('],
  ['Callable.invoke(', 'abi.jex_rt_invoke('],
  ['Callable.make(', 'abi.jex_rt_callable_make('],
  ['Class.instance(', 'abi.jex_rt_class_instance('],
  ['Class.invoke(', 'abi.jex_rt_class_invoke('],
  ['RtHelpers.selfClosure(', 'abi.jex_rt_self_closure('],
  ['Pack.rest(', 'abi.jex_rt_pack_rest('],
  ['V.truth(', 'abi.jex_rt_truth('],
  ['V.truthy(', 'abi.jex_rt_truthy('],
  ['V.equal(', 'abi.jex_rt_equal('],
  ['V.same(', 'abi.jex_rt_same('],
  ['V.number(', 'abi.jex_rt_number('],
  ['V.drop(', 'abi.jex_rt_drop('],
  ['V.replace(', 'abi.jex_rt_replace('],
  ['V.stepCell(', 'abi.jex_rt_step_cell('],
  ['V.step(', 'abi.jex_rt_step('],
  ['V.undef', 'abi.BITS_UNDEF'],
  ['V.nil', 'abi.BITS_UNDEF'],
  ['frame.releaseExtra(', 'abi.jex_rt_release_extra(frame,'],
  ['abi.jex_rt_builtin_arg(frame.args,', 'abi.jex_rt_builtin_arg(frame.args_ptr,frame.args_len,'],
  ['abi.jex_rt_pack_rest(frame.args,', 'abi.jex_rt_pack_rest(frame.args_ptr,frame.args_len,'],
  [
    'abi.jex_rt_builtin_release(frame.args)',
    'abi.jex_rt_builtin_release(frame.args_ptr,frame.args_len)',
  ],
  ['globalSlot(', 'abi.jex_rt_global_ptr('],
]

const PROP_IC_RE = /&prop_ics\[(\d+)\]/g
const METHOD_IC_RE = /&method_ics\[(\d+)\]/g
const LIT_SHAPE_RE = /&lit_shapes\[(\d+)\]/g
const DEFINE_IC_RE = /&define_ics\[(\d+)\]/g
const PENDING_RE = /\bpending\b/g
const EXITING_RE = /\bprocess_exiting\b/g
const PLUS_RE = /\bplus\(/g
const NUM_RE = /\bnum\(/g
const BOOL_RE = /\bboolean\(/g

export function rewriteShardBody(body: string): string {
  let out = body
  for (const [from, to] of SIMPLE_TOKEN_REMAPS) {
    if (out.includes(from)) {
      out = out.replaceAll(from, to)
    }
  }
  out = out
    .replace(PROP_IC_RE, 'abi.jex_rt_prop_ic_ptr($1)')
    .replace(METHOD_IC_RE, 'abi.jex_rt_method_ic_ptr($1)')
    .replace(LIT_SHAPE_RE, 'abi.jex_rt_lit_shape_ptr($1)')
    .replace(DEFINE_IC_RE, 'abi.jex_rt_define_ic_ptr($1)')
    .replace(PENDING_RE, 'abi.jex_rt_pending_ptr().*')
    .replace(EXITING_RE, 'abi.jex_rt_exiting_ptr().*')
    .replace(PLUS_RE, 'abi.jex_rt_plus(')
    .replace(NUM_RE, 'abi.jex_rt_num(')
    .replace(BOOL_RE, 'abi.jex_rt_boolean(')
  out = out
    .replace(
      new RegExp(`abi${BS}.jex_rt_builtin_arg${BS}(frame${BS}.args${BS}s*,`, 'g'),
      'abi.jex_rt_builtin_arg(frame.args_ptr,frame.args_len,',
    )
    .replace(
      new RegExp(`abi${BS}.jex_rt_pack_rest${BS}(frame${BS}.args${BS}s*,`, 'g'),
      'abi.jex_rt_pack_rest(frame.args_ptr,frame.args_len,',
    )
    .replace(
      new RegExp(`abi${BS}.jex_rt_builtin_release${BS}(frame${BS}.args${BS}s*${BS})`, 'g'),
      'abi.jex_rt_builtin_release(frame.args_ptr,frame.args_len)',
    )

  return out
}

const CALL_REF_RE = new RegExp(
  `${BS}b(?:jex_(?:main|shard)_)?(jex_(?:fn|direct)_${BS}d+)${BS}b`,
  'g',
)

export function collectExternalFnRefs(source: string, ownNames: ReadonlySet<string>): string[] {
  const refs = new Set<string>()
  for (const m of source.matchAll(CALL_REF_RE)) {
    const id = m[1]
    if (!ownNames.has(id)) {
      refs.add(id)
    }
  }
  return [...refs].sort()
}

export function emitCrossShardExterns(
  refs: readonly string[],
  shardedSet: ReadonlySet<string>,
  directMap: ReadonlyMap<string, DirectShardSig>,
): string {
  const lines: string[] = []
  for (const id of refs) {
    const prefix = shardedSet.has(id) ? 'jex_shard_' : 'jex_main_'
    const dsig = directMap.get(id)
    if (dsig) {
      const cParams = dsig.paramNames.map((pn, i) => `${pn}: ${dsig.paramTypes[i]}`).join(', ')
      lines.push(`extern fn ${prefix}${id}(${cParams}) callconv(.c) ${dsig.retType};`)
      continue
    }
    if (id.startsWith('jex_fn_')) {
      lines.push(`extern fn ${prefix}${id}(frame: *const abi.Frame) callconv(.c) u64;`)
    }
  }
  return lines.length > 0 ? `${lines.join(NL)}${NL}` : ''
}
