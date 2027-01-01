import { spawnSync } from 'node:child_process'
import { existsSync, mkdirSync, readFileSync, rmSync, statSync, writeFileSync } from 'node:fs'
import { join, resolve } from 'node:path'
import { runWebBench } from './npm-bench-web.ts'

type BenchCase = {
  readonly pkg: string
  readonly version: string
  readonly entryCode: string
  readonly compatShim?: string
  readonly compatTarget?: string
  readonly compatNotes?: string
}

type BenchRow = {
  readonly pkg: string
  readonly version: string
  readonly mode: 'native' | 'compat-shim'
  readonly status: 'PASS' | 'BUILD_OK_RUNTIME_LIMIT' | 'COMPILE_LIMIT'
  readonly nodeMs: number
  readonly jexBuildMs: number
  readonly jexRunMs: number
  readonly exeKb: number
  readonly collections: string
  readonly detail: string
}

const rootDir = resolve(import.meta.dirname, '..')
const cliPath = join(rootDir, 'jex.ts')
const benchDir = join(rootDir, '.jex', 'cache', 'npm-bench')
const win = process.platform === 'win32'

const CASES: readonly BenchCase[] = [
  {
    pkg: 'ms',
    version: '2.1.3',
    entryCode:
      "import ms from 'ms'\nconsole.log(ms('2 days'), ms(60000), ms(60000, { long: true }))\n",
  },
  {
    pkg: 'nanoid',
    version: '6.0.2',
    entryCode:
      "import { nanoid, customAlphabet } from 'nanoid'\nconst a = nanoid(10)\nconst b = customAlphabet('abc123', 6)()\nconsole.log(a.length, b.length)\n",
  },
  {
    pkg: 'picocolors',
    version: '1.1.1',
    entryCode:
      "import pc from 'picocolors'\nconst out = pc.green(pc.bold('ok'))\nconsole.log(typeof out, out.includes('ok'))\n",
  },
  {
    pkg: 'minimist',
    version: '1.2.8',
    entryCode:
      "import minimist from 'minimist'\nconsole.log(JSON.stringify(minimist(['-a', '1', '--foo=bar', 'pos'])))\n",
  },
  {
    pkg: 'clsx',
    version: '2.1.1',
    entryCode:
      "import { clsx } from 'clsx'\nconsole.log(clsx('btn', { active: true, disabled: false }, ['px-2', null, 'py-1']))\n",
  },
  {
    pkg: 'kleur',
    version: '4.1.5',
    entryCode:
      "import { bold, cyan } from 'kleur/colors'\nconst s = bold(cyan('jex'))\nconsole.log(typeof s, s.includes('jex'))\n",
  },
  {
    pkg: 'escape-html',
    version: '1.0.3',
    entryCode:
      "import escapeHtml from 'escape-html'\nconsole.log(escapeHtml('<a href=\"x\">&\\'hi\\'</a>'))\n",
  },
  {
    pkg: 'mitt',
    version: '3.0.1',
    entryCode:
      "import mitt from 'mitt'\nconst bus = mitt()\nconst seen: string[] = []\nbus.on('msg', (e) => seen.push(String(e)))\nbus.emit('msg', 'hello')\nbus.emit('msg', 'jex')\nconsole.log(seen.join(','))\n",
  },
  {
    pkg: 'bytes',
    version: '3.1.2',
    entryCode: "import bytes from 'bytes'\nconsole.log(bytes(1024 * 1024), bytes.parse('2KB'))\n",
  },
  {
    pkg: 'pathe',
    version: '2.0.3',
    entryCode:
      "import { join, normalize, extname } from 'pathe'\nconsole.log(join('a', 'b/../c'), normalize('x/y/../z'), extname('app.ts'))\n",
    compatTarget: 'node:path/posix',
    compatNotes: 'Zero-code redirect to native node:path/posix built-in',
  },
  {
    pkg: 'dotenv',
    version: '18.0.10',
    entryCode:
      "import dotenv from 'dotenv'\nconsole.log(JSON.stringify(dotenv.parse('A=1\\nB=hello\\n')))\n",
  },
  {
    pkg: 'commander',
    version: '15.1.0',
    entryCode:
      "import { Command } from 'commander'\nconst p = new Command()\np.option('-p, --port <n>', 'port').parse(['node', 'app', '-p', '8080'])\nconsole.log(p.opts().port)\n",
  },
  {
    pkg: 'fast-xml-parser',
    version: '5.12.2',
    entryCode:
      "import { XMLParser } from 'fast-xml-parser'\nconsole.log(JSON.stringify(new XMLParser().parse('<root><a>1</a><b>hi</b></root>')))\n",
  },
  {
    pkg: 'semver',
    version: '7.8.6',
    entryCode:
      "import semver from 'semver'\nconsole.log(semver.valid('1.2.3'), semver.gt('2.0.0', '1.9.9'), semver.satisfies('1.2.3', '^1.0.0'))\n",
  },
  {
    pkg: 'chalk',
    version: '6.0.1',
    entryCode:
      "import chalk from 'chalk'\nconst out = chalk.red('err')\nconsole.log(typeof out, out.includes('err'))\n",
  },
  {
    pkg: 'zod',
    version: '4.6.7',
    entryCode:
      "import { z } from 'zod'\nconsole.log(JSON.stringify(z.object({ a: z.string(), n: z.number() }).parse({ a: 'ok', n: 42 })))\n",
  },
  {
    pkg: 'uuid',
    version: '14.0.3',
    entryCode:
      "import { v4, v5, validate, version } from 'uuid'\nconst a = v4()\nconst b = v5('jex', v5.DNS)\nconsole.log(validate(a), version(a), b, version(b))\n",
  },
  {
    pkg: 'jsonwebtoken',
    version: '9.0.3',
    entryCode:
      "import jwt from 'jsonwebtoken'\nconst tok = jwt.sign({ sub: 'jex', role: 'admin' }, 's3cr3t-key', { algorithm: 'HS256' })\nconst dec = jwt.verify(tok, 's3cr3t-key') as { sub: string; role: string }\nconsole.log(dec.sub, dec.role)\n",
  },
  {
    pkg: 'yaml',
    version: '2.9.1',
    entryCode:
      "import YAML from 'yaml'\nconst doc = YAML.parse('name: jex\\nnums: [1, 2, 3]\\n')\nconst out = YAML.stringify(doc)\nconsole.log(JSON.stringify(doc), 'ok:', out.includes('name: jex'))\n",
  },
  {
    pkg: 'marked',
    version: '18.4.5',
    entryCode:
      "import { marked } from 'marked'\nconsole.log(marked.parse('# Hello **Jex**').trim())\n",
  },
  {
    pkg: 'dayjs',
    version: '1.11.23',
    entryCode:
      "import dayjs from 'dayjs'\nconsole.log(dayjs('2026-01-15T10:20:30Z').add(2, 'day').format('YYYY-MM-DD'))\n",
  },
  {
    pkg: 'p-limit',
    version: '7.3.3',
    entryCode:
      "import pLimit from 'p-limit'\nconst limit = pLimit(2)\nconst res = await Promise.all([1, 2, 3].map((n) => limit(async () => n * 10)))\nconsole.log(res.join(','))\n",
  },
  {
    pkg: 'lru-cache',
    version: '11.6.8',
    entryCode:
      "import { LRUCache } from 'lru-cache'\nconst c = new LRUCache<string, number>({ max: 2 })\nc.set('a', 1)\nc.set('b', 2)\nc.get('a')\nc.set('c', 3)\nconsole.log(c.has('a'), c.has('b'), c.get('c'))\n",
  },
  {
    pkg: 'lodash-es',
    version: '4.18.1',
    entryCode:
      "import { chunk, groupBy, uniq, cloneDeep } from 'lodash-es'\nconsole.log(JSON.stringify(chunk([1, 2, 3, 4, 5], 2)), JSON.stringify(uniq([1, 2, 1, 3])), JSON.stringify(groupBy(['one', 'two', 'three'], 'length')), JSON.stringify(cloneDeep({ a: [1, { b: 2 }] })))\n",
  },
  {
    pkg: 'cookie',
    version: '2.0.2',
    entryCode:
      "import { parseCookie, stringifyCookie } from 'cookie'\nconsole.log(JSON.stringify(parseCookie('sid=abc; theme=dark')), stringifyCookie({ a: '1', b: 'hi' }))\n",
  },
  {
    pkg: 'mime-types',
    version: '3.0.2',
    entryCode:
      "import mime from 'mime-types'\nconsole.log(mime.lookup('app.ts'), mime.contentType('json'), mime.extension('text/html'))\n",
  },
  {
    pkg: 'qs',
    version: '6.17.2',
    entryCode:
      "import qs from 'qs'\nconst p = qs.parse('user[name]=alice&user[roles][0]=admin&page=2')\nconsole.log(JSON.stringify(p), qs.stringify({ a: { b: 1 } }, { encode: false }))\n",
  },
  {
    pkg: 'ini',
    version: '7.0.0',
    entryCode:
      "import ini from 'ini'\nconst cfg = ini.parse('[db]\\nhost=localhost\\nport=5432\\n')\nconsole.log(JSON.stringify(cfg), ini.stringify(cfg).includes('port=5432'))\n",
  },
  {
    pkg: 'klona',
    version: '2.0.6',
    entryCode:
      "import { klona } from 'klona'\nconst src = { a: [1, { b: 2 }], s: new Set([3]) }\nconst cp = klona(src)\ncp.a[0] = 9\nconsole.log(src.a[0], cp.a[0], cp.s.has(3))\n",
  },
  {
    pkg: 'tiny-invariant',
    version: '1.3.3',
    entryCode:
      "import invariant from 'tiny-invariant'\ninvariant(true, 'ok')\nlet msg = ''\ntry { invariant(false, () => 'bad59') } catch (e: unknown) { msg = (e as Error).message }\nconsole.log(msg)\n",
  },
  {
    pkg: 'cors',
    version: '2.8.6',
    entryCode:
      "import cors from 'cors'\nconst h: Record<string, string> = {}\nconst res = { statusCode: 200, setHeader(k: string, v: unknown) { h[k.toLowerCase()] = String(v) }, getHeader(k: string) { return h[k.toLowerCase()] }, end() {} }\nconst mw = cors({ origin: ['https://jex.dev'], methods: ['GET', 'PUT'], credentials: true })\nmw({ method: 'OPTIONS', headers: { origin: 'https://jex.dev', 'access-control-request-method': 'PUT' } }, res, () => {})\nconsole.log(res.statusCode, h['access-control-allow-origin'], h['access-control-allow-methods'])\n",
  },
]

