English | [简体中文](./README.zh-CN.md)

# Jex

`TypeScript / JavaScript → Zig 0.16.0 → Native Executable` · **`v0.7.0-beta.1`**

AOT native compiler powered by Oxc + Zig 0.16.0 — no V8, no bytecode VM, no JIT, no tracing GC

- **`702–840 KB`** `cold_boot` Windows binaries · **`0.005 ms`** Small boot (**`0.018 ms`** Fast) · **8/8** benchmarks faster than Node.js `v24.22.1` (**`2.61x–4879x`**) and Bun `1.5.0` (**`2.54x–1140x`**)
- **`2.09 MB`** Linux static `musl` HTTP/1.1 Keep-Alive Pipelined reactor: **`482,637 req/s`** median (**`521,806 req/s`** peak, 1-core **`164,622 req/s`**) via `SO_REUSEPORT` 4-Worker
- Peak RSS up to **`69.3x`** lower than Node and **`7.4x`** lower than Bun (`date-fns@4.4.0`: `6.70 MB` vs `464.21 MB`, `superjson@2.2.7`: `6.66 MB` vs `49.02 MB`)
- **`106`** zero-mod verified npm packages (`108` version entries, **`100`** pure `--no-builtin-compat`) — 96-module **`zod@4.6.7`** compiles natively, built-in `compat/` trimmed to **5** entries
- `.rodata` `--embed` VFS, register-level `--include-c` + `"jex:ffi"`, `SharedArrayBuffer` + 12 `Atomics.*` + kernel `Futex`, AVX2/NEON SIMD, `HttpObjPool` zero-alloc HTTP & bit-63 `HAS_REF_BIT`

> [!WARNING]
> `v0.7.0-beta.1` is an active pre-release supporting **Windows x64**, **Linux x64/ARM64** (zero-dep static `musl` ELF), and **macOS ARM64**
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
| Modules & VFS | ESM, `tsconfig` `paths`, `node_modules`, static CJS/JSON, 5-entry `compat/`, `--embed` `.rodata` zero-copy VFS, persistent frontend cache |
| Object & FFI | `ScopedArena.makeObjValsCached`, 64-slot `PropShape`, 1024-slot `InstanceofIC`, `--include-c` + `"jex:ffi"` zero-overhead C ABI (562 KB static ELF) |
| Strings & SIMD | 256-bit AVX2 / 128-bit NEON adaptive SIMD, 4096-slot short-slice interning, 64 KB zero-copy slices, sharded parallel AOT regex `.obj` cache |
| Memory & sync | `HAS_REF_BIT` bit-63 O(1) cycle reject, 4-color `CycleGc`, SLUB `pool4..64`, `SharedArrayBuffer` + 12 `Atomics.*` + kernel `Futex` |
| Native HTTP I/O | Zero-alloc HTTP/1.1 reactor (`HttpObjPool` shell reuse, borrowed `read_buf` slices, cached `Date:`), Linux `SO_REUSEPORT`, `mbedTLS 3.6.3` |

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
| `node:worker_threads`, `node:module`, `jex:ffi` | ✅ | Register-level `--include-c` FFI |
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
| `SharedArrayBuffer`, `Atomics` (12 hardware ops + `wait`/`notify`) | ✅ | Kernel `Futex` synchronization |
| `fetch`, `Headers`/`Request`/`Response`, `FormData`, `Blob`/`File`, `URL`/`URLPattern`, `WebSocket` | ✅ | |
| `Promise`, `queueMicrotask`, timers, `EventTarget`, `AbortController`, channels | ✅ | |
| `Intl`, `crypto.subtle`, `performance`, `structuredClone`, `globalThis`, `navigator` | ✅ | |
| `Error` (9 standard subclasses, `Error.prepareStackTrace` `CallSite`) | ✅ | |
| `eval` / `new Function` | ❌ | Requires runtime compiler — no JS engine |
| Dynamic `require()` / `import()` | ❌ | Static AOT only — N-API `.node` supported |
| V8 C++ native addons | ❌ | Use N-API `.node` or `"jex:ffi"` |
| `WeakRef` / `FinalizationRegistry` | ❌ | Requires tracing GC finalization |
| Decorators / param props / custom thenables | ❌ | Not yet implemented |

