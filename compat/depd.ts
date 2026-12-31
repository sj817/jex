interface DeprecateFn {
  (...args: unknown[]): void
  _namespace: string
  _file: string
  _ignored: boolean
  function<T>(fn: T, message?: string): T
  property(obj: unknown, prop: string, message?: string): void
}

function depd(namespace: string): DeprecateFn {
  function deprecate(): void {}
  const fn = deprecate as unknown as DeprecateFn
  fn._namespace = namespace
  fn._file = ''
  fn._ignored = true
  fn.function = <T>(target: T): T => {
    if (typeof target !== 'function') {
      throw new TypeError('argument fn must be a function')
    }
    return target
  }
  fn.property = (): void => {}
  return fn
}

export default depd