function ensureInstalled(cases: readonly BenchCase[]) {
  mkdirSync(benchDir, { recursive: true })
  const pkgJsonPath = join(benchDir, 'package.json')
  const desired: Record<string, string> = {}
  for (const c of cases) {
    desired[c.pkg] = c.version
  }

  let needInstall = !existsSync(pkgJsonPath)

  if (!needInstall) {
    try {
      const cur = JSON.parse(readFileSync(pkgJsonPath, 'utf8')) as {
        dependencies?: Record<string, string>
      }
      for (const c of cases) {
        if (
          cur.dependencies?.[c.pkg] !== c.version ||
          !existsSync(join(benchDir, 'node_modules', c.pkg))
        ) {
          needInstall = true
          break
        }
      }
    } catch {
      needInstall = true
    }
  }
  if (!needInstall) {
    return
  }

  writeFileSync(
    pkgJsonPath,
    JSON.stringify(
      { name: 'jex-npm-bench', private: true, type: 'module', dependencies: desired },
      null,
      2,
    ),
  )

  console.log(`Installing ${cases.length} pinned npm packages into .jex/cache/npm-bench/ ...`)
  const res = win
    ? spawnSync('cmd.exe', ['/d', '/s', '/c', 'npm install --no-audit --no-fund'], {
        cwd: benchDir,
        encoding: 'utf8',
        timeout: 180000,
      })
    : spawnSync('npm', ['install', '--no-audit', '--no-fund'], {
        cwd: benchDir,
        encoding: 'utf8',
        timeout: 180000,
      })

  if (res.status !== 0) {
    throw new Error(`npm install failed:\n${res.stdout}\n${res.stderr}`)
  }
}

