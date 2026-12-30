function stripQuery(url: string): string {
  const q = url.indexOf('?')
  return q === -1 ? url : url.slice(0, q)
}

function hashAscii(s: string): number {
  let h = 2166136261
  for (let i = 0; i < s.length; i++) {
    h ^= s.charCodeAt(i)
    h = (h * 16777619) | 0
  }
  return h >>> 0
}

function matchPrefix(pathname: string, prefix: string): boolean {
  if (pathname === prefix) return true
  if (!pathname.startsWith(prefix)) return false
  return pathname.charCodeAt(prefix.length) === 47
}

function run(): string {
  const p1 = stripQuery('/hello/jex?lang=zh&filter[role]=admin')
  const p2 = stripQuery('/static/hello.txt')
  const p3 = stripQuery('/api/v1/items?page=2')
  const h = hashAscii(p1) ^ hashAscii(p2) ^ hashAscii(p3)
  return `${p1}|${matchPrefix(p1, '/static')}|${matchPrefix(p2, '/static')}|${matchPrefix(p3, '/api/v1')}|${h}`
}

console.log(run())
