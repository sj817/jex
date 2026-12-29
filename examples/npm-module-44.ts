import Module, { createRequire, findPackageJSON } from 'node:module'

const req = createRequire(import.meta.url)
const path = req('node:path')
const pkg = req('../package.json')

const mod = new Module('demo-app', null)
const foundPkg = findPackageJSON('.', import.meta.url)?.replace(/^\\\\\?\\/, '') ?? ''

console.log(
  [
    mod instanceof Module,
    mod.id,
    mod.loaded,
    Array.isArray(mod.children),
    Module.isBuiltin('node:sqlite'),
    Module.isBuiltin('sqlite'),
    path.basename('/a/b/demo.ts'),
    pkg.name,
    path.basename(foundPkg),
  ].join('|'),
)