function measureRun(cmd: string, args: string[], cwd: string, timeout = 180000) {
  const t0 = performance.now()
  const r = spawnSync(cmd, args, { cwd, encoding: 'utf8', timeout })
  const ms = performance.now() - t0
  return { status: r.status ?? -1, stdout: r.stdout ?? '', stderr: r.stderr ?? '', ms }
}

function summarizeError(raw: string): string {
  const first = raw
    .split(/\r?\n/)
    .map((l) => l.trim())
    .find((l) => l.length > 0)
  if (!first) {
    return 'unknown error'
  }

  const idx = first.indexOf('  ')
  return idx >= 0 ? first.slice(idx + 2) : first
}

function runCase(c: BenchCase, useCompat: boolean): BenchRow {
  const workDir = useCompat ? join(benchDir, 'compat', c.pkg) : benchDir
  mkdirSync(workDir, { recursive: true })
  const entry = join(workDir, `bench-${c.pkg.replaceAll('/', '_')}.ts`)
  writeFileSync(entry, c.entryCode)

  const localCompatPath = join(workDir, 'jex.compat.json')

  if (useCompat && (c.compatShim || c.compatTarget)) {
    let target = c.compatTarget ?? ''
    if (c.compatShim) {
      const shimFile = join(workDir, `shim-${c.pkg}.ts`)
      writeFileSync(shimFile, c.compatShim)
      target = `./shim-${c.pkg}.ts`
    }
    writeFileSync(
      localCompatPath,
      JSON.stringify(
        {
          overrides: {
            [c.pkg]: {
              target,
              versions: `^${c.version}`,
              platforms: [process.platform],
              notes: c.compatNotes ?? 'Jex compat shim',
            },
          },
        },
        null,
        2,
      ),
    )
  } else if (useCompat && existsSync(localCompatPath)) {
    rmSync(localCompatPath, { force: true })
  }

  const nodeRes = measureRun(process.execPath, [entry], workDir)
  if (nodeRes.status !== 0) {
    return {
      pkg: c.pkg,
      version: c.version,
      mode: useCompat ? 'compat-shim' : 'native',
      status: 'COMPILE_LIMIT',
      nodeMs: nodeRes.ms,
      jexBuildMs: 0,
      jexRunMs: 0,
      exeKb: 0,
      collections: '-',
      detail: `Node baseline failed: ${summarizeError(nodeRes.stderr)}`,
    }
  }

  const exe = join(workDir, `bench-${c.pkg.replaceAll('/', '_')}${win ? '.exe' : ''}`)
  const buildArgs = [cliPath, 'build', entry, '--memory-stats', '-o', exe]
  if (!useCompat) {
    buildArgs.splice(3, 0, '--no-builtin-compat')
  }
  const buildRes = measureRun(process.execPath, buildArgs, rootDir, 360000)
  if (buildRes.status !== 0) {
    return {
      pkg: c.pkg,
      version: c.version,
      mode: useCompat ? 'compat-shim' : 'native',
      status: 'COMPILE_LIMIT',
      nodeMs: nodeRes.ms,
      jexBuildMs: buildRes.ms,
      jexRunMs: 0,
      exeKb: 0,
      collections: '-',
      detail: summarizeError(buildRes.stderr || buildRes.stdout),
    }
  }

  const exeKb = Math.round(statSync(exe).size / 1024)
  const runRes = measureRun(exe, [], workDir)
  if (runRes.status !== 0) {
    return {
      pkg: c.pkg,
      version: c.version,
      mode: useCompat ? 'compat-shim' : 'native',
      status: 'BUILD_OK_RUNTIME_LIMIT',
      nodeMs: nodeRes.ms,
      jexBuildMs: buildRes.ms,
      jexRunMs: runRes.ms,
      exeKb,
      collections: '-',
      detail: summarizeError(runRes.stderr || runRes.stdout),
    }
  }

  const memOk = runRes.stderr.includes('live_bytes=0 ')
  const colMatch = /JEX_COLLECTIONS created=(\d+) destroyed=(\d+) peak_live=(\d+)/.exec(
    runRes.stderr,
  )
  const colText = colMatch ? `${colMatch[1]}/${colMatch[2]} (peak ${colMatch[3]})` : '0/0'
  const colOk = !colMatch || colMatch[1] === colMatch[2]

  const outOk = runRes.stdout === nodeRes.stdout

  return {
    pkg: c.pkg,
    version: c.version,
    mode: useCompat ? 'compat-shim' : 'native',
    status: outOk && memOk && colOk ? 'PASS' : 'BUILD_OK_RUNTIME_LIMIT',
    nodeMs: nodeRes.ms,
    jexBuildMs: buildRes.ms,
    jexRunMs: runRes.ms,
    exeKb,
    collections: colText,
    detail: (() => {
      if (!outOk || !memOk || !colOk) {
        return `mismatch/leak: out=${outOk} mem=${memOk} col=${colOk}`
      }
      return useCompat ? 'jex.compat.json v2 shim verified' : '100% Node 24 parity, 0 leaks'
    })(),
  }
}

