import { fork } from 'node:child_process'
import { dot, tap } from 'node:test/reporters'
import util from 'node:util'

if (process.argv[2] === '--child') {
  process.on('message', (msg: any) => {
    process.send!({ doubled: msg.n * 2, connected: process.connected })
    process.disconnect()
  })
} else {
  const target: any = { count: 10 }
  const p = new Proxy(target, {
    get(obj: any, prop: string) {
      return prop === 'count' ? obj.count + 5 : obj[prop]
    },
    set(obj: any, prop: string, val: any) {
      obj[prop] = val * 2
      return true
    },
  })
  p.count = 20
  const rev = Proxy.revocable({ x: 7 }, {})
  const beforeRev = rev.proxy.x
  rev.revoke()
  let revokedErr = false
  try {
    void rev.proxy.x
  } catch {
    revokedErr = true
  }

  const ipcRes = await new Promise<string>((resolve, reject) => {
    const child = fork(process.argv[1], ['--child'])
    let reply = ''
    child.on('message', (m: any) => {
      reply = `${m.doubled}:${m.connected}`
    })
    child.on('error', reject)
    child.on('exit', (code: any) => resolve(`${reply}:${code}`))
    child.send({ n: 21 })
  })

  const evs = [
    { type: 'test:pass', data: { name: 'alpha', nesting: 0, testNumber: 1, details: { duration_ms: 1 } } },
    { type: 'test:plan', data: { nesting: 0, count: 1 } },
  ]
  let tapOut = ''
  for await (const chunk of tap(evs)) tapOut += chunk
  let dotOut = ''
  for await (const chunk of dot(evs)) dotOut += chunk

  console.log(
    `PROXY=${p.count}:${target.count}:${util.types.isProxy(p)}:${beforeRev}:${revokedErr} IPC=${ipcRes} TAP=${tapOut.includes('ok 1 - alpha')} DOT=${dotOut.trim()}`,
  )
}
