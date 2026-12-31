// Stage 37 (alpha.67): RegExp literal peephole lowering, Unicode boundaries,
// stateful g/y lastIndex preservation, and multiline ^ fast scan.

function testLiterals(): void {
  const asciiOk = /^api\/v\d+\/articles$/.test("api/v1/articles")
  const asciiFail = /^api\/v\d+\/articles$/.test("api/vx/articles")
  const ciOk = /hono\s+conduit/i.test("Powered by HONO   Conduit")
  const uniOk = /世界\d+/.test("你好世界67!")
  const uniBoundary = /^\w+$/.test("abc_67")
  const uniBoundaryFail = /^\w+$/.test("世界")
  console.log("test:", asciiOk, asciiFail, ciOk, uniOk, uniBoundary, uniBoundaryFail)
}

function execAndStateful(): void {
  const m = /([a-z]+)-(\d+)/.exec("prefix hono-42 suffix")
  console.log("exec:", m ? m[0] + "|" + m[1] + "|" + m[2] + "@" + m.index : "null")

  const g = /\d+/g
  const hits: string[] = []
  let r = g.exec("a10 b200 c3")
  while (r !== null) {
    hits.push(r[0] + "@" + r.index + "->" + g.lastIndex)
    r = g.exec("a10 b200 c3")
  }
  console.log("g:", hits.join(","), "end:", g.lastIndex)

  const y = /[a-z]+/y
  y.lastIndex = 4
  const y1 = y.exec("1234hono-67")
  const y2 = y.exec("1234hono-67")
  console.log("y:", y1 ? y1[0] : "null", "next:", y.lastIndex, "y2:", y2 === null)
}

function replaceSplitSearch(): void {
  const slug = "  Hello, Hono & Zig 67!  "
    .toLowerCase()
    .trim()
    .replace(/[^a-z0-9]+/g, "-")
    .replace(/^-+|-+$/g, "")
  const b64url = "a+b/c==".replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/g, "")
  const once = "foo-1 bar-2".replace(/\d+/, "X")
  const parts = "zig,  hono;sqlite\t67".split(/[,;\s]+/)
  const idx1 = "alpha beta gamma".search(/bet./)
  const idx2 = "你好世界67".search(/世界/)
  const idx3 = "abc".search(/xyz/)
  console.log("replace:", slug, b64url, once)
  console.log("split:", parts.join("|"))
  console.log("search:", idx1, idx2, idx3)
}

function multilineScan(): void {
  const doc = "first line\n# heading\nplain\n# second"
  const m = /^# .+$/gm
  const found: string[] = []
  let hit = m.exec(doc)
  while (hit !== null) {
    found.push(hit[0] + "@" + hit.index)
    hit = m.exec(doc)
  }
  console.log("ml:", found.join("|"))
}

testLiterals()
execAndStateful()
replaceSplitSearch()
multilineScan()
