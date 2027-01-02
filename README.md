English | [简体中文](./README.zh-CN.md)

# Jex

`TypeScript / JavaScript → Zig 0.16.0 → Native Executable` · **`v0.6.0-beta.1`**

AOT native compiler powered by Oxc + Zig 0.16.0 — no V8, no bytecode VM, no JIT, no tracing GC

- **`699–833 KB`** `cold_boot` Windows binaries · **`0.009 ms`** Fast boot (Small **`0.004 ms`**) · **8/8** benchmarks faster than Node.js `v24.22.1` (**`2.56x–5355x`**) and Bun `1.5.0` (**`2.20x–1009x`**)
- Zero-dep static `musl` ELF on Linux x64/ARM64 · **`5.88 MB`** RSS on `@trpc/server` (`5,509 req/s`) · **`6.27 MB`** RSS on `serve-handler` (`6,925 req/s`) · `SO_REUSEPORT` 4-Worker **`49.2k req/s`** (`2.55 MB` RSS)
- Peak RSS up to **`70.9x`** lower than Node and **`7.0x`** lower than Bun (`date-fns@4.4.0`: `6.54 MB` vs `463.38 MB`, `superjson`: `7.07 MB` vs `49.08 MB`)
- **`85+`** verified unique npm packages with only **6** built-in `compat/` entries — `marked`, `dayjs`, `chalk`, and `commander` compile directly with zero modification
- 1024-slot `InstanceofIC`, 4096-slot short-slice interning + 64 KB zero-copy slices, sharded parallel AOT regex `.obj` cache, persistent frontend cache, and all 43 `Date.prototype` methods

> [!WARNING]
> `v0.6.0-beta.1` is an active pre-release supporting **Windows x64**, **Linux x64/ARM64** (zero-dep static `musl` ELF), and **macOS ARM64**
> Default ARC reclaims cyclic graphs via 4-color Bacon-Rajan `CycleGc` — pass `--strict-acyclic` to reject cycles with exit code `2`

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
| `node jex.ts build <file> --target <spec>` | Cross-compile `windows-x64`, `linux-x64`, `linux-arm64`, `macos-arm64` |
| `node jex.ts build <file> --fast` | Build with `-O ReleaseFast` maximum speed |
| `node jex.ts build <file> --strict-acyclic` | Reject strong-reference cycles with exit code `2` |
| `node jex.ts build <file> --no-arc` | Build with refcounting disabled |
| `node jex.ts build <file> --no-builtin-compat` | Disable built-in `compat/` registry |
| `node jex.ts build <file> --memory-stats` | Print exit leak and container stats |
| `node jex.ts check <file>` | Run frontend syntax and binding checks |
| `node jex.ts emit-zig <file> -o out.zig` | Export generated Zig and trimmed runtime |
| `node jex.ts clean` | Clear `.jex/cache` generator cache |
| `npm run check` | Run typecheck, lint, and full test suite |

Linux targets default to static `musl` and cross-archive C dependencies (SQLite, Brotli, Mbed-TLS, nghttp2) via built-in extraction and `zig cc`

Exit codes: `0` ok · `1` uncaught error or rejection · `2` unsupported op or strict cycle · `3` memory mismatch

## Architecture & Language

| Layer | Design |
| --- | --- |
| Syntax & flow | TS erasure, `let`/`const`/`var`/`using`, destructuring, spread, templates, `try`/`catch`/`finally`, 43 `Date.prototype` methods |
| Modules & cache | ESM, `tsconfig` `paths`, `node_modules`, static CJS/JSON, cycles, 6-entry `compat/`, persistent frontend cache, built-in dep extraction |
| Object & dispatch | 64-slot `PropShape`, 1024-slot `InstanceofIC`, tail borrow elimination, env-less closures, ES5 prototype `MethodIC`, `#private` |
| Strings & regex | 4096-slot short-slice interning, 64 KB zero-copy slices, zero-widening ASCII, sharded parallel AOT regex `.obj` cache |
| Memory modes | 4-color Bacon-Rajan `CycleGc` + SLUB `pool4..64` / `fastDropInline` · `--strict-acyclic` · `--no-arc` |
| Native HTTP I/O | Win32 `WSAPoll` / POSIX `eventfd`, Linux `SO_REUSEPORT` (`reusePort: true`), `std.crypto.tls` + `mbedTLS 3.6.3` HTTPS/HTTP2 & `fetch` |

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
| `node:http`, `node:http2`, `node:crypto`, `node:test` | ✅ | Linux `SO_REUSEPORT` (`reusePort: true`) |
| `node:fs` / `promises`, `node:process`, `node:child_process` | ✅ | |
| `node:worker_threads`, `node:module` | ✅ | |
| `node:cluster` | ❌ | Multi-process handle sharing conflicts with AOT — use `SO_REUSEPORT` |
| `node:vm`, `node:repl` | ❌ | Dynamic runtime evaluation — no JS engine embedded |
| `node:inspector`, `node:trace_events` | ❌ | Depends on V8 debug and trace pipelines |
| `node:domain` | ❌ | Deprecated by Node.js — use `node:async_hooks` |
| `node:wasi` | ❌ | Requires WebAssembly runtime |

