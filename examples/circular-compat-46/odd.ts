import { evenLabel, isEven } from './even.ts'

export const oddLabel = 'O'
export let oddCalls = 0

export function isOdd(n: number): boolean {
  oddCalls += 1
  if (n === 0) return false
  return isEven(n - 1)
}

export function describeOdd(n: number): string {
  return `${oddLabel}/${evenLabel}:${isOdd(n)}`
}
