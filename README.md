English | [简体中文](./README.zh-CN.md)

# Jex

`TypeScript / JavaScript → Zig 0.16.0 → Native Executable` · **`v0.8.0-beta.1`**

AOT native compiler powered by Oxc + Zig 0.16.0 — no V8, no bytecode VM, no JIT, no tracing GC

- **`822–960 KB`** `cold_boot` Windows binaries · **`0.002 ms`** Small boot (**`0.011 ms`** Fast) · **8/8** benchmarks faster than Node.js `v24.22.1` (**`2.58x–3027x`**) and Bun `1.5.0` (**`1.26x–744x`**)
- **`2.09 MB`** Linux static `musl` HTTP/1.1 Keep-Alive Pipelined reactor: **`482,637 req/s`** median (**`521,806 req/s`** peak, 1-core **`164,622 req/s`**) via `SO_REUSEPORT` 4-Worker
- Peak RSS up to **`70.4x`** lower than Node and **`6.6x`** lower than Bun (`date-fns@4.4.0`: `6.75 MB` vs `475.17 MB`, `superjson@2.2.7`: `7.50 MB` vs `49.15 MB`)
- **`122`** zero-mod verified npm packages (**`116`** pure `--no-builtin-compat`) — `safe-buffer` and `zod@4.6.7` compile natively, built-in `compat/` trimmed to **4** entries
- Precompiled `jex_rt.obj` + `--fn-shards`, 132-symbol zero-V8 Node-API (`.node`), in-process `node:worker_threads` + zero-copy `SharedArrayBuffer`, `CtorIC` + 4x `MegaIC`/`ShapeTable`

> [!WARNING]
> `v0.8.0-beta.1` is an active pre-release supporting **Windows x64**, **Linux x64/ARM64** (zero-dep static `musl` ELF), and **macOS ARM64**
> Default ARC reclaims cyclic graphs via adaptive 4-color Bacon-Rajan `CycleGc` — pass `--strict-acyclic` to reject cycles with exit code `2`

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
| `node jex.ts build <file> --fn-shards` | Parallel C-ABI shard build against cached `jex_rt.obj` |
| `node jex.ts build <file> --embed <dir>[:<mount>]` | Pack assets into `.rodata` zero-copy VFS for `node:fs` |
| `node jex.ts build <file> --include-c <file.c>` | Compile C source for register-level `"jex:ffi"` calls |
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
| Build & modules | Precompiled `jex_rt.obj` + `--fn-shards` SHA-256 parallel C-ABI shards, ESM, `tsconfig` `paths`, 4-entry `compat/`, `--embed` `.rodata` VFS |
| Object & IC | 2-way `CtorIC` (no double HashMap), 4x `MegaIC`/`ShapeTable`, `setStrBorrowedIC` borrowed-key write path, 1024-slot `InstanceofIC` |
| Native & FFI | Zero-V8 132-symbol Node-API (`.node`) loader (PE import rewrite & Linux `-rdynamic`), `--include-c` + `"jex:ffi"` register-level C ABI |
| Threads & memory | On-demand `threadlocal` `node:worker_threads`, atomic `SharedBlock` zero-copy `SharedArrayBuffer`, `HAS_REF_BIT`, adaptive `CycleGc`, SLUB |
| Strings & HTTP I/O | AVX2/NEON SIMD, 4096-slot interning, zero-alloc HTTP/1.1 reactor (`HttpObjPool`, borrowed `read_buf`), `SO_REUSEPORT`, `mbedTLS 3.6.3` |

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
| `node:http`, `node:http2`, `node:crypto`, `node:test` | ✅ | `HttpObjPool` + Linux `SO_REUSEPORT` |
| `node:fs` / `promises`, `node:process`, `node:child_process` | ✅ | Zero-disk-IO `--embed` `.rodata` VFS |
| `node:worker_threads`, `node:module`, `jex:ffi` | ✅ | OS `std.Thread` + `threadlocal` + 132-symbol N-API |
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
| `SharedArrayBuffer`, `Atomics` (12 hardware ops + `wait`/`notify`) | ✅ | Atomic `SharedBlock` + kernel `Futex` |
| `fetch`, `Headers`/`Request`/`Response`, `FormData`, `Blob`/`File`, `URL`/`URLPattern`, `WebSocket` | ✅ | |
| `Promise`, `queueMicrotask`, timers, `EventTarget`, `AbortController`, channels | ✅ | |
| `Intl`, `crypto.subtle`, `performance`, `structuredClone`, `globalThis`, `navigator` | ✅ | |
| `Error` (9 standard subclasses, `Error.prepareStackTrace` `CallSite`) | ✅ | |
| `eval` / `new Function` | ❌ | Requires runtime compiler — no JS engine |
| Dynamic `require()` / `import()` | ❌ | Static AOT only — 132-symbol N-API `.node` supported |
| V8 C++ native addons | ❌ | Use N-API `.node` (`napi-rs` or legacy PE) or `"jex:ffi"` |
| `WeakRef` / `FinalizationRegistry` | ❌ | Requires tracing GC finalization |
| Decorators / param props / custom thenables | ❌ | Not yet implemented |