## Benchmarks

Environment: `Windows 11 x86_64 · P-Core (EcoQoS off, HIGH_PRIORITY_CLASS) · Node.js v24.22.1 · Bun 1.5.0 · Zig 0.16.0 · WSL2 Ubuntu`

### Compute & Cold Boot (`perf-bench`, P-Core)

| Benchmark | Node v24.22.1 | Bun 1.5.0 | Jex Fast | vs Node / Bun |
| --- | ---: | ---: | ---: | ---: |
| `cold_boot (noop)` | 87.8 ms | 20.5 ms | 0.018 ms (Small 0.005 ms) | 4879x / 1140x |
| `mandelbrot (400x400)` | 21.1 ms | 21.4 ms | 2.435 ms | 8.65x / 8.79x |
| `char_scan (40M)` | 129.0 ms | 87.6 ms | 21.6 ms | 5.97x / 4.05x |
| `vec_sra (20M)` | 97.4 ms | 139.5 ms | 18.9 ms | 5.15x / 7.38x |
| `arr_ops (20M)` | 14.9 ms | 14.8 ms | 3.626 ms | 4.11x / 4.08x |
| `fib(38)` | 236.5 ms | 162.8 ms | 64.1 ms | 3.69x / 2.54x |
| `sum_loop (50M)` | 67.5 ms | 69.0 ms | 21.7 ms (Small 15.9 ms) | 3.10x / 3.17x |
| `bitwise (30M)` | 92.4 ms | 158.0 ms | 35.5 ms | 2.61x / 4.45x |

### Zero-Mod OSS Ecosystem (`--no-builtin-compat --fast`, P-Core, 3-run median)

| Package | Compute (N / B / J) | Peak RSS (N / B / J) | Size | Notes |
| --- | ---: | ---: | ---: | --- |
| `@trpc/server@11.37.2` | 251.64 / 188.00 / 142.83 ms | 86.01 / 50.59 / 10.20 MB | 5.39 MB | 2,801 req/s KA |
| `serve-handler@6.1.8` | 410.24 / 379.42 / 321.33 ms | 84.88 / 52.12 / 12.74 MB | 5.15 MB | 1,556 req/s KA |
| `graphql@17.2.0` (1x) | 11.71 / 12.59 / 7.03 ms | 66.96 / 36.95 / 10.91 MB | 11.07 MB | 47.7 ms wall |
| `graphql@17.2.0` (500x) | 285.72 / 311.81 / 1247.23 ms | 92.47 / 65.83 / 24.91 MB | 11.07 MB | 3.7x / 2.6x RSS |
| `date-fns@4.4.0` | 117.75 / 29.37 / 108.94 ms | 464.21 / 47.67 / 6.70 MB | 2.62 MB | 69.3x / 7.1x RSS |
| `valibot@1.6.0` | 12.57 / 10.81 / 22.65 ms | 65.54 / 29.00 / 5.16 MB | 2.17 MB | 12.7x / 5.6x RSS |
| `superjson@2.2.7` | 58.91 / 58.33 / 129.26 ms | 66.48 / 49.02 / 6.66 MB | 3.08 MB | 10.0x / 7.4x RSS |
| `sucrase@3.35.1` | 62.37 / 70.40 / 244.58 ms | 73.66 / 57.75 / 28.96 MB | 6.19 MB | 2.5x / 2.0x RSS |
| `terser@5.51.4` | 150.02 / 278.12 / 486.74 ms | 90.14 / 82.94 / 15.07 MB | 11.92 MB | 6.0x / 5.5x RSS |
| `acorn@8.19.2` | 159.58 / 155.10 / 1168.29 ms | 72.65 / 74.31 / 16.12 MB | 5.17 MB | 4.5x / 4.6x RSS |
| `highlight.js@11.13.0` | 85.64 / 94.33 / 216.99 ms | 89.77 / 56.75 / 36.69 MB | 11.03 MB | 2.4x / 1.5x RSS |
| `markdown-it@15.3.0` | 687.94 / 810.89 / 4564.13 ms | 101.39 / 81.89 / 42.24 MB | 5.21 MB | 2.4x / 1.9x RSS |

