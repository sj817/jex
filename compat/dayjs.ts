const MS_SEC = 1e3
const MS_MIN = 6e4
const MS_HOUR = 36e5
const MS_DAY = 864e5
const MS_WEEK = 6048e5
const MS_400_YEARS = 12622780800000
const INVALID_DATE = 'Invalid Date'
const ISO_DEFAULT = 'YYYY-MM-DDTHH:mm:ssZ'

const REGEX_PARSE =
  /^(\d{4})[-/]?(\d{1,2})?[-/]?(\d{0,2})[Tt\s]*(\d{1,2})?:?(\d{1,2})?:?(\d{1,2})?[.:]?(\d+)?$/
const REGEX_FORMAT =
  /\[([^\]]+)]|YYYY|YY|M{1,4}|D{1,2}|d{1,4}|H{1,2}|h{1,2}|a|A|m{1,2}|s{1,2}|Z{1,2}|SSS/g

const WEEKDAYS = [
  'Sunday',
  'Monday',
  'Tuesday',
  'Wednesday',
  'Thursday',
  'Friday',
  'Saturday',
] as const

const MONTHS = [
  'January',
  'February',
  'March',
  'April',
  'May',
  'June',
  'July',
  'August',
  'September',
  'October',
  'November',
  'December',
] as const

export type ConfigType = string | number | Date | Dayjs | null | undefined
export type UnitType = string

export interface DayjsConfig {
  date?: ConfigType
  locale?: string
  utc?: boolean
  x?: Record<string, unknown>
}

export interface DayjsLocale {
  name: string
  weekdays: readonly string[]
  months: readonly string[]
  weekdaysShort?: readonly string[]
  weekdaysMin?: readonly string[]
  monthsShort?: readonly string[]
  weekStart?: number
  invalidDate?: string
  ordinal?: (n: number) => string
}

export type PluginFunc<T = unknown> = ((
  option: T,
  dayjsClass: typeof Dayjs,
  dayjsFactory: DayjsFactory,
) => void) & { $i?: boolean }

export interface DayjsFactory {
  (date?: ConfigType, format?: string | DayjsConfig): Dayjs
  extend<T = unknown>(plugin: PluginFunc<T>, option?: T): DayjsFactory
  isDayjs(v: unknown): v is Dayjs
  unix(seconds: number): Dayjs
  locale(preset?: string | DayjsLocale, object?: DayjsLocale | null, isLocal?: boolean): string
  en: DayjsLocale
  Ls: Record<string, DayjsLocale>
}

const SHORT_UNITS: Record<string, string> = {
  M: 'month',
  y: 'year',
  w: 'week',
  d: 'day',
  D: 'date',
  h: 'hour',
  m: 'minute',
  s: 'second',
  ms: 'millisecond',
  Q: 'quarter',
}

const enLocale: DayjsLocale = {
  name: 'en',
  weekdays: WEEKDAYS,
  months: MONTHS,
  ordinal(n: number): string {
    const s = ['th', 'st', 'nd', 'rd']
    const v = n % 100
    return `[${n}${s[(v - 20) % 10] || s[v] || s[0]}]`
  },
}

let globalLocale = 'en'
const locales: Record<string, DayjsLocale> = { en: enLocale }

function normalizeUnit(unit?: string): string {
  if (!unit) return ''
  const mapped = SHORT_UNITS[unit]
  return mapped || String(unit).toLowerCase().replace(/s$/, '')
}

function padStart(val: number | string, length: number, pad = '0'): string {
  const s = String(val)
  if (!s || s.length >= length) return s
  return pad.repeat(length - s.length) + s
}

function formatZoneOffset(offsetMinutes: number): string {
  const negMinutes = -offsetMinutes
  const absMin = Math.abs(negMinutes)
  const sign = negMinutes <= 0 ? '+' : '-'
  return `${sign}${padStart(Math.floor(absMin / 60), 2)}:${padStart(absMin % 60, 2)}`
}

function absFloor(n: number): number {
  return n < 0 ? Math.ceil(n) || 0 : Math.floor(n)
}

