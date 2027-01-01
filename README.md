English | [简体中文](./README.zh-CN.md)

# Jex

`TypeScript / JavaScript → Zig 0.16.0 → Native x64 Executable` · **`v0.2.0-beta.1`**

AOT native compiler powered by Oxc + Zig 0.16.0 — no V8, no bytecode VM, no JIT, no tracing GC

- **`677 KB`** standalone binary · **`0.014 ms`** compute cold boot (Small `0.001 ms`) · **8/8** benchmarks faster than Node.js `v24.22.1` (**`2.55x–2593x`**) and Bun `1.5.0` (**`1.48x–1026x`**)
- Peak RSS **`5.5x–10.6x`** lower than Node and **`3.2x–6.0x`** lower than Bun (`yaml@2.9.1`: `7.3 MB` vs `74.2 MB` / `23.4 MB`)
- `hono-conduit-67` 32c throughput **`8,770 req/s`** — beats Bun `1.5.0` (`6,165 req/s`, **`1.42x`**) and Node 24 (`4,623 req/s`, **`1.90x`**)
- Dual memory modes: deterministic acyclic **ARC** (default) and zero-refcount **`--no-arc`**
- Compile-time IR feature trimming with on-demand static SQLite, Brotli, Mbed-TLS, and nghttp2

> [!WARNING]
> `v0.2.0-beta.1` is an active pre-release targeting Windows x64 native executables
> Default ARC is acyclic — cyclic strong-reference object graphs exit with code `2` and a path diagnostic

## Quick Start

Requirements: Node.js 22.18+ (24 recommended) and Zig 0.16.0

```bash
npm ci --ignore-scripts
node jex.ts build examples/fib.ts -o dist/fib.exe
./dist/fib.exe
```

| Command | Purpose |
| --- | --- |
| `node jex.ts build <file> [-o out]` | Compile entry and modules to native executable |
| `node jex.ts build <file> --fast` | Build with `-O ReleaseFast` maximum speed |
| `node jex.ts build <file> --no-arc` | Build with refcounting disabled |
| `node jex.ts build <file> --no-builtin-compat` | Disable built-in `compat/` registry |
| `node jex.ts build <file> --memory-stats` | Print exit leak and container stats |
| `node jex.ts check <file>` | Run frontend syntax and binding checks |
| `node jex.ts emit-zig <file> -o out.zig` | Export generated Zig and trimmed runtime |
| `node jex.ts clean` | Clear `.jex/cache` generator cache |
| `npm run check` | Run typecheck, lint, and full test suite |

Exit codes: `0` ok · `1` uncaught error or rejection · `2` unsupported op or ARC cycle · `3` memory mismatch

## Language & Memory

| Capability | Scope |
| --- | --- |
| Syntax & flow | TS erasure, `let`/`const`/`var`/`using`, destructuring, spread, templates, `try`/`catch`/`finally` |
| Modules | ESM, `tsconfig` `paths`, `node_modules`, static CJS/JSON, cycles, SemVer `compat/` |
| Classes | `class`, `extends Array`, `#private`, `get`/`set`, `static {}`, `new.target`, `__proto__` |
| Functions & async | Closures, recursion, `this`/`arguments`, `Promise`, `async`/`await`, generators |
| Memory modes | Default ARC (mutable + cycle check) · `--no-arc` (zero refcount, sync read-only) |

## Node.js API Compatibility

### Built-in Modules

| Module | Status | Notes |
| --- | :---: | --- |
| `node:path` / `posix` / `win32` | ✅ | |
| `node:os`, `node:buffer`, `node:string_decoder` | ✅ | |
| `node:zlib`, `node:url`, `node:querystring`, `node:punycode` | ✅ | |
| `node:dns` / `promises`, `node:tls`, `node:https` | ✅ | |
| `node:readline`, `node:stream/promises`, `node:timers/promises` | ✅ | |
| `node:assert`, `node:util`, `node:console`, `node:constants` | ✅ | |
| `node:perf_hooks`, `node:diagnostics_channel`, `node:v8` | ✅ | |
| `node:events`, `node:dgram`, `node:timers`, `node:async_hooks` | ✅ | |
| `node:net`, `node:sqlite`, `node:tty`, `node:stream` / `web` | ✅ | |
| `node:http`, `node:http2`, `node:crypto`, `node:test` | ✅ | |
| `node:fs` / `promises`, `node:process`, `node:child_process` | ✅ | |
| `node:worker_threads`, `node:module` | ✅ | |
| `node:cluster` | ❌ | Multi-process handle sharing conflicts with AOT |
| `node:vm`, `node:repl` | ❌ | Dynamic runtime evaluation — no JS engine embedded |
| `node:inspector`, `node:trace_events` | ❌ | Depends on V8 debug and trace pipelines |
| `node:domain` | ❌ | Deprecated by Node.js — use `node:async_hooks` |
| `node:wasi` | ❌ | Requires WebAssembly runtime |

