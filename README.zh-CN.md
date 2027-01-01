[English](./README.md) | 简体中文

# Jex

`TypeScript / JavaScript → Zig 0.16.0 → Native Executable` · **`v0.5.0-beta.1`**

基于 Oxc + Zig 0.16.0 的 AOT 原生编译器 — 不含 V8、字节码解释器、JIT 与追踪式 GC

- **`281–657 KB`** `fib --fast` 四平台产物 · **`0.009 ms`** 计算冷启动（Small `0.002 ms`）· **8/8** 基准快过 Node.js `v24.22.1`（**`2.58x–4122x`**）与 Bun `1.5.0`（**`2.26x–761x`**）
- Linux x64/ARM64 零依赖静态 `musl` ELF · `@trpc/server` **`4.97 MB`** RSS（`6,183 req/s`）· `serve-handler` **`6.08 MB`** RSS（`8,007 req/s`）
- 峰值内存最高比 Node 低 **`71.5x`**、比 Bun 低 **`7.7x`**（`date-fns@4.4.0`：`6.5 MB` vs `465.0 MB`，`superjson`：`6.3 MB` vs `48.4 MB`）
- 64 槽稠密 `PropShape`、SLUB `pool4..64`、零捕获无环境闭包、ES5 原型 `MethodIC`、AOT 先行断言正则与并行 `regex_aot.obj`
- 上游官方 `Zig std.crypto.tls` + `Arm mbedTLS 3.6.3` 证书校验 HTTPS/TLS/HTTP2、Keep-Alive `fetch`、4 色 `CycleGc`、`--strict-acyclic` 与四平台 CI

> [!WARNING]
> 当前为 **`v0.5.0-beta.1`** 活跃迭代版本，支持 **Windows x64**、**Linux x64/ARM64**（零依赖静态 `musl` ELF）与 **macOS ARM64**
> 默认 ARC 通过 4 色 Bacon-Rajan `CycleGc` 回收引用环 — 传入 `--strict-acyclic` 可在成环时以退出码 `2` 显式拒绝

## 快速开始

环境要求：Node.js 22.18+（推荐 24）与 Zig 0.16.0

```bash
npm ci --ignore-scripts
node jex.ts build examples/fib.ts -o dist/fib.exe
./dist/fib.exe
```

| 命令 | 用途 |
| --- | --- |
| `node jex.ts build <file> [-o out]` | 编译入口及依赖模块为原生可执行文件 |
| `node jex.ts build <file> --target <spec>` | 交叉编译 `windows-x64`、`linux-x64`、`linux-arm64`、`macos-arm64` |
| `node jex.ts build <file> --fast` | 启用 `-O ReleaseFast` 最高性能档位 |
| `node jex.ts build <file> --strict-acyclic` | 禁用环回收并在成环时以退出码 `2` 报错 |
| `node jex.ts build <file> --no-arc` | 禁用引用计数的无 ARC 模式编译 |
| `node jex.ts build <file> --no-builtin-compat` | 禁用内置 `compat/` 兼容注册表 |
| `node jex.ts build <file> --memory-stats` | 启用退出时内存与容器零泄漏统计 |
| `node jex.ts check <file>` | 仅做前端语法与绑定检查 |
| `node jex.ts emit-zig <file> -o out.zig` | 导出生成的 Zig 源码与裁剪运行时 |
| `node jex.ts clean` | 清理 `.jex/cache` 生成器缓存 |
| `npm run check` | 运行类型检查、格式与全量回归测试 |

Linux 目标默认链接静态 `musl`，并通过 `zig cc` 自动交叉归档 C 依赖（SQLite、Brotli、Mbed-TLS、nghttp2）

退出码：`0` 正常 · `1` 未捕获异常或拒绝 · `2` 不支持操作或严格环检测 · `3` 内存计数不平衡

## 架构与语言特性

