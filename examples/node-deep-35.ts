import { tracingChannel } from 'node:diagnostics_channel'
import { mkdtempSync, rmSync, writeFileSync } from 'node:fs'
import { watch as watchAsync } from 'node:fs/promises'
import { maxHeaderSize, validateHeaderName } from 'node:http'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { PerformanceObserver, performance } from 'node:perf_hooks'
import { Readable } from 'node:stream'
import { aborted } from 'node:util'

// 1. JSON.parse reviver + RegExp named groups / lookbehind
const parsed = JSON.parse('{"a":2,"drop":9,"b":[3,4]}', (k: string, v: any) =>
  k === 'drop' ? undefined : typeof v === 'number' ? v * 10 : v,
)
const formatted = '2026-12-28'.replace(/(?<y>\d{4})-(?<m>\d{2})-(?<d>\d{2})/, '$<d>/$<m>/$<y>')
const price = 'price:$42 cost:99'.match(/(?<=\$)\d+/)?.[0]

// 2. Readable.from(asyncGen) & toWeb / fromWeb
async function* words() {
  yield 'hello'
  yield ' '
  yield 'jex'
}
let text = ''
for await (const chunk of Readable.fromWeb(Readable.toWeb(Readable.from(words())))) {
  text += chunk.toString()
}

// 3. URLPattern + http validation + util.aborted
const pat = new URLPattern('https://example.com/api/:ver/*')
const hit = pat.exec('https://example.com/api/v2/items/7')
validateHeaderName('x-jex-ok')
const ac = new AbortController()
const waitAbort = aborted(ac.signal, {})
ac.abort()
const abEv: any = await waitAbort

// 4. tracingChannel & PerformanceObserver
const tc = tracingChannel('jex.demo35')
const traceLog: string[] = []
const subs = {
  start(m: any) {
    traceLog.push(`s:${m.name}`)
  },
  end(m: any) {
    traceLog.push(`e:${m.result}`)
  },
}
tc.subscribe(subs)
const sum = tc.traceSync((a: number, b: number) => a + b, { name: 'add' }, null, 19, 23)
tc.unsubscribe(subs)

const marks: string[] = []
let obsRef: any = null
await new Promise((resolve) => {
  obsRef = new PerformanceObserver((list: any) => {
    for (const e of list.getEntries()) marks.push(e.name)
    resolve(undefined)
  })
  obsRef.observe({ entryTypes: ['mark'] })
  performance.mark('demo35-mark')
})
obsRef.disconnect()

// 5. fs.promises.watch
const dir = mkdtempSync(join(tmpdir(), 'jex-watch35-'))
let watched = ''
try {
  const file = join(dir, 'note.txt')
  writeFileSync(file, 'v1')
  setTimeout(() => writeFileSync(file, 'v2-changed'), 25)
  for await (const ev of watchAsync(file)) {
    watched = ev.eventType
    break
  }
} finally {
  rmSync(dir, { recursive: true, force: true })
}

console.log('json:', JSON.stringify(parsed), 're:', formatted, price)
console.log('stream:', text, 'urlp:', hit?.pathname.groups.ver, hit?.pathname.groups['0'])
console.log('http:', maxHeaderSize, 'abort:', abEv?.type)
console.log('obs:', sum, traceLog.join(','), marks.join(','), 'watch:', watched === 'change' || watched === 'rename')
