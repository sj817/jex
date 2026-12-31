import {
  MAX,
  NIL,
  parse,
  stringify,
  v3,
  v4,
  v5,
  v7,
  validate,
  version,
} from 'uuid'
import { customAlphabet, nanoid } from 'nanoid'
import invariant from 'tiny-invariant'

const u5Dns = v5('hello.example.com', v5.DNS)
const u5Url = v5('https://example.com/jex', v5.URL)
const u3Dns = v3('hello.example.com', v3.DNS)
const parsed = parse(u5Dns)
const roundtrip = stringify(parsed)

const u4 = v4()
const u7 = v7()

const lines: string[] = [
  `v5_dns=${u5Dns}`,
  `v5_url=${u5Url}`,
  `v3_dns=${u3Dns}`,
  `roundtrip=${roundtrip === u5Dns}`,
  `parsed_len=${parsed.length}`,
  `v5_ver=${version(u5Dns)}`,
  `v3_ver=${version(u3Dns)}`,
  `v4_ok=${validate(u4)}:${version(u4)}`,
  `v7_ok=${validate(u7)}:${version(u7)}`,
  `nil=${NIL}:${validate(NIL)}:${version(NIL)}`,
  `max=${MAX}:${validate(MAX)}:${version(MAX)}`,
  `bad_ok=${validate('not-a-uuid')}`,
]

const idDefault = nanoid()
const idShort = nanoid(12)
const hexId = customAlphabet('0123456789abcdef', 16)()
const allHex = /^[0-9a-f]{16}$/.test(hexId)
const urlSafe = /^[A-Za-z0-9_-]{21}$/.test(idDefault)

lines.push(`nano_def=${idDefault.length}:${urlSafe}`)
lines.push(`nano_12=${idShort.length}`)
lines.push(`nano_hex=${hexId.length}:${allHex}`)

invariant(true, 'should-not-throw')
let invMsg = 'no-error'
try {
  invariant(false, 'jex-invariant-boom')
} catch (err) {
  invMsg = err instanceof Error ? err.message : String(err)
}
lines.push(`inv=${invMsg}`)

for (const line of lines) {
  console.log(line)
}