### Globals & Web APIs

| API | Status | Notes |
| --- | :---: | --- |
| `Object`, `Array`, `String`, `Number`, `Math`, `BigInt`, `Symbol`, `Date`, `JSON`, `RegExp` | ✅ | All 43 dynamic `Date.prototype` methods |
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

Environment: `Windows 11 x86_64 · P-Core (EcoQoS off, HIGH_PRIORITY_CLASS) · Node.js v24.22.1 · Bun 1.5.0 · Zig 0.16.0 · WSL2 Ubuntu-24.04`

### Compute & Cold Boot (`perf-bench`, P-Core)

| Benchmark | Node v24.22.1 | Bun 1.5.0 | Jex Fast | vs Node / Bun |
| --- | ---: | ---: | ---: | ---: |
| `cold_boot (noop)` | 48.2 ms | 9.085 ms | 0.009 ms (Small 0.004 ms) | 5355x / 1009x |
| `char_scan (40M)` | 118.6 ms | 80.6 ms | 21.5 ms | 5.51x / 3.74x |
| `vec_sra (20M)` | 81.7 ms | 79.0 ms | 17.5 ms | 4.66x / 4.50x |
| `mandelbrot (400x400)` | 10.5 ms | 10.3 ms | 2.253 ms | 4.65x / 4.56x |
| `arr_ops (20M)` | 12.5 ms | 12.6 ms | 3.252 ms | 3.85x / 3.86x |
| `sum_loop (50M)` | 50.3 ms | 54.4 ms | 15.0 ms | 3.34x / 3.61x |
| `fib(38)` | 205.4 ms | 141.1 ms | 64.1 ms | 3.21x / 2.20x |
| `bitwise (30M)` | 87.5 ms | 152.5 ms | 34.2 ms | 2.56x / 4.45x |

### Zero-Mod OSS Ecosystem (`--no-builtin-compat --fast`, P-Core, 3-run median)

| Package | Compute (N / B / J) | Peak RSS (N / B / J) | Size | Notes |
| --- | ---: | ---: | ---: | --- |
| `@trpc/server@11.37.2` | 208.79 / 176.35 / 115.11 ms | 85.99 / 50.11 / 9.73 MB | 5.18 MB | 3,475 req/s KA |
| `serve-handler@6.1.8` | 400.93 / 378.92 / 383.71 ms | 84.38 / 50.55 / 12.22 MB | 4.93 MB | 1,303 req/s KA |
| `graphql@17.2.0` (1x) | 5.63 / 5.84 / 3.21 ms | 66.41 / 35.75 / 10.67 MB | 10.91 MB | 37.4 ms wall |
| `graphql@17.2.0` (500x) | 224.46 / 286.11 / 1055.36 ms | 91.53 / 66.10 / 23.55 MB | 10.91 MB | 3.9x / 2.8x RSS |
| `date-fns@4.4.0` | 90.00 / 24.80 / 89.80 ms | 463.38 / 45.80 / 6.54 MB | 2.32 MB | 70.9x / 7.0x RSS |
| `valibot@1.6.0` | 7.72 / 6.76 / 18.30 ms | 64.85 / 28.50 / 5.04 MB | 1.86 MB | 12.9x / 5.7x RSS |
| `superjson@2.2.7` | 32.44 / 30.84 / 104.92 ms | 65.07 / 49.08 / 7.07 MB | 2.89 MB | 9.2x / 6.9x RSS |
| `sucrase@3.35.1` | 43.41 / 56.08 / 213.60 ms | 72.76 / 59.43 / 28.50 MB | 5.99 MB | 2.6x / 2.1x RSS |
| `terser@5.51.4` | 100.17 / 173.76 / 362.94 ms | 88.89 / 86.44 / 15.09 MB | 11.85 MB | 5.9x / 5.7x RSS |
| `acorn@8.19.2` | 126.58 / 117.38 / 970.53 ms | 71.81 / 71.13 / 14.78 MB | 4.77 MB | 4.9x / 4.8x RSS |
| `highlight.js@11.13.0` | 64.13 / 61.32 / 203.81 ms | 89.04 / 55.57 / 29.53 MB | 10.78 MB | 3.0x / 1.9x RSS |
| `markdown-it@15.3.0` | 464.87 / 643.60 / 3696.44 ms | 98.35 / 83.26 / 39.59 MB | 4.98 MB | 2.5x / 2.1x RSS |

