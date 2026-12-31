import assert from 'node:assert/strict'
import { mkdirSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { cli, type RunnerHooks, runOk, win } from '../runner/runner.ts'

async function verifyFastXmlParser(tmp: string, pass: (name: string) => void) {
  const dir = join(tmp, 'fxp-60')
  const pkg = join(dir, 'node_modules', 'fast-xml-parser')
  mkdirSync(pkg, { recursive: true })
  writeFileSync(
    join(pkg, 'package.json'),
    JSON.stringify({
      name: 'fast-xml-parser',
      version: '5.12.2',
      type: 'module',
      main: 'index.js',
    }),
  )
  writeFileSync(join(pkg, 'index.js'), 'export const XMLParser = () => eval("bad")\n')
  const entry = join(dir, 'app.ts')
  writeFileSync(
    entry,
    `import { XMLBuilder, XMLParser, XMLValidator } from 'fast-xml-parser'
const parser = new XMLParser({ ignoreAttributes: false })
const parsed = parser.parse('<root id="7"><a>1</a><a>2</a><b>hi &amp; ok</b></root>')
const builder = new XMLBuilder({ ignoreAttributes: false })
const rebuilt = builder.build(parsed)
const vOk = XMLValidator.validate('<x><y/></x>')
const vBad = XMLValidator.validate('<x><y></x>')
console.log(JSON.stringify(parsed), rebuilt, vOk === true, vBad !== true)
`,
  )
  const expected =
    '{"root":{"a":[1,2],"b":"hi & ok","@_id":"7"}} <root id="7"><a>1</a><a>2</a><b>hi &amp; ok</b></root> true true\n'
  for (const [label, flags] of [
    ['arc', []],
    ['--no-arc', ['--no-arc']],
  ] as const) {
    const exe = join(dir, `fxp-${label}${win ? '.exe' : ''}`)
    await runOk(process.execPath, [cli, 'build', entry, ...flags, '--memory-stats', '-o', exe])
    assert.equal(await runOk(exe, []), expected)
  }
  pass('built-in fast-xml-parser@5 dual-mode ARC & --no-arc')
}

export function stage30Ecosystem60Tests({
  tmp,
  add,
  pass,
  compare,
  checkCollections,
}: RunnerHooks) {
  compare('examples/ecosystem-60.ts')
  checkCollections('tests/fixtures/ecosystem-60.ts', [], [[], ['long']])
  for (const flags of [[], ['--no-arc']]) {
    checkCollections('tests/fixtures/ecosystem-60-noarc.ts', flags, [[], ['long']])
  }
  add(() => verifyFastXmlParser(tmp, pass))
}
