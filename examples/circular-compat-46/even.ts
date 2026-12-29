import { isOdd, oddLabel } from './odd.ts'

export const evenLabel = 'E'
export let evenCalls = 0

export function isEven(n: number): boolean {
  evenCalls += 1
  if (n === 0) return true
  return isOdd(n - 1)
}

export function describeEven(n: number): string {
  return `${evenLabel}/${oddLabel}:${isEven(n)}`
}
