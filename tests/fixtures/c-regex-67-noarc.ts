// Stage 37 (alpha.67): --no-arc regex literal peephole checks (ASCII + Unicode).

const count = process.argv[2] === "long" ? 500 : 1
let okCount = 0
let idxSum = 0
let last = ""

for (let i = 0; i < count; i++) {
  if (/^item-\d+$/.test("item-67")) okCount++
  if (/世界/.test("你好世界")) okCount++
  idxSum += "alpha beta".search(/beta/)
  idxSum += "你好世界67".search(/世界/)
  last = "a+b/c==".replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/g, "")
}

console.log(okCount, idxSum, last, "你好".replace(/好/, "世界"))
