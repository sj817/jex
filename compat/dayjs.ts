import {
  absFloor,
  buildClampedYearMonth,
  type ConfigType,
  type DayjsConfig,
  type DayjsFactory,
  type DayjsLocale,
  daysInYearMonth,
  enLocale,
  formatToken,
  formatZoneOffset,
  INVALID_DATE,
  ISO_DEFAULT,
  locales,
  MS_DAY,
  MS_HOUR,
  MS_MIN,
  MS_SEC,
  MS_WEEK,
  makeDate,
  monthDiff,
  normalizeUnit,
  type PluginFunc,
  parseDateInput,
  REGEX_FORMAT,
  resolveLocale,
  type UnitType,
  utils,
} from './dayjs-utils.ts'

export type {
  ConfigType,
  DayjsConfig,
  DayjsFactory,
  DayjsLocale,
  PluginFunc,
  UnitType,
} from './dayjs-utils.ts'

export function isDayjs(v: unknown): v is Dayjs {
  if (v instanceof Dayjs) {
    return true
  }

  return Boolean(v && typeof v === 'object' && (v as Record<string, unknown>).$isDayjsObject)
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
    if (this.$u) {
      return 0
    }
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
    if (!this.isValid() && u !== 'year') {
      return this.clone()
    }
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
    if (u === 'month') {
      return buildClampedYearMonth(this, this.$y, n)
    }
    let D = this.$D
    let H = this.$H
    let m = this.$m
    let s = this.$s
    let ms = this.$ms
    if (u === 'date') {
      D = n
    } else if (u === 'day') {
      D = this.$D + (n - this.$W)
    } else if (u === 'hour') {
      H = n
    } else if (u === 'minute') {
      m = n
    } else if (u === 'second') {
      s = n
    } else if (u === 'millisecond') {
      ms = n
    } else {
      return this.clone()
    }
    const d = makeDate(this.$y, this.$M, D, H, m, s, ms, this.$u)
    return new Dayjs({ date: d, locale: this.$L, utc: this.$u })
  }

  add(value: number, unit?: UnitType): Dayjs {
    const n = Number(value)
    const u = normalizeUnit(unit)
    if (!this.isValid()) {
      return this.clone()
    }
    if (u === 'month') {
      return this.set('month', this.$M + n)
    }
    if (u === 'quarter') {
      return this.set('month', this.$M + n * 3)
    }

    if (u === 'year') {
      return this.set('year', this.$y + n)
    }
    if (u === 'day') {
      return this.set('date', this.$D + Math.round(n))
    }
    if (u === 'week') {
      return this.set('date', this.$D + Math.round(n * 7))
    }
    let step = 1
    if (u === 'hour') {
      step = MS_HOUR
    } else if (u === 'minute') {
      step = MS_MIN
    } else if (u === 'second') {
      step = MS_SEC
    }
    return new Dayjs({ date: this.valueOf() + n * step, locale: this.$L, utc: this.$u })
  }

  subtract(value: number, unit?: UnitType): Dayjs {
    return this.add(-1 * value, unit)
  }

  startOf(unit?: UnitType, isStartOf = true): Dayjs {
    if (!this.isValid()) {
      return this.clone()
    }
    const u = normalizeUnit(unit)
    const s = isStartOf
    const h = s ? 0 : 23
    const mi = s ? 0 : 59
    const se = s ? 0 : 59
    const ms = s ? 0 : 999
    let d: Date
    if (u === 'year') {
      d = makeDate(this.$y, s ? 0 : 11, s ? 1 : 31, h, mi, se, ms, this.$u)
    } else if (u === 'quarter') {
      const qm = Math.floor(this.$M / 3) * 3
      d = makeDate(this.$y, s ? qm : qm + 3, s ? 1 : 0, h, mi, se, ms, this.$u)
    } else if (u === 'month') {
      d = makeDate(this.$y, s ? this.$M : this.$M + 1, s ? 1 : 0, h, mi, se, ms, this.$u)
    } else if (u === 'week') {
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
    } else if (u === 'day' || u === 'date') {
      d = makeDate(this.$y, this.$M, this.$D, h, mi, se, ms, this.$u)
    } else if (u === 'hour') {
      d = makeDate(this.$y, this.$M, this.$D, this.$H, mi, se, ms, this.$u)
    } else if (u === 'minute') {
      d = makeDate(this.$y, this.$M, this.$D, this.$H, this.$m, se, ms, this.$u)
    } else if (u === 'second') {
      d = makeDate(this.$y, this.$M, this.$D, this.$H, this.$m, this.$s, ms, this.$u)
    } else {
      return this.clone()
    }
    return new Dayjs({ date: d, locale: this.$L, utc: this.$u })
  }

  endOf(unit?: UnitType): Dayjs {
    return this.startOf(unit, false)
  }

  format(template?: string): string {
    const loc = this.$locale()
    if (!this.isValid()) {
      return loc.invalidDate || INVALID_DATE
    }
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
    if (u === 'year') {
      res = monthDiff(this, that) / 12
    } else if (u === 'month') {
      res = monthDiff(this, that)
    } else if (u === 'quarter') {
      res = monthDiff(this, that) / 3
    } else if (u === 'week') {
      res = (diffMs - zoneDelta) / MS_WEEK
    } else if (u === 'day') {
      res = (diffMs - zoneDelta) / MS_DAY
    } else if (u === 'hour') {
      res = diffMs / MS_HOUR
    } else if (u === 'minute') {
      res = diffMs / MS_MIN
    } else if (u === 'second') {
      res = diffMs / MS_SEC
    } else {
      res = diffMs
    }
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
    if (!preset) {
      return this.$L
    }
    const next = resolveLocale(preset, object, true)
    return new Dayjs({ date: this.$d, locale: next || this.$L, utc: this.$u })
  }
}

function createDayjs(date?: ConfigType, format?: string | DayjsConfig): Dayjs {
  if (isDayjs(date)) {
    return date.clone()
  }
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