### Globals & Web APIs

| API | Status | Notes |
| --- | :---: | --- |
| `Object`, `Array`, `String`, `Number`, `Math`, `BigInt`, `Symbol`, `Date`, `JSON`, `RegExp` | ✅ | |
| `Map`, `Set`, `WeakMap`, `WeakSet`, `Proxy`, `Reflect`, `Iterator`, `DisposableStack` | ✅ | |
| `ArrayBuffer`, `DataView`, 12 `TypedArray`, `Buffer`, `TextEncoder`/`TextDecoder`, `atob`/`btoa` | ✅ | |
| `fetch`, `Headers`/`Request`/`Response`, `FormData`, `Blob`/`File`, `URL`/`URLPattern`, `WebSocket` | ✅ | |
| `Promise`, `queueMicrotask`, timers, `EventTarget`, `AbortController`, channels | ✅ | |
| `Intl`, `crypto.subtle`, `performance`, `structuredClone`, `globalThis`, `navigator` | ✅ | |
| `Error` (9 standard subclasses, `Error.prepareStackTrace` `CallSite`) | ✅ | |
| `eval` / `new Function` | ❌ | Requires runtime compiler — no JS engine |
| Dynamic `require()` / `import()` | ❌ | Static AOT only — N-API `.node` supported |
| V8 C++ native addons | ❌ | Use N-API `.node` via `process.dlopen` |
| `SharedArrayBuffer` / `Atomics` | ❌ | Single-threaded runtime today |
| `WeakRef` / `FinalizationRegistry` | ❌ | Requires tracing GC finalization |
| Strong-reference ARC cycles | ❌ | Rejected with path diagnostic (code `2`) |
| Decorators / param props / custom thenables | ❌ | Not yet implemented |

## Benchmarks

Environment: `Windows 11 Pro for Workstations (Build 26300) · Intel Core i9-14900KF (24C/32T) · Node.js v24.22.1 · Bun 1.5.0 · Zig 0.16.0`

### Compute & Cold Boot (`node scripts/perf-bench.ts --bun`)

| Benchmark | Node v24.22.1 | Bun 1.5.0 | Jex Fast | vs Node / Bun |
| --- | ---: | ---: | ---: | ---: |
| `cold_boot (noop)` | 36.3 ms | 14.4 ms | 0.014 ms (`677 KB` Small 0.001 ms) | 2592.8x / 1025.7x |
| `char_scan (40M)` | 119.3 ms | 78.1 ms | 22.0 ms | 5.42x / 3.55x |
| `vec_sra (20M)` | 91.6 ms | 90.7 ms | 18.2 ms | 5.03x / 4.98x |
| `mandelbrot (400x400)` | 10.8 ms | 10.7 ms | 2.29 ms | 4.72x / 4.67x |
| `arr_ops (20M)` | 14.8 ms | 17.7 ms | 3.25 ms | 4.57x / 5.45x |
| `sum_loop (50M)` | 50.2 ms | 55.1 ms | 15.3 ms | 3.28x / 3.61x |
| `bitwise (30M)` | 88.3 ms | 51.1 ms | 34.4 ms | 2.56x / 1.48x |
| `fib(38)` | 207.7 ms | 146.6 ms | 81.3 ms | 2.55x / 1.80x |

### Real CLI & Packages (`marked@18.4.5` & `yaml@2.9.1`)

| Workload | Node v24.22.1 | Bun 1.5.0 | Jex Fast | vs Node / Bun |
| --- | ---: | ---: | ---: | ---: |
| `marked --version` | 141.2 ms | 106.0 ms | 49.3 ms | 2.86x / 2.15x |
| `marked 4 KB CLI` | 151.1 ms | 112.5 ms | 50.9 ms | 2.97x / 2.21x |
| `marked 128 KB CLI` | 174.0 ms (0.72 MB/s) | 141.4 ms (0.88 MB/s) | 57.8 ms (2.16 MB/s) | 3.01x / 2.45x |
| `marked 200x32 KB` | 440.5 ms (454/s) | 688.1 ms (291/s) | 255.3 ms (784/s) | 1.73x / 2.70x |
| `yaml --bench 1` | 5/184.5 ms (74.2 MB) | 8/150.3 ms (23.4 MB) | 2/52.2 ms (7.3 MB) | 3.53x / 2.88x wall, 10.2x / 3.2x lower RSS |
| `yaml --bench 50` | 23/276.6 ms (81.1 MB) | 29/200.7 ms (46.0 MB) | 17/103.5 ms (7.7 MB) | 2.67x / 1.94x wall, 10.6x / 6.0x lower RSS |
| `yaml --bench 1000` | 188/428.3 ms (85.1 MB) | 204/397.4 ms (69.9 MB) | 363/415.6 ms (15.4 MB) | 1.03x / 0.96x wall, 5.5x / 4.5x lower RSS |

