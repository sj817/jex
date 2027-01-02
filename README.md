English | [简体中文](./README.zh-CN.md)

# Jex

`TypeScript / JavaScript → Zig 0.16.0 → Native Executable` · **`v0.9.0-beta.1`**

AOT native compiler powered by Oxc + Zig 0.16.0 — no V8, no bytecode VM, no JIT, no tracing GC

- **`822–960 KB`** `cold_boot` Windows binaries · **`0.002 ms`** Small boot (**`0.010 ms`** Fast) · **8/8** benchmarks faster than Node.js `v24.22.1` (**`2.61x–3360x`**) and Bun `1.5.0` (**`2.66x–698x`**)
- **`2.09 MB`** Linux static `musl` HTTP/1.1 Keep-Alive Pipelined reactor: **`482,637 req/s`** median (**`521,806 req/s`** peak, 1-core **`164,622 req/s`**) via `SO_REUSEPORT` 4-Worker
- Peak RSS up to **`70.3x`** lower than Node and **`6.5x`** lower than Bun (`date-fns@4.4.0`: `6.77 MB` vs `475.90 MB`, `superjson@2.2.7`: `7.66 MB` vs `48.56 MB`)
- **`142`** zero-mod verified npm packages (**`136`** pure `--no-builtin-compat`) — includes 4 Rust `napi-rs` `.node` addons, built-in `compat/` trimmed to **4** entries
- `jex run` cached hot launch, `rt-*.obj` + `fn-*.obj` shard cache (**`2.34x`** incremental), 137-symbol zero-V8 Node-API, `.ts:line:col` stacks, 4-slot polymorphic `PropIC`, `2 GiB` zero-box `TypedArray`

> [!WARNING]
> `v0.9.0-beta.1` is an active pre-release supporting **Windows x64**, **Linux x64/ARM64** (zero-dep static `musl` ELF), and **macOS ARM64**
> Default ARC reclaims cyclic graphs via adaptive 4-color Bacon-Rajan `CycleGc` — pass `--strict-acyclic` to reject cycles with exit code `2`

## Quick Start

Requirements: Node.js 22.18+ (24 recommended) and Zig 0.16.0 — or install via `scripts/install.sh` (POSIX) / `scripts/install.ps1` (Windows)

```bash
npm ci --ignore-scripts
node jex.ts run examples/fib.ts
node jex.ts build examples/fib.ts -o dist/fib.exe
```

| Command | Purpose |
| --- | --- |
| `node jex.ts run <entry.ts> [...args]` | Compile once, cache by dep fingerprint, run native binary |
| `node jex.ts build <file> [-o out]` | Compile entry and modules to native executable |
| `node jex.ts build <file> --target <spec>` | Cross-compile `windows-x64`, `linux-x64`, `linux-arm64`, `macos-arm64` |
| `node jex.ts build <file> --fast` | Build with `-O ReleaseFast` maximum speed |
| `node jex.ts build <file> --fn-shards` | Parallel C-ABI shard build hitting cached `rt-*.obj` and `fn-*.obj` |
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
| Syntax & flow | TS erasure, `let`/`const`/`var`/`using`, destructuring, spread, templates, `try`/`catch`/`finally`, native sanitized `.ts:line:col` stack traces |
| Build & modules | `jex run` dep-fingerprint cache, `rt-*.obj` + `fn-*.obj` parallel C-ABI shards (`2.34x` warm), ESM, `tsconfig` `paths`, 4-entry `compat/`, `--embed` VFS |
| Object & IC | 4-slot polymorphic `PropIC`, 2-way `CtorIC`, 4x `MegaIC`/`ShapeTable`, `setStrBorrowedIC` borrowed-key writes, 1024-slot `InstanceofIC` |
| Native & FFI | Zero-V8 137-symbol Node-API (`.node`) loader (PE import rewrite & Linux `-rdynamic`), `--include-c` + `"jex:ffi"` register-level C ABI |
| Threads & memory | On-demand `threadlocal` `node:worker_threads`, atomic `SharedBlock` `SharedArrayBuffer`, `2 GiB` zero-box `TypedArray`, `CycleGc`, SLUB |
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
| `node:worker_threads`, `node:module`, `jex:ffi` | ✅ | OS `std.Thread` + `threadlocal` + 137-symbol N-API |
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
| `ArrayBuffer`, `DataView`, 12 `TypedArray`, `Buffer`, `TextEncoder`/`TextDecoder`, `atob`/`btoa` | ✅ | `2 GiB` zero-box `TypedArray` direct access |
| `SharedArrayBuffer`, `Atomics` (12 hardware ops + `wait`/`notify`) | ✅ | Atomic `SharedBlock` + kernel `Futex` |
| `fetch`, `Headers`/`Request`/`Response`, `FormData`, `Blob`/`File`, `URL`/`URLPattern`, `WebSocket` | ✅ | |
| `Promise`, `queueMicrotask`, timers, `EventTarget`, `AbortController`, channels | ✅ | |
| `Intl`, `crypto.subtle`, `performance`, `structuredClone`, `globalThis`, `navigator` | ✅ | |
| `Error` (9 standard subclasses, `Error.prepareStackTrace` `CallSite`) | ✅ | Native sanitized `.ts:line:col` stack frames |
| `eval` / `new Function` | ❌ | Requires runtime compiler — no JS engine |
| Dynamic `require()` / `import()` | ❌ | Static AOT only — 137-symbol N-API `.node` supported |
| V8 C++ native addons | ❌ | Use N-API `.node` (`napi-rs` or legacy PE) or `"jex:ffi"` |
| `WeakRef` / `FinalizationRegistry` | ❌ | Requires tracing GC finalization |
| Decorators / param props / custom thenables | ❌ | Not yet implemented |
## Benchmarks