| 层级 | 设计 |
| --- | --- |
| 语法与控制流 | TS 擦除、`let`/`const`/`var`/`using`、解构、展开、模板字面量、`try`/`catch`/`finally` |
| 模块与初始化 | ESM、`tsconfig` `paths`、`node_modules`、静态 CJS/JSON、循环导入、SemVer `compat/`、`24 KB` 分块初始化 |
| 对象与派发 | 64 槽稠密 `PropShape`、零捕获无环境闭包、ES5 原型 `MethodIC`、`class`、`#private` |
| 字符串与正则 | 零 UTF-16 拓宽 ASCII 字符串、支持先行断言的 AOT 正则与并行缓存 `regex_aot.obj` |
| 内存模式 | 4 色 Bacon-Rajan `CycleGc` + SLUB `pool4..64` / `fastDropInline` · `--strict-acyclic` · `--no-arc` |
| 原生 HTTP I/O | Win32 `WSAPoll` / POSIX `eventfd`、`Zig std.crypto.tls` + `Arm mbedTLS 3.6.3` 全栈 HTTPS/HTTP2 与 Keep-Alive `fetch` |

## Node.js API 兼容

### 内置模块

| 模块 | 状态 | 备注 |
| --- | :---: | --- |
| `node:path` / `posix` / `win32` | ✅ | |
| `node:os`、`node:buffer`、`node:string_decoder` | ✅ | |
| `node:zlib`、`node:url`、`node:querystring`、`node:punycode` | ✅ | |
| `node:dns` / `promises`、`node:tls`、`node:https` | ✅ | |
| `node:readline`、`node:stream/promises`、`node:timers/promises` | ✅ | |
| `node:assert`、`node:util`、`node:console`、`node:constants` | ✅ | |
| `node:perf_hooks`、`node:diagnostics_channel`、`node:v8` | ✅ | |
| `node:events`、`node:dgram`、`node:timers`、`node:async_hooks` | ✅ | |
| `node:net`、`node:sqlite`、`node:tty`、`node:stream` / `web` | ✅ | |
| `node:http`、`node:http2`、`node:crypto`、`node:test` | ✅ | |
| `node:fs` / `promises`、`node:process`、`node:child_process` | ✅ | |
| `node:worker_threads`、`node:module` | ✅ | |
| `node:cluster` | ❌ | 多进程句柄共享与单进程 AOT 模型冲突 |
| `node:vm`、`node:repl` | ❌ | 依赖运行期动态执行 — 不嵌入 JS 引擎 |
| `node:inspector`、`node:trace_events` | ❌ | 依赖 V8 调试与追踪管线 |
| `node:domain` | ❌ | Node.js 已废弃 — 请改用 `node:async_hooks` |
| `node:wasi` | ❌ | 依赖 WebAssembly 运行时 |

### 全局与 Web API

| API | 状态 | 备注 |
| --- | :---: | --- |
| `Object`、`Array`、`String`、`Number`、`Math`、`BigInt`、`Symbol`、`Date`、`JSON`、`RegExp` | ✅ | |
| `Map`、`Set`、`WeakMap`、`WeakSet`、`Proxy`、`Reflect`、`Iterator`、`DisposableStack` | ✅ | |
| `ArrayBuffer`、`DataView`、12 种 `TypedArray`、`Buffer`、`TextEncoder`/`TextDecoder`、`atob`/`btoa` | ✅ | |
| `fetch`、`Headers`/`Request`/`Response`、`FormData`、`Blob`/`File`、`URL`/`URLPattern`、`WebSocket` | ✅ | |
| `Promise`、`queueMicrotask`、定时器、`EventTarget`、`AbortController`、通信通道 | ✅ | |
| `Intl`、`crypto.subtle`、`performance`、`structuredClone`、`globalThis`、`navigator` | ✅ | |
| `Error`（9 种标准子类、`Error.prepareStackTrace` `CallSite`） | ✅ | |
| `eval` / `new Function` | ❌ | 依赖运行期编译 — 不嵌入 JS 引擎 |
| 动态 `require()` / `import()` | ❌ | 仅静态 AOT — 支持 N-API `.node` |
| V8 C++ 原生插件 | ❌ | 请使用 N-API `.node`（支持 `process.dlopen`） |
| `SharedArrayBuffer` / `Atomics` | ❌ | 当前为单线程运行时 |
| `WeakRef` / `FinalizationRegistry` | ❌ | 依赖追踪式 GC 终结语义 |
| 装饰器 / 参数属性 / 自定义 thenable | ❌ | 暂未实现对应语法或协议 |