## Benchmarks

Environment: `Windows 11 x86_64 · P-Core (EcoQoS off, HIGH_PRIORITY_CLASS) · Node.js v24.22.1 · Bun 1.5.0 · Zig 0.16.0 · WSL2 Ubuntu`

### Compute & Cold Boot (`perf-bench`, P-Core)

| Benchmark | Node v24.22.1 | Bun 1.5.0 | Jex Fast | vs Node / Bun |
| --- | ---: | ---: | ---: | ---: |
| `cold_boot (noop)` | 33.3 ms | 8.19 ms | 0.011 ms (Small 0.002 ms) | 3027x / 744x |
| `mandelbrot (400x400)` | 10.0 ms | 9.49 ms | 2.35 ms (Small 2.27 ms) | 4.26x / 4.04x |
| `char_scan (40M)` | 116.0 ms | 78.2 ms | 21.1 ms | 5.50x / 3.71x |
| `vec_sra (20M)` | 84.5 ms | 89.0 ms | 17.6 ms | 4.80x / 5.06x |
| `arr_ops (20M)` | 13.0 ms | 12.4 ms | 3.25 ms | 4.00x / 3.82x |
| `fib(38)` | 204.4 ms | 142.1 ms | 56.0 ms | 3.65x / 2.54x |
| `sum_loop (50M)` | 49.4 ms | 53.3 ms | 15.1 ms | 3.27x / 3.53x |
| `bitwise (30M)` | 88.3 ms | 43.1 ms | 34.2 ms | 2.58x / 1.26x |

### Zero-Mod OSS Ecosystem (`--no-builtin-compat --fast`, P-Core, 3-run median)

| Package | Compute (N / B / J) | Peak RSS (N / B / J) | Size | Notes |
| --- | ---: | ---: | ---: | --- |
| `@trpc/server@11.37.2` | 236.16 / 133.38 / 125.72 ms | 94.25 / 50.43 / 10.25 MB | 5.79 MB | 3,182 req/s KA |
| `serve-handler@6.1.8` | 256.86 / 226.44 / 176.31 ms | 92.90 / 51.84 / 13.21 MB | 5.57 MB | 2,836 req/s KA |
| `graphql@17.2.0` (1x) | 6.17 / 9.59 / 4.60 ms | 78.24 / 36.50 / 10.92 MB | 11.50 MB | 55.6 ms wall |
| `graphql@17.2.0` (500x) | 178.66 / 253.02 / 1076.38 ms | 103.41 / 66.17 / 29.41 MB | 11.50 MB | 3.5x / 2.2x RSS |
| `date-fns@4.4.0` | 68.58 / 17.98 / 87.94 ms | 475.17 / 44.80 / 6.75 MB | 3.04 MB | 70.4x / 6.6x RSS |
| `valibot@1.6.0` | 6.29 / 7.14 / 17.87 ms | 76.18 / 28.70 / 5.58 MB | 2.60 MB | 13.7x / 5.1x RSS |
| `superjson@2.2.7` | 30.54 / 29.82 / 106.43 ms | 76.74 / 49.15 / 7.50 MB | 3.51 MB | 10.2x / 6.6x RSS |
| `highlight.js@11.13.0` | 54.50 / 57.94 / 184.99 ms | 100.72 / 55.48 / 52.84 MB | 11.46 MB | 1.9x / 1.0x RSS |
| `sucrase@3.35.1` | 34.60 / 43.38 / 207.84 ms | 84.48 / 57.98 / 29.17 MB | 6.62 MB | 2.9x / 2.0x RSS |
| `terser@5.51.4` | 92.99 / 151.58 / 415.91 ms | 100.83 / 85.77 / 17.88 MB | 12.31 MB | 5.6x / 4.8x RSS |
| `acorn@8.19.2` | 130.65 / 99.31 / 997.17 ms | 83.13 / 71.23 / 16.41 MB | 5.56 MB | 5.1x / 4.3x RSS |
| `markdown-it@15.3.0` | 394.96 / 366.44 / 3395.61 ms | 110.76 / 84.06 / 38.69 MB | 5.64 MB | 2.9x / 2.2x RSS |