Environment: `Windows 11 x86_64 · P-Core (EcoQoS off, HIGH_PRIORITY_CLASS) · Node.js v24.22.1 · Bun 1.5.0 · Zig 0.16.0 · WSL2 Ubuntu`

### Compute & Cold Boot (`perf-bench`, P-Core)

| Benchmark | Node v24.22.1 | Bun 1.5.0 | Jex Fast | vs Node / Bun |
| --- | ---: | ---: | ---: | ---: |
| `cold_boot (noop)` | 33.6 ms | 6.98 ms | 0.010 ms (Small 0.002 ms) | 3360x / 698x |
| `char_scan (40M)` | 116.3 ms | 78.2 ms | 20.0 ms | 5.82x / 3.91x |
| `vec_sra (20M)` | 78.9 ms | 64.8 ms | 17.6 ms | 4.48x / 3.68x |
| `mandelbrot (400x400)` | 9.83 ms | 10.9 ms | 2.27 ms | 4.34x / 4.81x |
| `fib(38)` | 205.2 ms | 142.2 ms | 53.5 ms | 3.84x / 2.66x |
| `arr_ops (20M)` | 12.3 ms | 12.1 ms | 3.25 ms | 3.79x / 3.73x |
| `sum_loop (50M)` | 49.4 ms | 53.9 ms | 15.2 ms | 3.25x / 3.55x |
| `bitwise (30M)` | 89.5 ms | 152.1 ms | 34.3 ms | 2.61x / 4.43x |

### Zero-Mod OSS Ecosystem (`--no-builtin-compat --fast`, P-Core, 3-run median)

| Package | Compute (N / B / J) | Peak RSS (N / B / J) | Size | Notes |
| --- | ---: | ---: | ---: | --- |
| `@trpc/server@11.37.2` | 160.34 / 110.66 / 93.82 ms | 93.80 / 50.38 / 10.96 MB | 6.58 MB | 8.6x / 4.6x RSS |
| `serve-handler@6.1.8` | 224.27 / 189.01 / 157.29 ms | 92.84 / 52.40 / 12.84 MB | 6.22 MB | 7.2x / 4.1x RSS |
| `graphql@17.2.0` (1x) | 5.59 / 5.63 / 3.31 ms | 78.15 / 32.13 / 12.89 MB | 17.99 MB | 6.1x / 2.5x RSS |
| `graphql@17.2.0` (500x) | 142.55 / 144.26 / 1066.77 ms | 103.30 / 64.97 / 32.06 MB | 17.99 MB | 3.2x / 2.0x RSS |
| `terser@5.51.4` | 87.40 / 121.01 / 330.57 ms | 101.15 / 86.91 / 22.65 MB | 18.86 MB | 4.5x / 3.8x RSS |
| `highlight.js@11.13.0` | 49.09 / 53.20 / 163.19 ms | 100.27 / 56.05 / 33.01 MB | 12.83 MB | 3.0x / 1.7x RSS |
| `sucrase@3.35.1` | 35.54 / 40.81 / 199.85 ms | 84.97 / 57.61 / 30.64 MB | 10.37 MB | 2.8x / 1.9x RSS |
| `acorn@8.19.2` | 101.57 / 87.59 / 897.97 ms | 83.48 / 71.68 / 18.30 MB | 7.31 MB | 4.6x / 3.9x RSS |
| `markdown-it@15.3.0` | 350.68 / 387.75 / 3089.24 ms | 109.67 / 85.94 / 44.47 MB | 7.27 MB | 2.5x / 1.9x RSS |
| `date-fns@4.4.0` | 65.69 / 17.63 / 88.12 ms | 475.90 / 44.02 / 6.77 MB | 3.17 MB | 70.3x / 6.5x RSS |
| `valibot@1.6.0` | 5.86 / 6.07 / 17.81 ms | 76.37 / 28.73 / 5.70 MB | 2.73 MB | 13.4x / 5.0x RSS |
| `superjson@2.2.7` | 33.33 / 28.86 / 104.96 ms | 77.04 / 48.56 / 7.66 MB | 3.77 MB | 10.1x / 6.3x RSS |