### Cross-Target Artifacts & WSL2 Linux Static `musl` ELF

| Target / Workload | Binary Size | Latency / Rate | Peak RSS | Mode |
| --- | ---: | ---: | ---: | --- |
| `cold_boot` (`windows-x64`) | 699 KB | 0.004 ms compute | — | Small (Fast 833 KB) |
| `fib.ts` (`windows-x64`) | 700 KB | 86.8 ms compute | — | Small (Fast 834 KB) |
| `@trpc/server` (WSL2) | 4.76 MB | 72.61 ms / 5,509 req/s | 5.88 MB | Static `musl` ELF |
| `serve-handler` (WSL2) | 4.48 MB | 72.20 ms / 6,925 req/s | 6.27 MB | Static `musl` ELF |
| `SO_REUSEPORT` 4-Worker (WSL2) | 2.25 MB | 40.62 ms / 49.2k req/s | 2.55 MB | Static `musl` · 0 errors |

## Verified npm Packages

85+ unique verified npm packages with zero leaks — built-in `compat/` trimmed to just 6 entries

| Category | Direct Zero-Mod AOT (`--no-builtin-compat`) | Built-in `compat/` (6 total) |
| --- | --- | --- |
| Web & HTTP | `hono@4.13.28`, `polka@0.5.2`, `@trpc/server@11.37.2`, `serve-handler@6.1.8`, `@koa/router@13.1.1`, `cookie@2.0.2`, `mime-types@3.0.2`, `cors@2.8.6`, `escape-html@1.0.3`, `content-type@1.0.5`, `etag@1.8.1`, `negotiator@0.6.5`, `range-parser@1.2.1` | `express@4.21.2`/`5.3.0`, `fastify@5.12.10`, `koa@2.16.4`/`3.3.1` |
| Compilers & Tooling | `graphql@17.2.0`, `highlight.js@11.13.0`, `sucrase@3.35.1`, `terser@5.51.4`, `acorn@8.19.2` | |
| CLI & Config | `commander@15.1.0`, `chalk@6.0.1`, `picocolors@1.1.1`, `kleur@4.1.5`, `minimist@1.2.8`, `ini@7.0.0`, `pathe@2.0.3`, `dotenv@18.0.10` | |
| Parsers & Rendering | `marked@18.4.5`, `yaml@2.9.1`, `qs@6.17.2`, `markdown-it@15.3.0`, `superjson@2.2.7`, `entities@8.1.0` | `fast-xml-parser@5.12.2` |
| Validation, Crypto & IDs | `valibot@1.6.0`, `tiny-invariant@1.3.3`, `nanoid@6.0.2`, `uuid@14.0.3` | `zod@4.6.7`, `jsonwebtoken@9.0.3` |
| Utilities, Async & Time | `dayjs@1.11.23`, `date-fns@4.4.0`, `lodash-es@4.18.1`, `lru-cache@11.6.8`, `semver@7.8.6`, `p-limit@7.3.3`, `klona@2.0.6`, `clsx@2.1.1`, `mitt@3.0.1`, `ms@2.1.3`, `bytes@3.1.2`, `picomatch@4.0.7`, `ipaddr.js@1.9.1`, + 25+ more | |

## Docs

[Changelog](CHANGELOG.md) · [npm Compatibility](docs/npm-compatibility.md) · [Roadmap](ROADMAP.md) · [AGENTS](AGENTS.md) · [Contributing](CONTRIBUTING.md) · [Components](COMPONENTS.md)
