// Acyclic .env parser matching dotenv@18.0.10 parse() semantics.
// Needed as a fallback because dotenv@18.0.10/dist/index.cjs binds a
// self-referential module object: A = { configDotenv: M, ... } where M captures A.

export interface EnvRecord {
  [key: string]: string
}

const LINE_RE =
  /(?:^|^)\s*(?:export\s+)?([\w.-]+)(?:\s*=\s*?|:\s+?)(\s*'(?:\'|[^'])*'|\s*"(?:\\"|[^"])*"|\s*`(?:\`|[^`])*`|[^#\r\n]+)?\s*(?:#.*)?(?:$|$)/gm

export function parseEnv(src: string): EnvRecord {
  const result: EnvRecord = {}
  const lines = src.replace(/\r\n?/gm, '\n')
  LINE_RE.lastIndex = 0
  let match = LINE_RE.exec(lines)
  while (match !== null) {
    const key = match[1]
    let val = match[2] ?? ''
    val = val.trim()
    const quote = val.charAt(0)
    val = val.replace(/^(['"`])([\s\S]*)\1$/gm, '$2')
    if (quote === '"') {
      val = val.replace(/\n/g, '\n').replace(/\r/g, '\r')
    }
    result[key] = val
    match = LINE_RE.exec(lines)
  }
  return result
}