function makeDate(
  y: number,
  M: number,
  D: number,
  H: number,
  m: number,
  s: number,
  ms: number,
  utc: boolean,
): Date {
  if (y >= 0 && y <= 99) {
    const shifted = utc
      ? Date.UTC(y + 400, M, D, H, m, s, ms)
      : new Date(y + 400, M, D, H, m, s, ms).getTime()
    return new Date(shifted - MS_400_YEARS)
  }
  return utc ? new Date(Date.UTC(y, M, D, H, m, s, ms)) : new Date(y, M, D, H, m, s, ms)
}

function parseDateInput(input: ConfigType, utc: boolean): Date {
  if (input === null) return new Date(Number.NaN)
  if (input === undefined) return new Date()
  if (input instanceof Date) return new Date(input.getTime())
  if (isDayjs(input)) return new Date(input.valueOf())
  if (typeof input === 'string' && !/Z$/i.test(input)) {
    const match = REGEX_PARSE.exec(input)
    if (match) {
      const y = Number(match[1])
      const M = match[2] ? Number(match[2]) - 1 : 0
      const D = match[3] ? Number(match[3]) : 1
      const H = match[4] ? Number(match[4]) : 0
      const m = match[5] ? Number(match[5]) : 0
      const s = match[6] ? Number(match[6]) : 0
      const ms = match[7] ? Number(match[7].slice(0, 3)) : 0
      return makeDate(y, M, D, H, m, s, ms, utc)
    }
  }
  return new Date(input as string | number)
}

function daysInYearMonth(y: number, M: number, utc: boolean): number {
  const end = makeDate(y, M + 1, 0, 0, 0, 0, 0, utc)
  return utc ? end.getUTCDate() : end.getDate()
}

function monthDiff(a: Dayjs, b: Dayjs): number {
  if (a.$D < b.$D) return -monthDiff(b, a)
  const whole = (b.$y - a.$y) * 12 + (b.$M - a.$M)
  const anchor = a.clone().add(whole, 'month').valueOf()
  const c = b.valueOf() - anchor < 0
  const anchor2 = a
    .clone()
    .add(whole + (c ? -1 : 1), 'month')
    .valueOf()
  const denom = c ? anchor - anchor2 : anchor2 - anchor
  return +(-(whole + (b.valueOf() - anchor) / denom) || 0)
}

function resolveLocale(
  preset?: string | DayjsLocale,
  object?: DayjsLocale | null,
  isLocal?: boolean,
): string {
  if (!preset) return globalLocale
  let resolved: string | undefined
  if (typeof preset === 'string') {
    const lower = preset.toLowerCase()
    if (locales[lower]) resolved = lower
    if (object) {
      locales[lower] = object
      resolved = lower
    }
    if (!resolved && lower.includes('-')) {
      return resolveLocale(lower.split('-')[0], null, isLocal)
    }
  } else {
    locales[preset.name] = preset
    resolved = preset.name
  }
  if (!isLocal && resolved) globalLocale = resolved
  return resolved || globalLocale
}

export function isDayjs(v: unknown): v is Dayjs {
  if (v instanceof Dayjs) return true
  return Boolean(v && typeof v === 'object' && (v as Record<string, unknown>).$isDayjsObject)
}

function buildClampedYearMonth(src: Dayjs, targetY: number, targetM: number): Dayjs {
  const first = makeDate(targetY, targetM, 1, 0, 0, 0, 0, src.$u)
  const ty = src.$u ? first.getUTCFullYear() : first.getFullYear()
  const tm = src.$u ? first.getUTCMonth() : first.getMonth()
  const clampedD = Math.min(src.$D, daysInYearMonth(ty, tm, src.$u))
  const d = makeDate(ty, tm, clampedD, src.$H, src.$m, src.$s, src.$ms, src.$u)
  return new Dayjs({ date: d, locale: src.$L, utc: src.$u })
}

