import mod, { builtinModules, isBuiltin } from 'node:module'

function runChecks() {
  console.log(
    isBuiltin('fs'),
    isBuiltin('node:fs'),
    isBuiltin('node:stream/web'),
    isBuiltin('node:readline/promises'),
    isBuiltin('node:https'),
    isBuiltin('node:module'),
    isBuiltin('definitely_not_builtin'),
    mod.isBuiltin('path/posix'),
    isBuiltin(123 as unknown as string),
  )
  console.log(
    Array.isArray(builtinModules),
    builtinModules.includes('fs'),
    builtinModules.includes('http'),
    builtinModules.includes('https'),
    builtinModules.includes('stream'),
    builtinModules.includes('zlib'),
    builtinModules.includes('module'),
  )
  const fd = new FormData()
  console.log(
    fd instanceof FormData,
    fd.get('k'),
    fd.has('k'),
    fd.getAll('k').length,
    [...fd].length,
  )
}

if (process.argv[2] === 'long') {
  let acc = 0
  for (let i = 0; i < 3000; i++) {
    const fd = new FormData()
    if (isBuiltin('node:fs') && !fd.has('x')) acc += 1
  }
  console.log('long', acc)
} else {
  runChecks()
}
