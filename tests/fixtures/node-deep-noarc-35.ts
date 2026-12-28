import { maxHeaderSize, validateHeaderName, validateHeaderValue } from 'node:http'

function run(rounds: number) {
  let total = 0
  const pat = new URLPattern('https://jex.local/p/:id')
  for (let i = 0; i < rounds; i++) {
    const o = JSON.parse('{"a":2,"drop":9}', (k: string, v: any) =>
      k === 'drop' ? undefined : typeof v === 'number' ? v * 3 : v,
    )
    total += o.a
    const m: any = 'item:$5'.match(/(?<=\$)(?<val>\d+)/)
    total += Number(m.groups.val)
    const ex: any = pat.exec('https://jex.local/p/4')
    total += Number(ex.pathname.groups.id)
    validateHeaderName('x-jex-test')
    validateHeaderValue('x-jex-test', 'ok')
    if (maxHeaderSize === 16384 && pat instanceof URLPattern) total += 1
  }
  return total
}

console.log('NOARC35:', run(process.argv[2] === 'long' ? 80 : 5))
