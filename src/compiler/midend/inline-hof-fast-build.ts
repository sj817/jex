import { cloneIR } from './inline-helpers.ts'
import type { IR } from './ir.ts'

export type GuardedHofBuildInput = {
  readonly opName: string
  readonly recv: IR
  readonly cb: IR
  readonly initArg: IR | null
  readonly recvSlot: number
  readonly resSlot: number
  readonly lenSlot: number
  readonly idxSlot: number
  readonly elemSlot: number
  readonly foundSlot: number
  readonly cbStmts: readonly IR[]
  readonly cbRet: IR
}

export function buildGuardedHofLoop(input: GuardedHofBuildInput): { preStmts: IR[]; retExpr: IR } {
  const {
    opName,
    recv,
    cb,
    initArg,
    recvSlot,
    resSlot,
    lenSlot,
    idxSlot,
    elemSlot,
    foundSlot,
    cbStmts,
    cbRet,
  } = input

  const isFind = opName === 'find'
  const isFilter = opName === 'filter'
  const isMap = opName === 'map'
  const isForEach = opName === 'forEach'
  const isReduce = opName === 'reduce'

  const loopUpdate: IR = ['set', idxSlot, ['|', ['+', ['local', idxSlot], ['num', 1]], ['num', 0]]]
  const elemLoad: IR = ['set', elemSlot, ['get', ['local', recvSlot], ['local', idxSlot]]]
  const fullCond: IR = ['<', ['local', idxSlot], ['local', lenSlot]]

  const fastBody: IR[] = [
    ['init', lenSlot, ['|', ['get', ['local', recvSlot], ['str', 'length']], ['num', 0]]],
    ['init', idxSlot, ['num', 0]],
    ['init', elemSlot, ['undefined']],
  ]

  if (isFind) {
    fastBody.push(['init', foundSlot, ['bool', false]])
    fastBody.push([
      'while',
      ['lazy', '&&', fullCond, ['!', ['local', foundSlot]]],
      [
        'block',
        elemLoad,
        ...cbStmts,
        [
          'if',
          cbRet,
          ['block', ['set', foundSlot, ['bool', true]], ['set', resSlot, ['local', elemSlot]]],
        ],
      ],
      loopUpdate,
    ])
  } else if (isFilter) {
    fastBody.push(['set', resSlot, ['array']])
    fastBody.push([
      'while',
      fullCond,
      [
        'block',
        elemLoad,
        ...cbStmts,
        ['if', cbRet, ['discard', ['method', 'push', ['local', resSlot], ['local', elemSlot]]]],
      ],
      loopUpdate,
    ])
  } else if (isMap) {
    fastBody.push(['set', resSlot, ['array']])
    fastBody.push([
      'while',
      fullCond,
      ['block', elemLoad, ...cbStmts, ['discard', ['method', 'push', ['local', resSlot], cbRet]]],
      loopUpdate,
    ])
  } else if (isForEach) {
    fastBody.push([
      'while',
      fullCond,
      ['block', elemLoad, ...cbStmts, ['discard', cbRet]],
      loopUpdate,
    ])
  } else if (isReduce) {
    fastBody.push([
      'while',
      fullCond,
      ['block', elemLoad, ...cbStmts, ['set', resSlot, cbRet]],
      loopUpdate,
    ])
  } else {
    fastBody.push([
      'while',
      ['lazy', '&&', fullCond, opName === 'every' ? ['local', resSlot] : ['!', ['local', resSlot]]],
      ['block', elemLoad, ...cbStmts, ['set', resSlot, ['!', ['!', cbRet]]]],
      loopUpdate,
    ])
  }

  fastBody.push(['set', elemSlot, ['undefined']])

  const slowStmt: IR = isReduce
    ? ['set', resSlot, ['method', opName, ['local', recvSlot], cloneIR(cb), ['local', resSlot]]]
    : ['set', resSlot, ['method', opName, ['local', recvSlot], cloneIR(cb)]]

  let initRes: IR
  if (isReduce && initArg) {
    initRes = initArg
  } else if (isFind || isFilter || isMap || isForEach) {
    initRes = ['undefined']
  } else {
    initRes = ['bool', opName === 'every']
  }

  return {
    preStmts: [
      ['init', recvSlot, recv],
      ['init', resSlot, initRes],
      ['if', ['isArray', ['local', recvSlot]], ['block', ...fastBody], slowStmt],
      ['set', recvSlot, ['undefined']],
    ],
    retExpr: ['local', resSlot],
  }
}