### Cross-Target Artifacts & WSL2 Linux Static `musl` ELF

| Target / Workload | Binary Size | Latency / Rate | Peak RSS | Mode |
| --- | ---: | ---: | ---: | --- |
| `cold_boot` (`windows-x64`) | 822 KB | 0.002 ms compute | — | Small (Fast 960 KB) |
| `fib(38)` (`windows-x64`) | 823 KB | 56.0 ms compute | — | Fast (Small 87.6 ms) |
| `@trpc/server` (WSL2) | 4.93 MB | 126.63 ms / 3,159 req/s | 6.03 MB* | Static `musl` ELF |
| `serve-handler` (WSL2) | 4.67 MB | 150.86 ms / 3,314 req/s | 6.17 MB* | Static `musl` ELF (ext4) |
| `http_pico` 1-Worker (WSL2) | 2.09 MB | 210.55 ms / 189,981 req/s | 2.52 MB* | Pipelined 16x16 |
| `http_pico` 4-Worker (WSL2) | 2.09 MB | 82.88 ms / 482,637 req/s | — | `SO_REUSEPORT` · 521,806 peak |

*WSL2 standalone peak RSS measured via `/usr/bin/time -v`

## Verified npm Packages

122 zero-mod verified unique npm packages — 116 pure `--no-builtin-compat` and 4 built-in `compat/` entries

| Category | Direct Zero-Mod AOT (`--no-builtin-compat`, 116 pkgs) | Built-in `compat/` (4 total) |
| --- | --- | --- |
| Web & HTTP | `hono@4.13.28`, `polka@0.5.2`, `@trpc/server@11.37.2`, `serve-handler@6.1.8`, `@koa/router@13.1.1`, `cookie@2.0.2`, `mime-types@3.0.2`, `cors@2.8.6`, `escape-html@1.0.3`, `content-type@1.0.5`, `etag@1.8.1`, `negotiator@0.6.5`, `range-parser@1.2.1` | `express@4.21.2`/`5.3.0`, `koa@2.16.4`/`3.3.1`, `fastify@5.12.10`, `depd` |
| Compilers & Tooling | `graphql@17.2.0`, `highlight.js@11.13.0`, `sucrase@3.35.1`, `terser@5.51.4`, `acorn@8.19.2` | |
| CLI & Config | `commander@15.1.0`, `chalk@6.0.1`, `picocolors@1.1.1`, `kleur@4.1.5`, `minimist@1.2.8`, `ini@7.0.0`, `pathe@2.0.3`, `dotenv@18.0.10` | |
| Parsers & Rendering | `marked@18.4.5`, `yaml@2.9.1`, `qs@6.17.2`, `markdown-it@15.3.0`, `superjson@2.2.7`, `entities@8.1.0`, `fast-xml-parser@5.12.2` | |
| Validation, Crypto & IDs | `zod@4.6.7`, `valibot@1.6.0`, `tiny-invariant@1.3.3`, `nanoid@6.0.2`, `uuid@14.0.3`, `jsonwebtoken@9.0.3`, `safe-buffer` | |
| Utilities, Async & Time | `dayjs@1.11.23`, `date-fns@4.4.0`, `lodash-es@4.18.1`, `lru-cache@11.6.8`, `semver@7.8.6`, `p-limit@7.3.3`, `klona@2.0.6`, `clsx@2.1.1`, `mitt@3.0.1`, `ms@2.1.3`, `bytes@3.1.2`, `picomatch@4.0.7`, `ipaddr.js@1.9.1`, + 63 more | |

## Docs

[Changelog](CHANGELOG.md) · [npm Compatibility](docs/npm-compatibility.md) · [Roadmap](ROADMAP.md) · [AGENTS](AGENTS.md) · [Contributing](CONTRIBUTING.md) · [Components](COMPONENTS.md)
