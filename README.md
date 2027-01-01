English | [简体中文](./README.zh-CN.md)

# Jex

`TypeScript / JavaScript → Zig 0.16.0 → Native Executable` · **`v0.5.0-beta.1`**

AOT native compiler powered by Oxc + Zig 0.16.0 — no V8, no bytecode VM, no JIT, no tracing GC

- **`281–657 KB`** `fib --fast` cross-target binaries · **`0.009 ms`** cold boot (Small `0.002 ms`) · **8/8** benchmarks faster than Node.js `v24.22.1` (**`2.58x–4122x`**) and Bun `1.5.0` (**`2.26x–761x`**)
- Zero-dep static `musl` ELF on Linux x64/ARM64 · **`4.97 MB`** RSS on `@trpc/server` (`6,183 req/s`) · **`6.08 MB`** RSS on `serve-handler` (`8,007 req/s`)
- Peak RSS up to **`71.5x`** lower than Node and **`7.7x`** lower than Bun (`date-fns@4.4.0`: `6.5 MB` vs `465.0 MB`, `superjson`: `6.3 MB` vs `48.4 MB`)
- 64-slot dense `PropShape`, SLUB `pool4..64`, env-less zero-capture closures, ES5 prototype `MethodIC`, AOT lookahead regex & parallel `regex_aot.obj`
- Upstream `Zig std.crypto.tls` + `Arm mbedTLS 3.6.3` verified HTTPS/TLS/HTTP2, keep-alive `fetch`, 4-color `CycleGc`, `--strict-acyclic`, and 4-platform CI

> [!WARNING]
> `v0.5.0-beta.1` is an active pre-release supporting **Windows x64**, **Linux x64/ARM64** (zero-dep static `musl` ELF), and **macOS ARM64**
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
| Object & dispatch | 64-slot dense `PropShape`, env-less zero-capture closures, ES5 prototype `MethodIC`, `class`, `#private` |
| Strings & regex | Zero-widening ASCII strings, AOT regex with lookahead assertions & parallel cached `regex_aot.obj` |
| Memory modes | 4-color Bacon-Rajan `CycleGc` + SLUB `pool4..64` / `fastDropInline` · `--strict-acyclic` · `--no-arc` |
| Native HTTP I/O | Win32 `WSAPoll` / POSIX `eventfd`, `Zig std.crypto.tls` + `Arm mbedTLS 3.6.3` HTTPS/HTTP2 & keep-alive `fetch` |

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
| `cold_boot (noop)` | 37.1 ms | 6.852 ms | 0.009 ms (Small 0.002 ms) | 4122x / 761x |
| `char_scan (40M)` | 116.0 ms | 80.1 ms | 21.7 ms | 5.35x / 3.69x |
| `vec_sra (20M)` | 79.5 ms | 73.4 ms | 17.6 ms | 4.52x / 4.17x |
| `mandelbrot (400x400)` | 9.750 ms | 9.371 ms | 2.236 ms | 4.36x / 4.19x |
| `arr_ops (20M)` | 12.3 ms | 12.1 ms | 3.238 ms | 3.80x / 3.74x |
| `sum_loop (50M)` | 49.3 ms | 56.4 ms | 15.1 ms | 3.26x / 3.74x |
| `fib(38)` | 204.1 ms | 141.3 ms | 62.5 ms | 3.27x / 2.26x |
| `bitwise (30M)` | 88.3 ms | 151.7 ms | 34.2 ms | 2.58x / 4.44x |

### Zero-Mod OSS Ecosystem (`--no-builtin-compat --fast`, P-Core)

| Package | Compute / Wall (N / B / J) | Peak RSS (N / B / J) | Size | Notes |
| --- | ---: | ---: | ---: | --- |
| `@trpc/server@11.37.2` | 155.38 / 106.58 / 86.97 ms (wall 120.6 ms) | 86.5 / 49.7 / 9.6 MB | 5.12 MB | 4,599 req/s KA |
| `serve-handler@6.1.8` | 228.13 / 200.35 / 175.79 ms (wall 203.5 ms) | 85.1 / 51.1 / 12.4 MB | 4.93 MB | 2,844 req/s KA |
| `graphql@17.2.0` (1x) | 175.6 / 77.9 / 54.6 ms wall | 67.6 / 31.1 / 10.8 MB | 10.97 MB | 2.97 ms compute |
| `graphql@17.2.0` (500x) | 126.55 / 120.91 / 915.38 ms | 92.7 / 66.3 / 13.7 MB | 10.97 MB | 6.8x / 4.9x RSS |
| `date-fns@4.4.0` | 818.0 / 112.2 / 102.8 ms wall | 465.0 / 44.2 / 6.5 MB | 2.28 MB | 71.5x / 6.8x RSS |
| `valibot@1.6.0` | 125.7 / 71.9 / 48.2 ms wall | 65.7 / 28.7 / 5.0 MB | 1.79 MB | 13.0x / 5.7x RSS |
| `superjson@2.2.7` | 173.7 / 111.3 / 136.0 ms wall | 66.1 / 48.4 / 6.3 MB | 2.81 MB | 10.6x / 7.7x RSS |
| `sucrase@3.35.1` | 189.7 / 133.7 / 219.6 ms wall | 74.2 / 57.7 / 11.7 MB | 5.97 MB | 6.4x / 4.9x RSS |
| `terser@5.51.4` | 233.3 / 176.6 / 364.4 ms wall | 89.7 / 86.4 / 15.1 MB | 11.80 MB | 6.0x / 5.7x RSS |
| `acorn@8.19.2` | 91.97 / 83.66 / 837.56 ms | 72.8 / 73.4 / 14.3 MB | 4.73 MB | 5.1x / 5.1x RSS |
| `highlight.js@11.13.0` | 238.5 / 181.1 / 215.2 ms wall | 89.9 / 56.8 / 28.8 MB | 10.85 MB | 3.1x / 2.0x RSS |
| `markdown-it@15.3.0` | 315.49 / 343.07 / 4,626.81 ms | 99.3 / 82.5 / 37.7 MB | 4.74 MB | 2.6x / 2.2x RSS |