## 实测基准

实测环境：`Windows 11 Pro · Intel Core i9-14900KF P-Core · Node.js v24.22.1 · Bun 1.5.0 · Zig 0.16.0`

### 计算与冷启动基准（`node scripts/perf-bench.ts --bun --no-cache`）

| Benchmark | Node v24.22.1 | Bun 1.5.0 | Jex Fast | vs Node / Bun |
| --- | ---: | ---: | ---: | ---: |
| `cold_boot (noop)` | 37.1 ms | 6.852 ms | 0.009 ms（Small 0.002 ms） | 4122x / 761x |
| `char_scan (40M)` | 116.0 ms | 80.1 ms | 21.7 ms | 5.35x / 3.69x |
| `vec_sra (20M)` | 79.5 ms | 73.4 ms | 17.6 ms | 4.52x / 4.17x |
| `mandelbrot (400x400)` | 9.750 ms | 9.371 ms | 2.236 ms | 4.36x / 4.19x |
| `arr_ops (20M)` | 12.3 ms | 12.1 ms | 3.238 ms | 3.80x / 3.74x |
| `sum_loop (50M)` | 49.3 ms | 56.4 ms | 15.1 ms | 3.26x / 3.74x |
| `fib(38)` | 204.1 ms | 141.3 ms | 62.5 ms | 3.27x / 2.26x |
| `bitwise (30M)` | 88.3 ms | 151.7 ms | 34.2 ms | 2.58x / 4.44x |

### 零修改开源生态基准（`--no-builtin-compat --fast`，P-Core）

| Package | 计算 / 总耗时 (N / B / J) | Peak RSS (N / B / J) | Size | 备注 |
| --- | ---: | ---: | ---: | --- |
| `@trpc/server@11.37.2` | 155.38 / 106.58 / 86.97 ms（wall 120.6 ms） | 86.5 / 49.7 / 9.6 MB | 5.12 MB | 4,599 req/s KA |
| `serve-handler@6.1.8` | 228.13 / 200.35 / 175.79 ms（wall 203.5 ms） | 85.1 / 51.1 / 12.4 MB | 4.93 MB | 2,844 req/s KA |
| `graphql@17.2.0` (1x) | 175.6 / 77.9 / 54.6 ms wall | 67.6 / 31.1 / 10.8 MB | 10.97 MB | 2.97 ms 计算 |
| `graphql@17.2.0` (500x) | 126.55 / 120.91 / 915.38 ms | 92.7 / 66.3 / 13.7 MB | 10.97 MB | 6.8x / 4.9x RSS |
| `date-fns@4.4.0` | 818.0 / 112.2 / 102.8 ms wall | 465.0 / 44.2 / 6.5 MB | 2.28 MB | 71.5x / 6.8x RSS |
| `valibot@1.6.0` | 125.7 / 71.9 / 48.2 ms wall | 65.7 / 28.7 / 5.0 MB | 1.79 MB | 13.0x / 5.7x RSS |
| `superjson@2.2.7` | 173.7 / 111.3 / 136.0 ms wall | 66.1 / 48.4 / 6.3 MB | 2.81 MB | 10.6x / 7.7x RSS |
| `sucrase@3.35.1` | 189.7 / 133.7 / 219.6 ms wall | 74.2 / 57.7 / 11.7 MB | 5.97 MB | 6.4x / 4.9x RSS |
| `terser@5.51.4` | 233.3 / 176.6 / 364.4 ms wall | 89.7 / 86.4 / 15.1 MB | 11.80 MB | 6.0x / 5.7x RSS |
| `acorn@8.19.2` | 91.97 / 83.66 / 837.56 ms | 72.8 / 73.4 / 14.3 MB | 4.73 MB | 5.1x / 5.1x RSS |
| `highlight.js@11.13.0` | 238.5 / 181.1 / 215.2 ms wall | 89.9 / 56.8 / 28.8 MB | 10.85 MB | 3.1x / 2.0x RSS |
| `markdown-it@15.3.0` | 315.49 / 343.07 / 4,626.81 ms | 99.3 / 82.5 / 37.7 MB | 4.74 MB | 2.6x / 2.2x RSS |

