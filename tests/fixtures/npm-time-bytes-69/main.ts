import bytes from 'bytes'
import dayjs from 'dayjs'
import ms from 'ms'

const BASE_ISO = '2026-06-15T12:30:45.000Z'
const LATER_ISO = '2026-06-18T18:00:00.000Z'

function runParity(): string[] {
  const lines: string[] = []
  const base = dayjs(BASE_ISO)
  const later = dayjs(LATER_ISO)

  // dayjs add / subtract / format / startOf / diff / isBefore
  lines.push(`dayjs.base=${base.format('YYYY-MM-DD HH:mm:ss')}`)
  lines.push(`dayjs.add3d=${base.add(3, 'day').format('YYYY-MM-DD')}`)
  lines.push(`dayjs.add2h=${base.add(2, 'hour').format('HH:mm:ss')}`)
  lines.push(`dayjs.sub1M=${base.subtract(1, 'month').format('YYYY-MM-DD')}`)
  lines.push(`dayjs.sub15m=${base.subtract(15, 'minute').format('YYYY-MM-DD HH:mm')}`)
  lines.push(`dayjs.startDay=${base.startOf('day').format('YYYY-MM-DD HH:mm:ss')}`)
  lines.push(`dayjs.startMonth=${base.startOf('month').format('YYYY-MM-DD')}`)
  lines.push(`dayjs.diffDays=${later.diff(base, 'day')}`)
  lines.push(`dayjs.diffHours=${later.diff(base, 'hour')}`)
  lines.push(`dayjs.isBefore1=${base.isBefore(later)}`)
  lines.push(`dayjs.isBefore2=${later.isBefore(base)}`)
  lines.push(`dayjs.unix=${base.unix()}`)
  lines.push(`dayjs.valueOf=${base.valueOf()}`)

  // ms parse & format
  lines.push(`ms.p2d=${ms('2d')}`)
  lines.push(`ms.p1_5h=${ms('1.5h')}`)
  lines.push(`ms.p10m=${ms('10m')}`)
  lines.push(`ms.p5s=${ms('5s')}`)
  lines.push(`ms.p250ms=${ms('250ms')}`)
  lines.push(`ms.pNeg=${ms('-3 hours')}`)
  lines.push(`ms.f60000=${ms(60000)}`)
  lines.push(`ms.f60000L=${ms(60000, { long: true })}`)
  lines.push(`ms.f2d=${ms(172800000)}`)
  lines.push(`ms.f2dL=${ms(172800000, { long: true })}`)

  // bytes parse & format
  lines.push(`bytes.p1KB=${bytes('1KB')}`)
  lines.push(`bytes.p2_5MB=${bytes('2.5MB')}`)
  lines.push(`bytes.p3GB=${bytes('3GB')}`)
  lines.push(`bytes.p512B=${bytes('512B')}`)
  lines.push(`bytes.p100=${bytes('100')}`)
  lines.push(`bytes.f1024=${bytes(1024)}`)
  lines.push(`bytes.f1048576=${bytes(1048576)}`)
  lines.push(`bytes.fSep=${bytes(1572864, { unitSeparator: ' ' })}`)
  lines.push(`bytes.fDec=${bytes(1572864, { decimalPlaces: 1 })}`)
  lines.push(`bytes.fFix=${bytes(2048, { decimalPlaces: 2, fixedDecimals: true })}`)

  return lines
}

function runBench(iterations: number): string {
  const t0 = Date.now()
  let acc = 0
  for (let i = 0; i < iterations; i++) {
    const d = dayjs(BASE_ISO)
    acc += d.add(i % 7, 'day').diff(d, 'hour')
    acc += Number(ms('2h')) % 100
    acc += (bytes('1.5MB') ?? 0) % 100
  }
  const elapsed = Date.now() - t0
  return `bench iterations=${iterations} acc=${acc} ms=${elapsed}`
}

const args = process.argv.slice(2)
if (args[0] === '--bench') {
  const count = Number(args[1] || '1000')
  console.log(runBench(count))
} else {
  console.log(runParity().join('\n'))
}