### Cross-Target Artifacts & WSL2 Linux Static `musl` ELF

| Target / Workload | Binary Size | Latency / Rate | Peak RSS | Mode |
| --- | ---: | ---: | ---: | --- |
| `fib.ts` (`macos-arm64`) | 281 KB | — | — | Mach-O ARM64 |
| `fib.ts` (`linux-arm64`) | 370 KB | — | — | Static `musl` ELF |
| `fib.ts` (`linux-x64`) | 402 KB | — | — | Static `musl` ELF |
| `fib.ts` (`windows-x64`) | 657 KB | — | — | PE x64 (Small 561 KB) |
| `@trpc/server` (WSL2) | 4.71 MB | 64.69 ms / 6,183 req/s | 4.97 MB | Static `musl` ELF |
| `serve-handler` (WSL2) | 4.48 MB | 62.44 ms / 8,007 req/s | 6.08 MB | Static `musl` ELF |
| `sqlite+crypto+brotli` | 3.09 MB | 0.01 s wall | 3.8 MB | Static `musl` ELF |
| POSIX syscall probe | 1.22 MB | 0.00 s wall | 1.1 MB | Static `musl` ELF |

## Verified npm Packages

55 unique package names (57 verified package entries, 45 direct zero-mod AOT `--no-builtin-compat`)

| Category | Direct Zero-Mod AOT (`--no-builtin-compat`) | Built-in `compat/` Zero-Config |
| --- | --- | --- |
| Web & HTTP | `hono@4.13.28`, `polka@0.5.2`, `@trpc/server@11.37.2`, `serve-handler@6.1.8`, `@koa/router@13.1.1`, `cookie@2.0.2`, `mime-types@3.0.2`, `cors@2.8.6`, `escape-html@1.0.3`, `content-type@1.0.5`, `etag@1.8.1`, `negotiator@0.6.5`, `range-parser@1.2.1` | `express@4.21.2`, `express@5.3.0`, `fastify@5.12.10`, `koa@2.16.4`, `koa@3.3.1` |
| Compilers & Tooling | `graphql@17.2.0`, `highlight.js@11.13.0`, `sucrase@3.35.1`, `terser@5.51.4`, `acorn@8.19.2` | |
| CLI & Config | `picocolors@1.1.1`, `kleur@4.1.5`, `minimist@1.2.8`, `ini@7.0.0`, `pathe@2.0.3`, `dotenv@18.0.10` | `commander@15.1.0`, `chalk@6.0.1` |
| Parsers & Rendering | `yaml@2.9.1`, `qs@6.17.2`, `markdown-it@15.3.0`, `superjson@2.2.7`, `entities@8.1.0` | `marked@18.4.5`, `fast-xml-parser@5.12.2` |
| Validation, Crypto & IDs | `valibot@1.6.0`, `tiny-invariant@1.3.3`, `nanoid@6.0.2`, `uuid@14.0.3` | `zod@4.6.7`, `jsonwebtoken@9.0.3` |
| Utilities, Async & Time | `date-fns@4.4.0`, `lodash-es@4.18.1`, `lru-cache@11.6.8`, `semver@7.8.6`, `p-limit@7.3.3`, `klona@2.0.6`, `clsx@2.1.1`, `mitt@3.0.1`, `ms@2.1.3`, `bytes@3.1.2`, `picomatch@4.0.7`, `ipaddr.js@1.9.1` | `dayjs@1.11.23` |

## Docs

[Changelog](CHANGELOG.md) · [npm Compatibility](docs/npm-compatibility.md) · [Roadmap](ROADMAP.md) · [AGENTS](AGENTS.md) · [Contributing](CONTRIBUTING.md) · [Components](COMPONENTS.md)