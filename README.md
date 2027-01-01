English | [简体中文](./README.zh-CN.md)

# Jex

`TypeScript / JavaScript → Zig 0.16.0 → Native x64 Executable` · **`v0.2.0-beta.1`**

AOT native compiler powered by Oxc + Zig 0.16.0 — no V8, no bytecode VM, no JIT, no tracing GC

- **`694 KB`** standalone binary · **`0.011 ms`** compute cold boot (Small `0.001 ms`) · **8/8** benchmarks faster than Node.js `v24.22.1` (**`2.56x–3355x`**) and Bun `1.5.0` (**`2.27x–838x`**)
- Peak RSS **`5.8x–87.7x`** lower than Node and **`3.2x–8.7x`** lower than Bun (`date-fns@4.4.0`: `5.4 MB` vs `476.2 MB` / `47.2 MB`)
- `hono-conduit-67` 32c throughput **`8,770 req/s`** — beats Bun `1.5.0` (`6,165 req/s`, **`1.42x`**) and Node 24 (`4,623 req/s`, **`1.90x`**)
- Three memory modes: **ARC + intrusive Bacon-Rajan `CycleGc`** (default, `Collection` stays `96B`), **`--strict-acyclic`** (exit `2` + path diagnostic), and zero-refcount **`--no-arc`**
- Compile-time IR feature trimming with on-demand static SQLite, Brotli, Mbed-TLS, and nghttp2

> [!WARNING]
> `v0.2.0-beta.1` is an active pre-release targeting Windows x64 native executables
> Default ARC reclaims cyclic graphs via intrusive Bacon-Rajan `CycleGc` — pass `--strict-acyclic` to reject cycles with exit code `2`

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
| `node jex.ts build <file> --strict-acyclic` | Reject strong-reference cycles with exit code `2` |
| `node jex.ts build <file> --no-arc` | Build with refcounting disabled |
| `node jex.ts build <file> --no-builtin-compat` | Disable built-in `compat/` registry |
| `node jex.ts build <file> --memory-stats` | Print exit leak and container stats |
| `node jex.ts check <file>` | Run frontend syntax and binding checks |
| `node jex.ts emit-zig <file> -o out.zig` | Export generated Zig and trimmed runtime |
| `node jex.ts clean` | Clear `.jex/cache` generator cache |
| `npm run check` | Run typecheck, lint, and full test suite |

Exit codes: `0` ok · `1` uncaught error or rejection · `2` unsupported op or strict cycle · `3` memory mismatch

## Language & Memory

| Capability | Scope |
| --- | --- |
| Syntax & flow | TS erasure, `let`/`const`/`var`/`using`, destructuring, spread, templates, `try`/`catch`/`finally` |
| Modules | ESM, `tsconfig` `paths`, `node_modules`, static CJS/JSON, cycles, SemVer `compat/` |
| Classes | `class`, `extends Array`/`Map`/`Set`, `#private`, `get`/`set`, `static {}`, `new.target`, `__proto__` |
| Functions & async | Closures, recursion, `this`/`arguments`, `Promise`, `async`/`await`, generators |
| Memory modes | ARC + `CycleGc` (`96B` `Collection`) · `--strict-acyclic` (cycle error) · `--no-arc` (sync read-only) |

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
| Decorators / param props / custom thenables | ❌ | Not yet implemented |

## Benchmarks

Environment: `Windows 11 Pro for Workstations (Build 26300) · Intel Core i9-14900KF (24C/32T) · Node.js v24.22.1 · Bun 1.5.0 · Zig 0.16.0`

### Compute & Cold Boot (`node scripts/perf-bench.ts --bun`)

| Benchmark | Node v24.22.1 | Bun 1.5.0 | Jex Fast | vs Node / Bun |
| --- | ---: | ---: | ---: | ---: |
| `cold_boot (noop)` | 36.9 ms | 9.22 ms | 0.011 ms (`694 KB` Small 0.001 ms) | 3355x / 838x |
| `char_scan (40M)` | 115.9 ms | 77.2 ms | 20.1 ms | 5.78x / 3.85x |
| `vec_sra (20M)` | 85.3 ms | 74.3 ms | 17.5 ms | 4.87x / 4.24x |
| `mandelbrot (400x400)` | 10.4 ms | 9.74 ms | 2.251 ms | 4.64x / 4.33x |
| `arr_ops (20M)` | 12.7 ms | 12.3 ms | 3.277 ms | 3.88x / 3.76x |
| `sum_loop (50M)` | 49.6 ms | 54.6 ms | 15.1 ms | 3.29x / 3.62x |
| `fib(38)` | 204.1 ms | 143.8 ms | 63.4 ms | 3.22x / 2.27x |
| `bitwise (30M)` | 87.6 ms | 152.7 ms | 34.2 ms | 2.56x / 4.46x |

