interface ChalkState {
  level: number
}

interface ChalkOptions {
  level?: number
}

interface BuilderInternal {
  __state: ChalkState
  __pairs: readonly (readonly [string, string])[]
  __open: string
  __close: string
  __empty: boolean
}

type ChalkBuilder = ((...args: unknown[]) => string) &
  Record<string, unknown> & {
    level: number
    rgb(r: number, g: number, b: number): ChalkBuilder
    bgRgb(r: number, g: number, b: number): ChalkBuilder
    hex(color: string): ChalkBuilder
    bgHex(color: string): ChalkBuilder
    ansi256(code: number): ChalkBuilder
    bgAnsi256(code: number): ChalkBuilder
  }

const MODIFIERS: Record<string, readonly [number, number]> = {
  reset: [0, 0],
  bold: [1, 22],
  dim: [2, 22],
  italic: [3, 23],
  underline: [4, 24],
  overline: [53, 55],
  inverse: [7, 27],
  hidden: [8, 28],
  strikethrough: [9, 29],
}

const FOREGROUND: Record<string, readonly [number, number]> = {
  black: [30, 39],
  red: [31, 39],
  green: [32, 39],
  yellow: [33, 39],
  blue: [34, 39],
  magenta: [35, 39],
  cyan: [36, 39],
  white: [37, 39],
  blackBright: [90, 39],
  gray: [90, 39],
  grey: [90, 39],
  redBright: [91, 39],
  greenBright: [92, 39],
  yellowBright: [93, 39],
  blueBright: [94, 39],
  magentaBright: [95, 39],
  cyanBright: [96, 39],
  whiteBright: [97, 39],
}

const BACKGROUND: Record<string, readonly [number, number]> = {
  bgBlack: [40, 49],
  bgRed: [41, 49],
  bgGreen: [42, 49],
  bgYellow: [43, 49],
  bgBlue: [44, 49],
  bgMagenta: [45, 49],
  bgCyan: [46, 49],
  bgWhite: [47, 49],
  bgBlackBright: [100, 49],
  bgGray: [100, 49],
  bgGrey: [100, 49],
  bgRedBright: [101, 49],
  bgGreenBright: [102, 49],
  bgYellowBright: [103, 49],
  bgBlueBright: [104, 49],
  bgMagentaBright: [105, 49],
  bgCyanBright: [106, 49],
  bgWhiteBright: [107, 49],
}

export const modifierNames = Object.keys(MODIFIERS)
export const foregroundColorNames = Object.keys(FOREGROUND)
export const backgroundColorNames = Object.keys(BACKGROUND)
export const colorNames = [...foregroundColorNames, ...backgroundColorNames]

function detectDefaultLevel(): number {
  if (process.env.NO_COLOR || process.env.FORCE_COLOR === '0') {
    return 0
  }
  const fc = process.env.FORCE_COLOR
  if (fc === '1' || fc === '2' || fc === '3') {
    return Number(fc)
  }
  return 3
}

function assertValidLevel(level: number): void {
  if (!Number.isSafeInteger(level) || level < 0 || level > 3) {
    throw new Error('The `level` should be an integer from 0 to 3')
  }
}

function parseHex(hex: string): readonly [number, number, number] {
  const clean = hex.startsWith('#') ? hex.slice(1) : hex
  const full =
    clean.length === 3
      ? `${clean[0]}${clean[0]}${clean[1]}${clean[1]}${clean[2]}${clean[2]}`
      : clean
  const n = Number.parseInt(full, 16)
  if (!Number.isFinite(n)) {
    return [0, 0, 0]
  }
  return [(n >> 16) & 255, (n >> 8) & 255, n & 255]
}

function applyAnsi(
  input: string,
  pairs: readonly (readonly [string, string])[],
  openAll: string,
  closeAll: string,
): string {
  let str = input
  if (str.includes('\x1b')) {
    for (let i = pairs.length - 1; i >= 0; i--) {
      const [open, close] = pairs[i]
      if (close && str.includes(close)) {
        str = str.replaceAll(close, open)
      }
    }
  }
  if (str.includes('\n')) {
    let res = ''
    for (let i = 0; i < str.length; i++) {
      if (str[i] === '\r' && str[i + 1] === '\n') {
        res += `${closeAll}\r\n${openAll}`
        i++
      } else if (str[i] === '\n') {
        res += `${closeAll}\n${openAll}`
      } else {
        res += str[i]
      }
    }
    str = res
  }
  return `${openAll}${str}${closeAll}`
}

