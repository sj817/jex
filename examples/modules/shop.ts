import { subtotal } from './math.ts'
import type { Order } from './math.ts'
export * from './math.ts'

const fee = 2
export default function price(order: Order) {
  return subtotal(order) + fee
}