function formatToken(d: Dayjs, token: string, zoneStr: string, loc: DayjsLocale): string {
  const months = loc.months
  const weekdays = loc.weekdays
  const map: Record<string, string> = {
    YY: String(d.$y).slice(-2),
    YYYY: padStart(d.$y, 4),
    M: String(d.$M + 1),
    MM: padStart(d.$M + 1, 2),
    MMM: loc.monthsShort ? loc.monthsShort[d.$M] : months[d.$M].slice(0, 3),
    MMMM: months[d.$M],
    D: String(d.$D),
    DD: padStart(d.$D, 2),
    d: String(d.$W),
    dd: loc.weekdaysMin ? loc.weekdaysMin[d.$W] : weekdays[d.$W].slice(0, 2),
    ddd: loc.weekdaysShort ? loc.weekdaysShort[d.$W] : weekdays[d.$W].slice(0, 3),
    dddd: weekdays[d.$W],
    H: String(d.$H),
    HH: padStart(d.$H, 2),
    h: String(d.$H % 12 || 12),
    hh: padStart(d.$H % 12 || 12, 2),
    a: d.$H < 12 ? 'am' : 'pm',
    A: d.$H < 12 ? 'AM' : 'PM',
    m: String(d.$m),
    mm: padStart(d.$m, 2),
    s: String(d.$s),
    ss: padStart(d.$s, 2),
    SSS: padStart(d.$ms, 3),
    Z: zoneStr,
    ZZ: zoneStr.replace(':', ''),
  }
  return map[token] ?? token
}

const utils = {
  s: padStart,
  z: (d: Dayjs) => formatZoneOffset(d.utcOffset()),
  m: monthDiff,
  a: absFloor,
  p: normalizeUnit,
  u: (v: unknown): v is undefined => v === undefined,
  i: isDayjs,
  w: (date: ConfigType, inst: Dayjs) => new Dayjs({ date, locale: inst.$L, utc: inst.$u }),
}

export class Dayjs {
  readonly $L: string
  readonly $u: boolean
  readonly $d: Date
  readonly $y: number
  readonly $M: number
  readonly $D: number
  readonly $W: number
  readonly $H: number
  readonly $m: number
  readonly $s: number
  readonly $ms: number
  readonly $isDayjsObject = true

  constructor(cfg: DayjsConfig = {}) {
    this.$L = resolveLocale(cfg.locale, null, true)
    this.$u = Boolean(cfg.utc)
    const d = parseDateInput(cfg.date, this.$u)
    this.$d = d
    this.$y = this.$u ? d.getUTCFullYear() : d.getFullYear()
    this.$M = this.$u ? d.getUTCMonth() : d.getMonth()
    this.$D = this.$u ? d.getUTCDate() : d.getDate()
    this.$W = this.$u ? d.getUTCDay() : d.getDay()
    this.$H = this.$u ? d.getUTCHours() : d.getHours()
    this.$m = this.$u ? d.getUTCMinutes() : d.getMinutes()
    this.$s = this.$u ? d.getUTCSeconds() : d.getSeconds()
    this.$ms = this.$u ? d.getUTCMilliseconds() : d.getMilliseconds()
  }

  $utils() {
    return utils
  }
  $locale(): DayjsLocale {
    return locales[this.$L] || enLocale
  }
  isValid(): boolean {
    return !Number.isNaN(this.$d.getTime())
  }
  clone(): Dayjs {
    return new Dayjs({ date: this.$d, locale: this.$L, utc: this.$u })
  }
  valueOf(): number {
    return this.$d.getTime()
  }
  unix(): number {
    return Math.floor(this.valueOf() / MS_SEC)
  }
  toDate(): Date {
    return new Date(this.valueOf())
  }
  toISOString(): string {
    return this.$d.toISOString()
  }
  toJSON(): string | null {
    return this.isValid() ? this.toISOString() : null
  }
  toString(): string {
    return this.$d.toUTCString()
  }
  utcOffset(): number {
    if (this.$u) return 0
    const off = this.$d.getTimezoneOffset()
    return Number.isNaN(off) ? Number.NaN : -Math.round(off / 15) * 15 || 0
  }
  daysInMonth(): number {
    return this.isValid() ? daysInYearMonth(this.$y, this.$M, this.$u) : Number.NaN
  }

