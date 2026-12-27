import { count } from './counter.ts'

export type Order = { quantity: number, unit: number }
export const currency = 'CNY'
export function subtotal(order: Order): number {
  count()
  return order.quantity * order.unit
}

export function unused() {
  return 987654
}
