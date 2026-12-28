import assert from 'node:assert/strict'
import { mkdirSync, writeFileSync } from 'node:fs'
import { join, resolve } from 'node:path'
import { lower } from '../src/frontend.ts'

export async function moduleTests(
  tmp: string,
  build: (file: string, flags: string[]) => Promise<string>,
) {
  const dir = join(tmp, 'module graph')
  mkdirSync(dir)
  function fixture(name: string, code: string) {
    const file = join(dir, name)
    writeFileSync(file, code)
    return file
  }
  fixture('tsconfig.json', JSON.stringify({ compilerOptions: { paths: { '@/*': ['./*'] } } }))
  fixture(
    'source.ts',
    `
    console.log('init')
    export const price=12
    export let value=1
    export function add(n:number) {value+=n;return price+value}
    export default function(n:number) {return add(n)}
    export function dead() {return 'UNREACHABLE_JEX'}
  `,
  )
  fixture(
    'barrel.ts',
    `export {default as calc} from '@/source'
    export * from './source.ts'`,
  )
  fixture('data.ts', "export default 'tag' + 1")
  const root = fixture(
    'index.ts',
    `
    import type {Absent} from './missing.ts'
    import './source.ts'
    import {calc as run, value} from './barrel.ts'
    import * as data from '@/source'
    import tag from './data.ts'
    const price = 100
    console.log(run(4), value, data.price, price, tag)
  `,
  )
  const ir = lower(root)
  assert.equal(ir.modules, 4)
  assert.equal(ir.removed, 1)
  assert.doesNotMatch(JSON.stringify(ir), /UNREACHABLE_JEX/)
  const outputs = await Promise.all([build(root, []), build(root, ['--no-arc'])])
  for (const out of outputs) assert.equal(out, 'init\n17 5 12 100 tag1\n')
  fixture('a.ts', "import './b.ts'")
  fixture('b.ts', "import './a.ts'")
  fixture('other.ts', 'export const price=5')
  fixture('both.ts', "export * from './source.ts'; export * from './other.ts'")
  fixture('bad.ts', 'export const x=1\nconst y = unknownName')
  const rejects: [string, RegExp][] = [
    ["import './a.ts'", /b\.ts:1:\d+.*circular import:.*a\.ts.*b\.ts.*a\.ts/],
    ["import './missing.ts'", /index\.ts:1:\d+.*cannot resolve/],
    ["import {missing} from './source.ts'", /missing export/],
    ["import {price} from './both.ts'", /ambiguous export/],
    ["import {value} from './source.ts'; value=2", /mutable local/],
    ["import './bad.ts'", /bad\.ts:2:11.*unknown binding/],
    ["import nope from './both.ts'", /missing export/],
    ["import 'node:fs'", /cannot resolve|unsupported dependency/],
  ]
  for (const [code, pattern] of rejects) assert.throws(() => lower(root, code), pattern)
  assert.equal(lower(resolve('examples/modules/index.ts')).modules, 4)
  console.log(
    'PASS module graph, aliases, tree shaking, two native builds and',
    rejects.length,
    'link diagnostics',
  )
}