  year<T extends number | undefined = undefined>(v?: T): T extends number ? Dayjs : number {
    return (v === undefined ? this.$y : this.set('year', v)) as T extends number ? Dayjs : number
  }
  month<T extends number | undefined = undefined>(v?: T): T extends number ? Dayjs : number {
    return (v === undefined ? this.$M : this.set('month', v)) as T extends number ? Dayjs : number
  }
  date<T extends number | undefined = undefined>(v?: T): T extends number ? Dayjs : number {
    return (v === undefined ? this.$D : this.set('date', v)) as T extends number ? Dayjs : number
  }
  day<T extends number | undefined = undefined>(v?: T): T extends number ? Dayjs : number {
    return (v === undefined ? this.$W : this.set('day', v)) as T extends number ? Dayjs : number
  }
  hour<T extends number | undefined = undefined>(v?: T): T extends number ? Dayjs : number {
    return (v === undefined ? this.$H : this.set('hour', v)) as T extends number ? Dayjs : number
  }
  minute<T extends number | undefined = undefined>(v?: T): T extends number ? Dayjs : number {
    return (v === undefined ? this.$m : this.set('minute', v)) as T extends number ? Dayjs : number
  }
  second<T extends number | undefined = undefined>(v?: T): T extends number ? Dayjs : number {
    return (v === undefined ? this.$s : this.set('second', v)) as T extends number ? Dayjs : number
  }
  millisecond<T extends number | undefined = undefined>(v?: T): T extends number ? Dayjs : number {
    return (v === undefined ? this.$ms : this.set('millisecond', v)) as T extends number
      ? Dayjs
      : number
  }

  get(unit: UnitType): number {
    const map: Record<string, number> = {
      year: this.$y,
      month: this.$M,
      date: this.$D,
      day: this.$W,
      hour: this.$H,
      minute: this.$m,
      second: this.$s,
      millisecond: this.$ms,
    }
    const u = normalizeUnit(unit)
    return u in map ? map[u] : Number.NaN
  }

  set(unit: UnitType, value: number): Dayjs {
    const u = normalizeUnit(unit)
    const n = Number(value)
    if (!this.isValid() && u !== 'year') return this.clone()
    if (u === 'year') {
      if (!this.isValid()) {
        return new Dayjs({
          date: makeDate(n, 0, 1, 0, 0, 0, 0, this.$u),
          locale: this.$L,
          utc: this.$u,
        })
      }
      return buildClampedYearMonth(this, n, this.$M)
    }
    if (u === 'month') return buildClampedYearMonth(this, this.$y, n)
    let D = this.$D
    let H = this.$H
    let m = this.$m
    let s = this.$s
    let ms = this.$ms
    if (u === 'date') D = n
    else if (u === 'day') D = this.$D + (n - this.$W)
    else if (u === 'hour') H = n
    else if (u === 'minute') m = n
    else if (u === 'second') s = n
    else if (u === 'millisecond') ms = n
    else return this.clone()
    const d = makeDate(this.$y, this.$M, D, H, m, s, ms, this.$u)
    return new Dayjs({ date: d, locale: this.$L, utc: this.$u })
  }

  add(value: number, unit?: UnitType): Dayjs {
    const n = Number(value)
    const u = normalizeUnit(unit)
    if (!this.isValid()) return this.clone()
    if (u === 'month') return this.set('month', this.$M + n)
    if (u === 'quarter') return this.set('month', this.$M + n * 3)
    if (u === 'year') return this.set('year', this.$y + n)
    if (u === 'day') return this.set('date', this.$D + Math.round(n))
    if (u === 'week') return this.set('date', this.$D + Math.round(n * 7))
    const step = u === 'hour' ? MS_HOUR : u === 'minute' ? MS_MIN : u === 'second' ? MS_SEC : 1
    return new Dayjs({ date: this.valueOf() + n * step, locale: this.$L, utc: this.$u })
  }

  subtract(value: number, unit?: UnitType): Dayjs {
    return this.add(-1 * value, unit)
  }

