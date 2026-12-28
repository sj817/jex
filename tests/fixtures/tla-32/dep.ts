export const depOrder: string[] = ['dep-start']

export const depValue = await new Promise<number>((resolve) => {
  setTimeout(() => {
    depOrder.push('dep-resolved')
    resolve(21)
  }, 5)
})

export default await Promise.resolve('dep-default')