function printMarkdown(rows: readonly BenchRow[]) {
  console.log(
    '\n| Package | Version | Mode | Status | Build (ms) | Binary (KB) | Node (ms) | Native (ms) | Collections | Notes |',
  )
  console.log('| --- | --- | --- | --- | ---: | ---: | ---: | ---: | --- | --- |')
  for (const r of rows) {
    const build = r.jexBuildMs > 0 ? r.jexBuildMs.toFixed(0) : '-'
    const size = r.exeKb > 0 ? String(r.exeKb) : '-'
    const run = r.jexRunMs > 0 ? r.jexRunMs.toFixed(1) : '-'
    console.log(
      `| \`${r.pkg}\` | ${r.version} | ${r.mode} | **${r.status}** | ${build} | ${size} | ${r.nodeMs.toFixed(1)} | ${run} | ${r.collections} | ${r.detail} |`,
    )
  }

  const nativePass = rows.filter((r) => r.mode === 'native' && r.status === 'PASS').length
  const nativeTotal = rows.filter((r) => r.mode === 'native').length

  const shimPass = rows.filter((r) => r.mode === 'compat-shim' && r.status === 'PASS').length
  console.log(
    `\nSummary: ${nativePass}/${nativeTotal} unmodified npm packages compile & run natively with 0 leaks (+${shimPass} verified via jex.compat.json v2 shims).`,
  )
}

async function main() {
  const args = process.argv.slice(2)
  if (args.includes('--web')) {
    await runWebBench(rootDir, cliPath, args)
    return
  }

  const withCompat = args.includes('--compat')
  const filter = args.filter((a) => !a.startsWith('--'))
  const selected = filter.length ? CASES.filter((c) => filter.includes(c.pkg)) : CASES

  ensureInstalled(selected)

  const rows: BenchRow[] = []
  for (const c of selected) {
    const nativeRow = runCase(c, false)
    rows.push(nativeRow)
    if (withCompat && (c.compatShim || c.compatTarget || nativeRow.status !== 'PASS')) {
      rows.push(runCase(c, true))
    }
  }

  printMarkdown(rows)
}

await main()
