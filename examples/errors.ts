function price(value: number) {
  if (value < 0) throw new Error('negative price')
  return value * 2
}

for (const value of [3, -1, 0, 7]) {
  try {
    if (value === 0) continue
    console.log(price(value))
  } catch (err) {
    if (err instanceof Error) console.log(err.message)
  } finally {
    console.log('checked', value)
  }
}
