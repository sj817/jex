type Item = { name: string, price: number, quantity: number }

function cart(name: string): Item[] {
  return [
    { name, price: 12, quantity: 2 },
    { name: "tea", price: 8, quantity: 3 }
  ]
}

function total(items: Item[]): number {
  let sum = 0
  for (let i = 0; i < items.length; i++) {
    const item = items[i]
    sum += item.price * item.quantity
  }
  return sum
}

const user = process.argv[2] === undefined ? "Jex" : process.argv[2]
const order = { items: cart("coffee-" + user) }
console.log(order.items[0].name, order.items.length, total(order.items))
