import kleur from 'kleur'
import mitt from 'mitt'
import pLimit from 'p-limit'

type Events = {
  start: { id: number }
  done: { id: number; value: number }
  afterOff: string
}

kleur.enabled = true

function delayMicrotasks(turns: number): Promise<void> {
  let p = Promise.resolve()
  for (let i = 0; i < turns; i++) {
    p = p.then(() => undefined)
  }
  return p
}

async function run(): Promise<void> {
  const emitter = mitt<Events>()
  const log: string[] = []
  let wildcardCount = 0

  const onAfterOff = (msg: string): void => {
    log.push(`afterOff:${msg}`)
  }

  emitter.on('*', (type, event) => {
    wildcardCount += 1
    if (type === 'start') {
      const payload = event as Events['start']
      log.push(`*start:${payload.id}`)
    }
  })

  emitter.on('done', (payload) => {
    log.push(`done:${payload.id}=${payload.value}`)
  })

  emitter.on('afterOff', onAfterOff)
  emitter.emit('afterOff', 'first')
  emitter.off('afterOff', onAfterOff)
  emitter.emit('afterOff', 'ignored')

  const limit = pLimit(3)
  let inFlight = 0
  let maxInFlight = 0

  const tasks: Promise<number>[] = []
  for (let i = 1; i <= 12; i++) {
    const id = i
    tasks.push(
      limit(async () => {
        inFlight += 1
        if (inFlight > maxInFlight) maxInFlight = inFlight
        emitter.emit('start', { id })
        await delayMicrotasks(2 + (id % 3))
        const value = id * 10
        emitter.emit('done', { id, value })
        inFlight -= 1
        return value
      }),
    )
  }

  const results = await Promise.all(tasks)
  let total = 0
  for (let i = 0; i < results.length; i++) {
    total += results[i]
  }

  const okBadge = kleur.bold().green('OK')
  const metaBadge = kleur.cyan().underline(`sum=${total}`)
  const limitStatus = maxInFlight <= 3 ? 'PASS' : 'FAIL'

  console.log(`LIMIT: ${limitStatus} maxInFlight=${maxInFlight} active=${limit.activeCount}`)
  console.log(`WILDCARD: ${wildcardCount}`)
  console.log(`TOTAL: ${total}`)
  console.log(`BADGE: ${okBadge} ${metaBadge}`)
  console.log(`LOG: ${log.join(',')}`)
}

run()