### 跨平台产物与 WSL2 Linux 静态 `musl` 实测

| 目标 / 负载 | 产物体积 | 耗时 / 吞吐 | Peak RSS | 模式 |
| --- | ---: | ---: | ---: | --- |
| `fib.ts` (`macos-arm64`) | 281 KB | — | — | Mach-O ARM64 |
| `fib.ts` (`linux-arm64`) | 370 KB | — | — | 静态 `musl` ELF |
| `fib.ts` (`linux-x64`) | 402 KB | — | — | 静态 `musl` ELF |
| `fib.ts` (`windows-x64`) | 657 KB | — | — | PE x64（Small 561 KB） |
| `@trpc/server` (WSL2) | 4.71 MB | 64.69 ms / 6,183 req/s | 4.97 MB | 静态 `musl` ELF |
| `serve-handler` (WSL2) | 4.48 MB | 62.44 ms / 8,007 req/s | 6.08 MB | 静态 `musl` ELF |
| `sqlite+crypto+brotli` | 3.09 MB | 0.01 s wall | 3.8 MB | 静态 `musl` ELF |
| POSIX 系统调用探针 | 1.22 MB | 0.00 s wall | 1.1 MB | 静态 `musl` ELF |

## 已通过 `jex build` 验证的 npm 包

共 55 个唯一包（57 个已验证版本，其中 45 个零修改原生直编 `--no-builtin-compat`）

| 分类 | 零修改直编 (`--no-builtin-compat`) | 内置 `compat/` 零配置 |
| --- | --- | --- |
| Web & HTTP | `hono@4.13.28`、`polka@0.5.2`、`@trpc/server@11.37.2`、`serve-handler@6.1.8`、`@koa/router@13.1.1`、`cookie@2.0.2`、`mime-types@3.0.2`、`cors@2.8.6`、`escape-html@1.0.3`、`content-type@1.0.5`、`etag@1.8.1`、`negotiator@0.6.5`、`range-parser@1.2.1` | `express@4.21.2`、`express@5.3.0`、`fastify@5.12.10`、`koa@2.16.4`、`koa@3.3.1` |
| 编译器与工具链 | `graphql@17.2.0`、`highlight.js@11.13.0`、`sucrase@3.35.1`、`terser@5.51.4`、`acorn@8.19.2` | |
| CLI & Config | `picocolors@1.1.1`、`kleur@4.1.5`、`minimist@1.2.8`、`ini@7.0.0`、`pathe@2.0.3`、`dotenv@18.0.10` | `commander@15.1.0`、`chalk@6.0.1` |
| Parsers & Rendering | `yaml@2.9.1`、`qs@6.17.2`、`markdown-it@15.3.0`、`superjson@2.2.7`、`entities@8.1.0` | `marked@18.4.5`、`fast-xml-parser@5.12.2` |
| Validation, Crypto & IDs | `valibot@1.6.0`、`tiny-invariant@1.3.3`、`nanoid@6.0.2`、`uuid@14.0.3` | `zod@4.6.7`、`jsonwebtoken@9.0.3` |
| Utilities, Async & Time | `date-fns@4.4.0`、`lodash-es@4.18.1`、`lru-cache@11.6.8`、`semver@7.8.6`、`p-limit@7.3.3`、`klona@2.0.6`、`clsx@2.1.1`、`mitt@3.0.1`、`ms@2.1.3`、`bytes@3.1.2`、`picomatch@4.0.7`、`ipaddr.js@1.9.1` | `dayjs@1.11.23` |

## 文档

[变更日志](CHANGELOG.md) · [npm 兼容性与基准](docs/npm-compatibility.md) · [路线图](ROADMAP.md) · [开发规范](AGENTS.md) · [贡献指南](CONTRIBUTING.md) · [组件清单](COMPONENTS.md)