  startOf(unit?: UnitType, isStartOf = true): Dayjs {
    if (!this.isValid()) return this.clone()
    const u = normalizeUnit(unit)
    const s = isStartOf
    const h = s ? 0 : 23
    const mi = s ? 0 : 59
    const se = s ? 0 : 59
    const ms = s ? 0 : 999
    let d: Date
    if (u === 'year') d = makeDate(this.$y, s ? 0 : 11, s ? 1 : 31, h, mi, se, ms, this.$u)
    else if (u === 'quarter') {
      const qm = Math.floor(this.$M / 3) * 3
      d = makeDate(this.$y, s ? qm : qm + 3, s ? 1 : 0, h, mi, se, ms, this.$u)
    } else if (u === 'month')
      d = makeDate(this.$y, s ? this.$M : this.$M + 1, s ? 1 : 0, h, mi, se, ms, this.$u)
    else if (u === 'week') {
      const ws = this.$locale().weekStart || 0
      const diff = (this.$W < ws ? this.$W + 7 : this.$W) - ws
      d = makeDate(
        this.$y,
        this.$M,
        s ? this.$D - diff : this.$D + (6 - diff),
        h,
        mi,
        se,
        ms,
        this.$u,
      )
    } else if (u === 'day' || u === 'date')
      d = makeDate(this.$y, this.$M, this.$D, h, mi, se, ms, this.$u)
    else if (u === 'hour') d = makeDate(this.$y, this.$M, this.$D, this.$H, mi, se, ms, this.$u)
    else if (u === 'minute')
      d = makeDate(this.$y, this.$M, this.$D, this.$H, this.$m, se, ms, this.$u)
    else if (u === 'second')
      d = makeDate(this.$y, this.$M, this.$D, this.$H, this.$m, this.$s, ms, this.$u)
    else return this.clone()
    return new Dayjs({ date: d, locale: this.$L, utc: this.$u })
  }

  endOf(unit?: UnitType): Dayjs {
    return this.startOf(unit, false)
  }

  format(template?: string): string {
    const loc = this.$locale()
    if (!this.isValid()) return loc.invalidDate || INVALID_DATE
    const tpl = template || ISO_DEFAULT
    const zoneStr = formatZoneOffset(this.utcOffset())
    return tpl.replace(REGEX_FORMAT, (match: string, escaped?: string) =>
      escaped ? escaped : formatToken(this, match, zoneStr, loc),
    )
  }

  diff(input?: ConfigType, unit?: UnitType, float?: boolean): number {
    const u = normalizeUnit(unit)
    const that = createDayjs(input)
    const zoneDelta = (that.utcOffset() - this.utcOffset()) * MS_MIN
    const diffMs = this.valueOf() - that.valueOf()
    let res: number
    if (u === 'year') res = monthDiff(this, that) / 12
    else if (u === 'month') res = monthDiff(this, that)
    else if (u === 'quarter') res = monthDiff(this, that) / 3
    else if (u === 'week') res = (diffMs - zoneDelta) / MS_WEEK
    else if (u === 'day') res = (diffMs - zoneDelta) / MS_DAY
    else if (u === 'hour') res = diffMs / MS_HOUR
    else if (u === 'minute') res = diffMs / MS_MIN
    else if (u === 'second') res = diffMs / MS_SEC
    else res = diffMs
    return float ? res : absFloor(res)
  }

  isSame(that?: ConfigType, unit?: UnitType): boolean {
    const other = createDayjs(that).valueOf()
    return this.startOf(unit).valueOf() <= other && other <= this.endOf(unit).valueOf()
  }

  isAfter(that?: ConfigType, unit?: UnitType): boolean {
    return createDayjs(that).valueOf() < this.startOf(unit).valueOf()
  }

  isBefore(that?: ConfigType, unit?: UnitType): boolean {
    return this.endOf(unit).valueOf() < createDayjs(that).valueOf()
  }

  locale(preset?: string | DayjsLocale, object?: DayjsLocale): string | Dayjs {
    if (!preset) return this.$L
    const next = resolveLocale(preset, object, true)
    return new Dayjs({ date: this.$d, locale: next || this.$L, utc: this.$u })
  }
}

function createDayjs(date?: ConfigType, format?: string | DayjsConfig): Dayjs {
  if (isDayjs(date)) return date.clone()
  const cfg: DayjsConfig = format && typeof format === 'object' ? { ...format, date } : { date }
  return new Dayjs(cfg)
}

function unix(seconds: number): Dayjs {
  return createDayjs(seconds * MS_SEC)
}

function extendDayjs<T = unknown>(
  this: DayjsFactory,
  plugin: PluginFunc<T>,
  option?: T,
): DayjsFactory {
  if (!plugin.$i) {
    plugin(option as T, Dayjs, this)
    plugin.$i = true
  }
  return this
}

const dayjs = createDayjs as unknown as DayjsFactory
dayjs.isDayjs = isDayjs
dayjs.unix = unix
dayjs.locale = resolveLocale
dayjs.en = enLocale
dayjs.Ls = locales
dayjs.extend = extendDayjs

export { dayjs, unix }
export default dayjs