### Layered Backend (`hono-conduit-67`)

| Runtime | Cold Boot | Keep-Alive 1c | 32c req/s | Peak Leaks |
| --- | ---: | ---: | ---: | ---: |
| Node v24.22.1 | 295.4 ms | 2,390 req/s | 4,623 req/s | - |
| Bun 1.5.0 | 232.5 ms | 3,335 req/s | 6,165 req/s | - |
| Jex Fast (7.18 MB) | 86.9 ms (3.40x / 2.68x) | 4,138 req/s (1.73x / 1.24x) | 8,770 req/s (1.90x / 1.42x) | 0B (5062/5062) |

### Zero-Mod OSS Benchmarks (`--no-builtin-compat --fast`)

| Package | Cold Boot (N / B / J) | Throughput / Output | Peak RSS (N / B / J) | Size / Leaks |
| --- | ---: | ---: | ---: | ---: |
| `@trpc/server@11.37.2` | 415.1 / 283.4 / 59.2 ms (7.01x / 4.79x) | 1,353 / 1,829 / 4,343 req/s (3.21x / 2.37x) | 90.8 / 48.3 / 9.9 MB (9.2x / 4.9x lower) | 5.12 MB |
| `serve-handler@6.1.8` | 544.3 / 374.8 / 35.3 ms (15.4x / 10.6x) | 6/6 routes (dir, ETag, Range 206) | 96.5 / 46.7 / 13.4 MB (7.2x / 3.5x lower) | 4.87 MB |
| `markdown-it@15.3.0` | - | 200x32 KB GFM exact match | 118.8 / 101.5 / 29.8 MB (4.0x / 3.4x lower) | 4.69 MB, 0B (75979/75979) |

### Web Frameworks (Keep-Alive, `--fast`, `0B` leak)

| Framework | Mode | Size | 1c req/s (N / J) | 32c req/s (N / J) |
| --- | --- | ---: | ---: | ---: |
| `polka@0.5.2` | unmodified | 2.71 MB | 14281 / 18753 | 34210 / 33828 |
| `hono@4.13.28` | unmodified | 5.11 MB | 8921 / 13340 | 21613 / 30077 |
| `fastify@5.12.10` | `compat/` | 3.71 MB | 12610 / 17549 | 32838 / 35749 |
| `koa@2.16.4` | `compat/` | 3.38 MB | 13401 / 17193 | 29103 / 34171 |
| `koa@3.3.1` | `compat/` | 3.38 MB | 12427 / 12654 | 26860 / 30743 |
| `express@4.21.2` | `compat/` | 10.35 MB | 9665 / 13796 | 21033 / 26676 |
| `express@5.3.0` | `compat/` | 12.06 MB | 10053 / 9839 | 19522 / 18272 |
| `node:sqlite` API | zero-dep | 3.97 MB | 12430 / 17163 | 23398 / 37371 |

## Verified npm Packages

40 unique package names (42 verified package entries, 30 direct zero-mod AOT `--no-builtin-compat`)

| Category | Direct Zero-Mod AOT (`--no-builtin-compat`) | Built-in `compat/` Zero-Config |
| --- | --- | --- |
| Web & HTTP | `hono@4.13.28`, `polka@0.5.2`, `@trpc/server@11.37.2`, `serve-handler@6.1.8`, `@koa/router@13.1.1`, `cookie@2.0.2`, `mime-types@3.0.2`, `cors@2.8.6`, `escape-html@1.0.3` | `express@4.21.2`, `express@5.3.0`, `fastify@5.12.10`, `koa@2.16.4`, `koa@3.3.1` |
| CLI & Config | `picocolors@1.1.1`, `kleur@4.1.5`, `minimist@1.2.8`, `ini@7.0.0`, `pathe@2.0.3`, `dotenv@18.0.10` | `commander@15.1.0`, `chalk@6.0.1` |
| Parsers & Rendering | `yaml@2.9.1`, `qs@6.17.2`, `markdown-it@15.3.0` | `marked@18.4.5`, `fast-xml-parser@5.12.2` |
| Validation, Crypto & IDs | `tiny-invariant@1.3.3`, `nanoid@6.0.2`, `uuid@14.0.3` | `zod@4.6.7`, `jsonwebtoken@9.0.3` |
| Utilities, Async & Time | `lodash-es@4.18.1`, `lru-cache@11.6.8`, `semver@7.8.6`, `p-limit@7.3.3`, `klona@2.0.6`, `clsx@2.1.1`, `mitt@3.0.1`, `ms@2.1.3`, `bytes@3.1.2` | `dayjs@1.11.23` |

## Docs

[Changelog](CHANGELOG.md) · [npm Compatibility](docs/npm-compatibility.md) · [Roadmap](ROADMAP.md) · [AGENTS](AGENTS.md) · [Contributing](CONTRIBUTING.md) · [Components](COMPONENTS.md)
