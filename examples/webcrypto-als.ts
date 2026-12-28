import { AsyncLocalStorage } from 'node:async_hooks'
import dc from 'node:diagnostics_channel'
import { Readable } from 'node:stream'
import consumers from 'node:stream/consumers'

async function main() {
  const tag = process.argv[2] ?? 'Jex'
  const als = new AsyncLocalStorage()
  const ch = dc.channel('jex.demo')
  const events: string[] = []
  const onMsg = (msg: any, name: string) => {
    events.push(`${name}:${msg}`)
  }
  ch.subscribe(onMsg)

  const summary = await als.run(`req-${tag}`, async () => {
    const hashBuf = await crypto.subtle.digest('SHA-256', new TextEncoder().encode(tag))
    const hashHex = Buffer.from(hashBuf).toString('hex').slice(0, 12)

    const kp = (await crypto.subtle.generateKey({ name: 'Ed25519' }, true, [
      'sign',
      'verify',
    ])) as { publicKey: CryptoKey; privateKey: CryptoKey }
    const data = new TextEncoder().encode(`payload:${tag}`)
    const sig = await crypto.subtle.sign({ name: 'Ed25519' }, kp.privateKey, data)
    const ok = await crypto.subtle.verify({ name: 'Ed25519' }, kp.publicKey, sig, data)

    const parsed = (await consumers.json(
      Readable.from([`{"who":"${tag}","ok":${ok}}`], { objectMode: false }),
    )) as { who: string; ok: boolean }

    ch.publish(`${als.getStore()}:${parsed.who}`)
    return `${als.getStore()} ${hashHex} ${parsed.ok}`
  })

  ch.unsubscribe(onMsg)
  console.log(summary, events.join(','), als.getStore())
}

main()
