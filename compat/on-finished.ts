// Acyclic ARC-safe implementation of on-finished (used by body-parser, finalhandler, send, express).
// Uses a module-level Map + stateless event callbacks reading `this` so zero msg <-> listener cycles form.

interface FinishMsg {
  headersSent?: boolean
  writableEnded?: boolean
  writableFinished?: boolean
  finished?: boolean
  complete?: boolean
  readableEnded?: boolean
  destroyed?: boolean
  aborted?: boolean
  on?(ev: string, fn: (...args: unknown[]) => void): unknown
  once?(ev: string, fn: (...args: unknown[]) => void): unknown
}

type FinishListener = (err: unknown, msg: unknown) => void

const pendingMap = new Map<FinishMsg, FinishListener[]>()

function isFinished(msg: FinishMsg | null | undefined): boolean | undefined {
  if (!msg) {
    return undefined
  }
  if (msg.destroyed || msg.aborted) {
    return true
  }
  if (typeof msg.writableEnded === 'boolean') {
    return Boolean(msg.writableEnded || msg.writableFinished || msg.finished)
  }
  if (typeof msg.complete === 'boolean') {
    return Boolean(msg.complete || msg.readableEnded)
  }
  if (typeof msg.finished === 'boolean') {
    return msg.finished
  }
  return undefined
}

function flushFinished(msg: FinishMsg, err: unknown): void {
  const queue = pendingMap.get(msg)
  if (!queue) {
    return
  }
  pendingMap.delete(msg)
  for (let i = 0; i < queue.length; i++) {
    queue[i](err, msg)
  }
}

function onFinishEvent(this: FinishMsg): void {
  flushFinished(this, null)
}

function onErrorEvent(this: FinishMsg, err: unknown): void {
  flushFinished(this, err ?? null)
}

function onFinished(msg: FinishMsg, listener: (err: unknown, msg: FinishMsg) => void): FinishMsg {
  if (isFinished(msg) === true) {
    process.nextTick(listener, null, msg)
    return msg
  }
  let queue = pendingMap.get(msg)
  if (!queue) {
    queue = []
    pendingMap.set(msg, queue)
    if (typeof msg.once === 'function') {
      msg.once('end', onFinishEvent)
      msg.once('finish', onFinishEvent)
      msg.once('close', onFinishEvent)
      msg.once('error', onErrorEvent)
    } else if (typeof msg.on === 'function') {
      msg.on('end', onFinishEvent)
      msg.on('finish', onFinishEvent)
      msg.on('close', onFinishEvent)
      msg.on('error', onErrorEvent)
    }
  }
  queue.push(listener as FinishListener)
  return msg
}

const exported = onFinished as typeof onFinished & {
  isFinished: typeof isFinished
}
exported.isFinished = isFinished

export { isFinished }
export default exported