### Cross-Target Artifacts & WSL2 Linux Static `musl` ELF

| Target / Workload | Binary Size | Latency / Rate | Peak RSS | Mode |
| --- | ---: | ---: | ---: | --- |
| `cold_boot` (`windows-x64`) | 822 KB | 0.002 ms compute | — | Small (Fast 960 KB) |
| `fib(38)` (`windows-x64`) | 823 KB | 53.5 ms compute | — | Fast (Small 88.3 ms) |
| `@trpc/server` (WSL2) | 4.93 MB | 126.63 ms / 3,159 req/s | 6.03 MB* | Static `musl` ELF |
| `serve-handler` (WSL2) | 4.67 MB | 150.86 ms / 3,314 req/s | 6.17 MB* | Static `musl` ELF (ext4) |
| `http_pico` 1-Worker (WSL2) | 2.09 MB | 210.55 ms / 189,981 req/s | 2.52 MB* | Pipelined 16x16 |
| `http_pico` 4-Worker (WSL2) | 2.09 MB | 82.88 ms / 482,637 req/s | — | `SO_REUSEPORT` · 521,806 peak |

*WSL2 standalone peak RSS measured via `/usr/bin/time -v`

## Verified npm Packages

142 zero-mod verified unique npm packages — 136 pure `--no-builtin-compat` and 4 built-in `compat/` entries

| Category | Direct Zero-Mod AOT (`--no-builtin-compat`, 136 pkgs) | Built-in `compat/` (4 total) |
| --- | --- | --- |
| Web & HTTP | `hono@4.13.28`, `polka@0.5.2`, `@trpc/server@11.37.2`, `serve-handler@6.1.8`, `@koa/router@13.1.1`, `cookie@2.0.2`, `mime-types@3.0.2`, `cors@2.8.6`, `escape-html@1.0.3`, `content-type@1.0.5`, `etag@1.8.1`, `negotiator@0.6.5`, `range-parser@1.2.1` | `express@4.21.2`/`5.3.0`, `koa@2.16.4`/`3.3.1`, `fastify@5.12.10`, `depd` |
| Native `napi-rs` (`.node`) | `oxc-parser`, `oxc-resolver`, `@napi-rs/magic-string`, `lightningcss` | |
| Compilers & Tooling | `graphql@17.2.0`, `highlight.js@11.13.0`, `sucrase@3.35.1`, `terser@5.51.4`, `acorn@8.19.2` | |
| CLI & Config | `commander@15.1.0`, `chalk@6.0.1`, `picocolors@1.1.1`, `kleur@4.1.5`, `minimist@1.2.8`, `ini@7.0.0`, `pathe@2.0.3`, `dotenv@18.0.10` | |
| Parsers & Rendering | `marked@18.4.5`, `yaml@2.9.1`, `qs@6.17.2`, `markdown-it@15.3.0`, `superjson@2.2.7`, `entities@8.1.0`, `fast-xml-parser@5.12.2` | |
| Validation, Crypto & IDs | `zod@4.6.7`, `valibot@1.6.0`, `tiny-invariant@1.3.3`, `nanoid@6.0.2`, `uuid@14.0.3`, `jsonwebtoken@9.0.3`, `safe-buffer` | |
| Utilities, Async & Time | `dayjs@1.11.23`, `date-fns@4.4.0`, `lodash-es@4.18.1`, `lru-cache@11.6.8`, `semver@7.8.6`, `p-limit@7.3.3`, `klona@2.0.6`, `clsx@2.1.1`, `mitt@3.0.1`, `ms@2.1.3`, `bytes@3.1.2`, `picomatch@4.0.7`, `ipaddr.js@1.9.1`, + 79 more | |

## Docs

[Changelog](CHANGELOG.md) · [npm Compatibility](docs/npm-compatibility.md) · [Roadmap](ROADMAP.md) · [AGENTS](AGENTS.md) · [Contributing](CONTRIBUTING.md) · [Components](COMPONENTS.md)