### Zero-Mod OSS Giants (`--no-builtin-compat --fast`, `0B` leak)

| Package | Latency / Throughput (N / B / J) | Peak RSS (N / B / J) | Size | Modules |
| --- | ---: | ---: | ---: | ---: |
| `@trpc/server@11.37.2` | 2,437 / 3,774 / 4,720 req/s (KA GET+POST) | 94.6 / 50.1 / 9.5 MB | 5.23 MB | 10 |
| `serve-handler@6.1.8` | 440.2 / 325.5 / 281.9 ms (1,951 req/s KA) | 93.5 / 51.1 / 13.0 MB | 4.87 MB | 17 |
| `graphql@17.2.0` | 219.9 / 112.9 / 59.2 ms (2.94 ms compute) | 79.0 / 35.7 / 10.7 MB | 11.3 MB | 180 |
| `date-fns@4.4.0` | 986.5 / 123.7 / 100.6 ms (5,000 UTC pipes) | 476.2 / 47.2 / 5.4 MB (87.7x / 8.7x) | 2.05 MB | 305 |
| `valibot@1.6.0` | 132.5 / 67.6 / 28.3 ms (5,000 validations) | 77.1 / 28.6 / 4.9 MB (15.7x / 5.8x) | 1.64 MB | tree-shaken |

### Classic Retained Highlights (`marked@18.4.5`, `yaml@2.9.1`, `hono-conduit-67`)

| Workload | Node v24.22.1 | Bun 1.5.0 | Jex Fast | Notes |
| --- | ---: | ---: | ---: | --- |
| `hono-conduit-67` (32c) | 4,623 req/s | 6,165 req/s | 8,770 req/s | 1.90x / 1.42x, 7.18 MB, 0B leak |
| `marked 200x32 KB` | 440.5 ms (454/s) | 688.1 ms (291/s) | 255.3 ms (784/s) | 1.73x / 2.70x throughput |
| `yaml --bench 1` | 5/184.5 ms (74.2 MB) | 8/150.3 ms (23.4 MB) | 2/52.2 ms (7.3 MB) | 10.2x / 3.2x lower RSS |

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

48 unique package names (50 verified package entries, 38 direct zero-mod AOT `--no-builtin-compat`)

| Category | Direct Zero-Mod AOT (`--no-builtin-compat`) | Built-in `compat/` Zero-Config |
| --- | --- | --- |
| Web & HTTP | `hono@4.13.28`, `polka@0.5.2`, `@trpc/server@11.37.2`, `serve-handler@6.1.8`, `@koa/router@13.1.1`, `cookie@2.0.2`, `mime-types@3.0.2`, `cors@2.8.6`, `escape-html@1.0.3` | `express@4.21.2`, `express@5.3.0`, `fastify@5.12.10`, `koa@2.16.4`, `koa@3.3.1` |
| Compilers & Tooling | `graphql@17.2.0`, `highlight.js@11.13.0`, `sucrase@3.35.1`, `terser@5.51.4`, `acorn@8.19.2` | |
| CLI & Config | `picocolors@1.1.1`, `kleur@4.1.5`, `minimist@1.2.8`, `ini@7.0.0`, `pathe@2.0.3`, `dotenv@18.0.10` | `commander@15.1.0`, `chalk@6.0.1` |
| Parsers & Rendering | `yaml@2.9.1`, `qs@6.17.2`, `markdown-it@15.3.0`, `superjson@2.2.7` | `marked@18.4.5`, `fast-xml-parser@5.12.2` |
| Validation, Crypto & IDs | `valibot@1.6.0`, `tiny-invariant@1.3.3`, `nanoid@6.0.2`, `uuid@14.0.3` | `zod@4.6.7`, `jsonwebtoken@9.0.3` |
| Utilities, Async & Time | `date-fns@4.4.0`, `lodash-es@4.18.1`, `lru-cache@11.6.8`, `semver@7.8.6`, `p-limit@7.3.3`, `klona@2.0.6`, `clsx@2.1.1`, `mitt@3.0.1`, `ms@2.1.3`, `bytes@3.1.2` | `dayjs@1.11.23` |

## Docs

[Changelog](CHANGELOG.md) · [npm Compatibility](docs/npm-compatibility.md) · [Roadmap](ROADMAP.md) · [AGENTS](AGENTS.md) · [Contributing](CONTRIBUTING.md) · [Components](COMPONENTS.md)
