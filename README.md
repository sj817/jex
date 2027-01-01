English | [简体中文](./README.zh-CN.md)

# Jex

`TypeScript / JavaScript → Zig 0.16.0 → Native x64 Executable` · **`v0.2.0-beta.1`**

AOT native compiler powered by Oxc + Zig 0.16.0 — no V8, no bytecode VM, no JIT, no tracing GC

- **`677 KB`** standalone binary · **`0.008 ms`** compute cold boot · **8/8** benchmarks **`2.54x–4839x`** faster than Node.js `v24.22.1`
- **`5x–10x`** lower RSS on real npm packages (`yaml@2.9.1`: `7.3 MB` vs `70.8 MB`)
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

Environment: `Windows 11 Pro for Workstations (Build 26300) · Intel Core i9-14900KF (24C/32T) · Node.js v24.22.1 · Zig 0.16.0`

### Compute (`scripts/perf-bench.ts`, 8/8 `0B` leak)

| Benchmark | Node v24.22.1 | Jex Small | Jex Fast | Speedup |
| --- | ---: | ---: | ---: | ---: |
| `cold_boot (noop)` | 38.7 ms | 0.001 ms | 0.008 ms | 4839.6x (677/804 KB) |
| `char_scan (40M)` | 115.4 ms | 38.3 ms | 22.6 ms | 5.11x |
| `vec_sra (20M)` | 82.9 ms | 20.6 ms | 17.1 ms | 4.84x |
| `mandelbrot (400x400)` | 8.73 ms | 2.29 ms | 2.25 ms | 3.87x |
| `arr_ops (20M)` | 12.3 ms | 5.17 ms | 3.25 ms | 3.79x |
| `sum_loop (50M)` | 49.2 ms | 15.1 ms | 15.1 ms | 3.26x |
| `fib(38)` | 204.8 ms | 75.4 ms | 62.2 ms | 3.30x |
| `bitwise (30M)` | 87.4 ms | 34.3 ms | 34.2 ms | 2.55x |

### Real CLI & Packages (`marked@18.4.5` & `yaml@2.9.1`, `0B` leak)

| Workload | Node v24.22.1 | Jex v0.2.0-beta.1 | Comparison |
| --- | ---: | ---: | ---: |
| `marked@18.4.5 --version` | 119.8 ms | 37.8 ms | 3.17x faster |
| `marked@18.4.5 4 KB CLI` | 135.5 ms | 41.8 ms | 3.24x faster |
| `marked@18.4.5 128 KB CLI` | 151.9 ms (0.82 MB/s) | 44.9 ms (2.78 MB/s) | 3.38x faster |
| `marked@18.4.5 200x32 KB` | 372.1 ms (537 docs/s) | 233.4 ms (857 docs/s) | 1.59x faster |
| `yaml@2.9.1 --bench 1 (wall)` | 147.1 ms (70.8 MB RSS) | 25.5 ms (7.3 MB RSS) | 5.78x · 9.7x lower RSS |
| `yaml@2.9.1 --bench 50 (wall)` | 172.4 ms (77.7 MB RSS) | 39.9 ms (7.7 MB RSS) | 4.32x · 16 vs 17 ms proc |
| `yaml@2.9.1 --bench 1000` | 144/295.7 ms (81.7 MB) | 299/323.3 ms (16.4 MB) | 5.0x lower RSS |

### Layered Backend (`hono-conduit-67`, 15 modules Hono + Zod + SQLite + Crypto)

| Target | Size | Cold Boot | Keep-Alive 1c | 32c req/s |
| --- | ---: | ---: | ---: | ---: |
| Node 24 | - | 280.2 ms | 2203 | 2483 |
| Jex Fast (44 modules, `0B`) | 8.13 MB | 69.4 ms | 3381 | 4648 |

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

## Docs

[Changelog](CHANGELOG.md) · [npm Compatibility](docs/npm-compatibility.md) · [Roadmap](ROADMAP.md) · [AGENTS](AGENTS.md) · [Contributing](CONTRIBUTING.md) · [Components](COMPONENTS.md)
