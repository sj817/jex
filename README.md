English | [简体中文](./README.zh-CN.md)

# Jex

`TypeScript / JavaScript → Zig 0.16.0 → Native Executable` · **`v0.4.0-beta.1`**

AOT native compiler powered by Oxc + Zig 0.16.0 — no V8, no bytecode VM, no JIT, no tracing GC

- **`281–657 KB`** `fib --fast` cross-target binaries · **`0.010 ms`** cold boot (Small `0.002 ms`) · **8/8** benchmarks faster than Node.js `v24.22.1` (**`2.58x–3770x`**) and Bun `1.5.0` (**`1.31x–927x`**)
- Zero-dep static `musl` ELF on Linux x64/ARM64 · **`5.1 MB`** RSS on `@trpc/server` (`5,902 req/s`) · **`6.3 MB`** RSS on `serve-handler` (`7,257 req/s`)
- Peak RSS up to **`87.8x`** lower than Node and **`7.9x`** lower than Bun (`date-fns@4.4.0`: `5.5 MB` vs `478.3 MB` / `42.8 MB`)
- Dense ES5 prototype shapes (`ProtoSlackIC`), 2048-slot `MegaIC`, SLUB `fastDropInline`, zero-widening ASCII & AOT `sticky`/`global` regex
- 4-color Bacon-Rajan `CycleGc` (`96B` `Collection`), **`--strict-acyclic`** (exit `2` + path diagnostic), `24 KB` chunked init, and `--no-arc`

> [!WARNING]
> `v0.4.0-beta.1` is an active pre-release supporting **Windows x64**, **Linux x64/ARM64** (zero-dep static `musl` ELF), and **macOS ARM64**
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

Linux targets default to static `musl` and cross-archive C dependencies (SQLite, Brotli, Mbed-TLS, nghttp2) via `zig cc`

Exit codes: `0` ok · `1` uncaught error or rejection · `2` unsupported op or strict cycle · `3` memory mismatch

## Architecture & Language

| Layer | Design |
| --- | --- |
| Syntax & flow | TS erasure, `let`/`const`/`var`/`using`, destructuring, spread, templates, `try`/`catch`/`finally` |
| Modules & init | ESM, `tsconfig` `paths`, `node_modules`, static CJS/JSON, cycles, SemVer `compat/`, `24 KB` chunked init |
| Object & dispatch | Dense ES5 prototype shapes (`ProtoSlackIC`), 2048-slot `MegaIC`, `class`, `#private`, `static {}` |
| Strings & regex | Zero-UTF-16-widening ASCII strings, AOT regex with `sticky`/`global` flags |
| Memory modes | 4-color Bacon-Rajan `CycleGc` + SLUB `fastDropInline` · `--strict-acyclic` · `--no-arc` |
| Native HTTP I/O | Win32 `WSAPoll` / POSIX `eventfd` + `TCP_NODELAY`, on-demand static SQLite/Brotli/TLS/nghttp2 |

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

Environment: `Windows 11 Pro · Intel Core i9-14900KF P-Core · Node.js v24.22.1 · Bun 1.5.0 · Zig 0.16.0`

### Compute & Cold Boot (`node scripts/perf-bench.ts --bun --no-cache`)

| Benchmark | Node v24.22.1 | Bun 1.5.0 | Jex Fast | vs Node / Bun |
| --- | ---: | ---: | ---: | ---: |
| `cold_boot (noop)` | 37.7 ms | 9.272 ms | 0.010 ms (Small 0.002 ms) | 3770x / 927x |
| `char_scan (40M)` | 117.8 ms | 79.8 ms | 19.5 ms | 6.04x / 4.09x |
| `vec_sra (20M)` | 80.9 ms | 66.8 ms | 17.9 ms | 4.52x / 3.73x |
| `mandelbrot (400x400)` | 9.006 ms | 10.3 ms | 2.270 ms | 3.97x / 4.54x |
| `arr_ops (20M)` | 12.3 ms | 14.0 ms | 3.236 ms | 3.80x / 4.33x |
| `sum_loop (50M)` | 49.6 ms | 55.5 ms | 15.3 ms | 3.24x / 3.63x |
| `fib(38)` | 205.3 ms | 142.9 ms | 62.9 ms | 3.26x / 2.27x |
| `bitwise (30M)` | 88.1 ms | 44.8 ms | 34.2 ms | 2.58x / 1.31x |

