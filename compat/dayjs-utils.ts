import type { Dayjs } from './dayjs.ts'

export const MS_SEC = 1e3
export const MS_MIN = 6e4
export const MS_HOUR = 36e5
export const MS_DAY = 864e5
export const MS_WEEK = 6048e5
export const MS_400_YEARS = 12622780800000
export const INVALID_DATE = 'Invalid Date'
export const ISO_DEFAULT = 'YYYY-MM-DDTHH:mm:ssZ'

export const REGEX_PARSE =
  /^(\d{4})[-/]?(\d{1,2})?[-/]?(\d{0,2})[Tt\s]*(\d{1,2})?:?(\d{1,2})?:?(\d{1,2})?[.:]?(\d+)?$/
export const REGEX_FORMAT =
  /\[([^\]]+)]|YYYY|YY|M{1,4}|D{1,2}|d{1,4}|H{1,2}|h{1,2}|a|A|m{1,2}|s{1,2}|Z{1,2}|SSS/g

export const WEEKDAYS = [
  'Sunday',
  'Monday',
  'Tuesday',
  'Wednesday',
  'Thursday',
  'Friday',
  'Saturday',
] as const

export const MONTHS = [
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

export const SHORT_UNITS: Record<string, string> = {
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

export const enLocale: DayjsLocale = {
  name: 'en',
  weekdays: WEEKDAYS,
  months: MONTHS,
  ordinal(n: number): string {
    const s = ['th', 'st', 'nd', 'rd']
    const v = n % 100
    return `[${n}${s[(v - 20) % 10] || s[v] || s[0]}]`
  },
}

export let globalLocale = 'en'
export const locales: Record<string, DayjsLocale> = { en: enLocale }
export function setGlobalLocale(name: string): void {
  globalLocale = name
}

export function normalizeUnit(unit?: string): string {
  if (!unit) {
    return ''
  }
  const mapped = SHORT_UNITS[unit]
  return mapped || String(unit).toLowerCase().replace(/s$/, '')
}

export function padStart(val: number | string, length: number, pad = '0'): string {
  const s = String(val)
  if (!s || s.length >= length) {
    return s
  }
  return pad.repeat(length - s.length) + s
}

export function formatZoneOffset(offsetMinutes: number): string {
  const negMinutes = -offsetMinutes
  const absMin = Math.abs(negMinutes)
  const sign = negMinutes <= 0 ? '+' : '-'
  return `${sign}${padStart(Math.floor(absMin / 60), 2)}:${padStart(absMin % 60, 2)}`
}

export function absFloor(n: number): number {
  return n < 0 ? Math.ceil(n) || 0 : Math.floor(n)
}

export function makeDate(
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

export function parseDateInput(input: ConfigType, utc: boolean): Date {
  if (input === null) {
    return new Date(Number.NaN)
  }
  if (input === undefined) {
    return new Date()
  }
  if (input instanceof Date) {
    return new Date(input.getTime())
  }
  if (input instanceof Object && '$d' in input) {
    return new Date(input.valueOf())
  }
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

export function daysInYearMonth(y: number, M: number, utc: boolean): number {
  const end = makeDate(y, M + 1, 0, 0, 0, 0, 0, utc)
  return utc ? end.getUTCDate() : end.getDate()
}

export function monthDiff(a: Dayjs, b: Dayjs): number {
  if (a.$D < b.$D) {
    return -monthDiff(b, a)
  }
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

export function resolveLocale(
  preset?: string | DayjsLocale,
  object?: DayjsLocale | null,
  isLocal?: boolean,
): string {
  if (!preset) {
    return globalLocale
  }
  let resolved: string | undefined
  if (typeof preset === 'string') {
    const lower = preset.toLowerCase()
    if (locales[lower]) {
      resolved = lower
    }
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
  if (!isLocal && resolved) {
    globalLocale = resolved
  }
  return resolved || globalLocale
}

export function buildClampedYearMonth(src: Dayjs, targetY: number, targetM: number): Dayjs {
  const first = makeDate(targetY, targetM, 1, 0, 0, 0, 0, src.$u)
  const ty = src.$u ? first.getUTCFullYear() : first.getFullYear()
  const tm = src.$u ? first.getUTCMonth() : first.getMonth()
  const clampedD = Math.min(src.$D, daysInYearMonth(ty, tm, src.$u))
  const d = makeDate(ty, tm, clampedD, src.$H, src.$m, src.$s, src.$ms, src.$u)
  const Ctor = src.constructor as new (cfg: DayjsConfig) => Dayjs
  return new Ctor({ date: d, locale: src.$L, utc: src.$u })
}

export function formatToken(d: Dayjs, token: string, zoneStr: string, loc: DayjsLocale): string {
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

export const utils = {
  s: padStart,
  z: (d: Dayjs) => formatZoneOffset(d.utcOffset()),
  m: monthDiff,
  a: absFloor,
  p: normalizeUnit,
  u: (v: unknown): v is undefined => v === undefined,
  i: (v: unknown): v is Dayjs => v instanceof Object && '$d' in v,
  w: (date: ConfigType, inst: Dayjs) => {
    const Ctor = inst.constructor as new (cfg: DayjsConfig) => Dayjs
    return new Ctor({ date, locale: inst.$L, utc: inst.$u })
  },
}