### Cross-Target Artifacts & WSL2 Linux Static `musl` ELF

| Target / Workload | Binary Size | Latency / Rate | Peak RSS | Mode |
| --- | ---: | ---: | ---: | --- |
| `cold_boot` (`windows-x64`) | 702 KB | 0.005 ms compute | — | Small (Fast 840 KB) |
| `fib.ts` (`windows-x64`) | 703 KB | 92.5 ms compute | — | Small (Fast 841 KB) |
| `@trpc/server` (WSL2) | 4.93 MB | 126.63 ms / 3,159 req/s | 6.03 MB* | Static `musl` ELF |
| `serve-handler` (WSL2) | 4.67 MB | 150.86 ms / 3,314 req/s | 6.17 MB* | Static `musl` ELF (ext4) |
| `http_pico` 1-Worker (WSL2) | 2.09 MB | 210.55 ms / 189,981 req/s | 2.52 MB* | Pipelined 16x16 |
| `http_pico` 4-Worker (WSL2) | 2.09 MB | 82.88 ms / 482,637 req/s | — | `SO_REUSEPORT` · 521,806 peak |

*WSL2 standalone peak RSS measured via `/usr/bin/time -v`

## Verified npm Packages

106 zero-mod verified npm packages (108 version entries) — 100 pure `--no-builtin-compat` and 5 built-in `compat/` entries

| Category | Direct Zero-Mod AOT (`--no-builtin-compat`, 100 pkgs) | Built-in `compat/` (5 total) |
| --- | --- | --- |
| Web & HTTP | `hono@4.13.28`, `polka@0.5.2`, `@trpc/server@11.37.2`, `serve-handler@6.1.8`, `@koa/router@13.1.1`, `cookie@2.0.2`, `mime-types@3.0.2`, `cors@2.8.6`, `escape-html@1.0.3`, `content-type@1.0.5`, `etag@1.8.1`, `negotiator@0.6.5`, `range-parser@1.2.1` | `express@4.21.2`/`5.3.0`, `fastify@5.12.10`, `koa@2.16.4`/`3.3.1` |
| Compilers & Tooling | `graphql@17.2.0`, `highlight.js@11.13.0`, `sucrase@3.35.1`, `terser@5.51.4`, `acorn@8.19.2` | |
| CLI & Config | `commander@15.1.0`, `chalk@6.0.1`, `picocolors@1.1.1`, `kleur@4.1.5`, `minimist@1.2.8`, `ini@7.0.0`, `pathe@2.0.3`, `dotenv@18.0.10` | |
| Parsers & Rendering | `marked@18.4.5`, `yaml@2.9.1`, `qs@6.17.2`, `markdown-it@15.3.0`, `superjson@2.2.7`, `entities@8.1.0` | `fast-xml-parser@5.12.2` |
| Validation, Crypto & IDs | `zod@4.6.7`, `valibot@1.6.0`, `tiny-invariant@1.3.3`, `nanoid@6.0.2`, `uuid@14.0.3` | `jsonwebtoken@9.0.3` |
| Utilities, Async & Time | `dayjs@1.11.23`, `date-fns@4.4.0`, `lodash-es@4.18.1`, `lru-cache@11.6.8`, `semver@7.8.6`, `p-limit@7.3.3`, `klona@2.0.6`, `clsx@2.1.1`, `mitt@3.0.1`, `ms@2.1.3`, `bytes@3.1.2`, `picomatch@4.0.7`, `ipaddr.js@1.9.1`, + 49 more | |

## Docs

[Changelog](CHANGELOG.md) · [npm Compatibility](docs/npm-compatibility.md) · [Roadmap](ROADMAP.md) · [AGENTS](AGENTS.md) · [Contributing](CONTRIBUTING.md) · [Components](COMPONENTS.md)