const builderProto: Record<string, unknown> = Object.create(null)

function makeBuilder(
  state: ChalkState,
  pairs: readonly (readonly [string, string])[],
  openAll: string,
  closeAll: string,
  isEmpty: boolean,
): ChalkBuilder {
  const fn = (...args: unknown[]): string => {
    let text = ''
    if (args.length === 1) {
      text = `${args[0]}`
    } else if (args.length > 1) {
      text = args.map((a) => (a == null ? '' : `${a}`)).join(' ')
    }
    if (state.level <= 0 || !text) {
      return isEmpty ? '' : text
    }
    if (!openAll && !closeAll) {
      return text
    }
    return applyAnsi(text, pairs, openAll, closeAll)
  }
  Object.setPrototypeOf(fn, builderProto)
  const meta = fn as unknown as BuilderInternal
  meta.__state = state
  meta.__pairs = pairs
  meta.__open = openAll
  meta.__close = closeAll
  meta.__empty = isEmpty
  return fn as unknown as ChalkBuilder
}

function extendBuilder(self: BuilderInternal, open: string, close: string): ChalkBuilder {
  return makeBuilder(
    self.__state,
    [...self.__pairs, [open, close]],
    `${self.__open}${open}`,
    `${close}${self.__close}`,
    self.__empty,
  )
}

function installStyles(groups: readonly Record<string, readonly [number, number]>[]): void {
  for (const group of groups) {
    for (const [name, [openCode, closeCode]] of Object.entries(group)) {
      const open = `\x1b[${openCode}m`
      const close = `\x1b[${closeCode}m`
      Object.defineProperty(builderProto, name, {
        configurable: true,
        enumerable: true,
        get(this: BuilderInternal) {
          return extendBuilder(this, open, close)
        },
      })
    }
  }
  Object.defineProperty(builderProto, 'visible', {
    configurable: true,
    enumerable: true,
    get(this: BuilderInternal) {
      return makeBuilder(this.__state, this.__pairs, this.__open, this.__close, true)
    },
  })
  Object.defineProperty(builderProto, 'level', {
    configurable: true,
    enumerable: true,
    get(this: BuilderInternal) {
      return this.__state.level
    },
    set(this: BuilderInternal, val: number) {
      assertValidLevel(val)
      this.__state.level = val
    },
  })
  builderProto.rgb = function (this: BuilderInternal, r: number, g: number, b: number) {
    return extendBuilder(this, `\x1b[38;2;${r};${g};${b}m`, '\x1b[39m')
  }
  builderProto.bgRgb = function (this: BuilderInternal, r: number, g: number, b: number) {
    return extendBuilder(this, `\x1b[48;2;${r};${g};${b}m`, '\x1b[49m')
  }
  builderProto.hex = function (this: BuilderInternal, color: string) {
    const [r, g, b] = parseHex(color)
    return extendBuilder(this, `\x1b[38;2;${r};${g};${b}m`, '\x1b[39m')
  }
  builderProto.bgHex = function (this: BuilderInternal, color: string) {
    const [r, g, b] = parseHex(color)
    return extendBuilder(this, `\x1b[48;2;${r};${g};${b}m`, '\x1b[49m')
  }
  builderProto.ansi256 = function (this: BuilderInternal, code: number) {
    return extendBuilder(this, `\x1b[38;5;${code}m`, '\x1b[39m')
  }
  builderProto.bgAnsi256 = function (this: BuilderInternal, code: number) {
    return extendBuilder(this, `\x1b[48;5;${code}m`, '\x1b[49m')
  }
}

installStyles([MODIFIERS, FOREGROUND, BACKGROUND])

function createChalk(options: ChalkOptions = {}): ChalkBuilder {
  const level = options.level === undefined ? detectDefaultLevel() : options.level
  assertValidLevel(level)
  return makeBuilder({ level }, [], '', '', false)
}

export function Chalk(options?: ChalkOptions): ChalkBuilder {
  return createChalk(options)
}

const defaultLevel = detectDefaultLevel()
export const supportsColor = {
  level: defaultLevel,
  hasBasic: defaultLevel >= 1,
  has256: defaultLevel >= 2,
  has16m: defaultLevel >= 3,
}

export const supportsColorStderr = supportsColor

const chalk = createChalk()
chalk.Chalk = Chalk
export const chalkStderr = createChalk()
export default chalk
