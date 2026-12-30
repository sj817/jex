const mode = process.argv[2] ?? ''
const iters = mode === 'long' ? 400 : 2

class ReadArr extends Array<number> {
  firstVal(): number {
    return this[0] ?? -1
  }
}

const GLOBAL_STR = 'Jex-Phase5-中😀'
function sumCodes(s: string): number {
  let acc = 0
  for (let i = 0; i < s.length; i++) acc += s.charCodeAt(i)
  return acc
}

let last = 0
let lastFirst = 0
for (let i = 0; i < iters; i++) {
  const sp = [i, , i + 5]
  const ra = new ReadArr(i + 1, i + 2)
  lastFirst = ra.firstVal()
  const a = [10, 20, 30]
  last = a[0] + a[1] + a[2] + (sp[2] ?? 0) + sumCodes(GLOBAL_STR)
}

const empty3 = new ReadArr(3)
console.log(
  Array.isArray(empty3),
  empty3 instanceof ReadArr,
  empty3 instanceof Array,
  empty3.length,
  empty3[0],
  lastFirst,
  last,
  GLOBAL_STR.charCodeAt(0),
  GLOBAL_STR.charCodeAt(11),
  GLOBAL_STR.charCodeAt(12),
  Number.isNaN(GLOBAL_STR.charCodeAt(99)),
  String.fromCharCode(90),
)