### Zero-Mod OSS Ecosystem (`--no-builtin-compat --fast`, P-Core)

| Package | Compute / Wall (N / B / J) | Peak RSS (N / B / J) | Size | Notes |
| --- | ---: | ---: | ---: | --- |
| `@trpc/server@11.37.2` | 158.5 / 106.8 / 85.8 ms (wall 151.3 ms) | 94.7 / 49.7 / 9.6 MB | 5.04 MB | 4,663 req/s KA |
| `serve-handler@6.1.8` | 231.1 / 199.1 / 169.3 ms (wall 202.0 ms) | 93.4 / 51.0 / 13.1 MB | 4.80 MB | 2,953 req/s KA |
| `graphql@17.2.0` (1x) | 197.2 / 81.9 / 54.6 ms wall | 79.1 / 31.2 / 10.8 MB | 10.90 MB | 2.97 ms compute |
| `graphql@17.2.0` (500x) | 119.4 / 128.6 / 983.4 ms | 104.0 / 67.6 / 16.7 MB | 10.90 MB | 6.2x / 4.0x RSS |
| `date-fns@4.4.0` | 854.2 / 118.5 / 98.6 ms wall | 478.3 / 42.8 / 5.5 MB | 2.15 MB | 87.8x / 7.9x RSS |
| `valibot@1.6.0` | 135.7 / 79.0 / 29.2 ms wall | 77.2 / 28.9 / 5.0 MB | 1.72 MB | 15.5x / 5.8x RSS |
| `superjson@2.2.7` | 179.1 / 108.8 / 119.6 ms wall | 77.9 / 48.6 / 7.1 MB | 2.73 MB | 10.9x / 6.8x RSS |
| `sucrase@3.35.1` | 188.5 / 135.8 / 236.3 ms wall | 85.4 / 58.6 / 9.8 MB | 5.81 MB | 8.7x / 6.0x RSS |
| `terser@5.51.4` | 246.6 / 177.5 / 390.1 ms wall | 101.1 / 84.0 / 14.4 MB | 11.62 MB | 7.0x / 5.8x RSS |
| `acorn@8.19.2` | 234.5 / 177.9 / 1,302 ms wall | 84.1 / 71.1 / 18.6 MB | 4.53 MB | 4.5x / 3.8x RSS |
| `highlight.js@11.13.0` | 226.1 / 187.1 / 253.6 ms wall | 101.5 / 55.8 / 34.1 MB | 9.06 MB | 3.0x / 1.6x RSS |
| `markdown-it@15.3.0` | 327.4 / 338.4 / 5,440 ms | 110.5 / 82.7 / 27.9 MB | 4.53 MB | 4.0x / 3.0x RSS |

### Cross-Target Artifacts & WSL2 Linux Static `musl` ELF

| Target / Workload | Binary Size | Latency / Rate | Peak RSS | Mode |
| --- | ---: | ---: | ---: | --- |
| `fib.ts` (`macos-arm64`) | 281 KB | — | — | Mach-O ARM64 |
| `fib.ts` (`linux-arm64`) | 370 KB | — | — | Static `musl` ELF |
| `fib.ts` (`linux-x64`) | 402 KB | — | — | Static `musl` ELF |
| `fib.ts` (`windows-x64`) | 657 KB | — | — | Native PE x64 |
| `@trpc/server` (WSL2) | 4.63 MB | 67.8 ms / 5,902 req/s | 5.1 MB | Static `musl` ELF |
| `serve-handler` (WSL2) | 4.36 MB | 68.9 ms / 7,257 req/s | 6.3 MB | Static `musl` ELF |
| `sqlite+crypto+brotli` | 3.09 MB | 0.01 s wall | 3.8 MB | Static `musl` ELF |
| POSIX syscall probe | 1.22 MB | 0.00 s wall | 1.1 MB | Static `musl` ELF |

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