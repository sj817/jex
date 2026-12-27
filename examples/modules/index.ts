import price, { currency, subtotal } from './shop.ts'
import * as counter from './counter.ts'
import type { Order } from './math.ts'

const order: Order = { quantity: 3, unit: 12 }
console.log(currency, subtotal(order), price(order), counter.calls)
