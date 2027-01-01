[English](./README.md) | 简体中文

# Jex

`TypeScript / JavaScript → Zig 0.16.0 → Native Executable` · **`v0.4.0-beta.1`**

基于 Oxc + Zig 0.16.0 的 AOT 原生编译器 — 不含 V8、字节码解释器、JIT 与追踪式 GC

- **`281–657 KB`** `fib --fast` 四平台产物 · **`0.010 ms`** 计算冷启动（Small `0.002 ms`）· **8/8** 基准快过 Node.js `v24.22.1`（**`2.58x–3770x`**）与 Bun `1.5.0`（**`1.31x–927x`**）
- Linux x64/ARM64 零依赖静态 `musl` ELF · `@trpc/server` **`5.1 MB`** RSS（`5,902 req/s`）· `serve-handler` **`6.3 MB`** RSS（`7,257 req/s`）
- 峰值内存最高比 Node 低 **`87.8x`**、比 Bun 低 **`7.9x`**（`date-fns@4.4.0`：`5.5 MB` vs `478.3 MB` / `42.8 MB`）
- 稠密 ES5 原型形状（`ProtoSlackIC`）、2048 槽 `MegaIC`、SLUB `fastDropInline`、零 UTF-16 拓宽 ASCII 与 `sticky`/`global` AOT 正则
- 4 色 Bacon-Rajan `CycleGc`（`96B` `Collection`）、**`--strict-acyclic`**（退出码 `2` + 环路径诊断）、`24 KB` 分块初始化与 `--no-arc`

> [!WARNING]
> 当前为 **`v0.4.0-beta.1`** 活跃迭代版本，支持 **Windows x64**、**Linux x64/ARM64**（零依赖静态 `musl` ELF）与 **macOS ARM64**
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
| 对象与派发 | 稠密 ES5 原型形状（`ProtoSlackIC`）、2048 槽 `MegaIC`、`class`、`#private`、`static {}` |
| 字符串与正则 | 零 UTF-16 拓宽 ASCII 字符串、支持 `sticky`/`global` 标志的 AOT 正则 |
| 内存模式 | 4 色 Bacon-Rajan `CycleGc` + SLUB `fastDropInline` · `--strict-acyclic` · `--no-arc` |
| 原生 HTTP I/O | Win32 `WSAPoll` / POSIX `eventfd` + `TCP_NODELAY`，按需静态链接 SQLite/Brotli/TLS/nghttp2 |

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
| `cold_boot (noop)` | 37.7 ms | 9.272 ms | 0.010 ms（Small 0.002 ms） | 3770x / 927x |
| `char_scan (40M)` | 117.8 ms | 79.8 ms | 19.5 ms | 6.04x / 4.09x |
| `vec_sra (20M)` | 80.9 ms | 66.8 ms | 17.9 ms | 4.52x / 3.73x |
| `mandelbrot (400x400)` | 9.006 ms | 10.3 ms | 2.270 ms | 3.97x / 4.54x |
| `arr_ops (20M)` | 12.3 ms | 14.0 ms | 3.236 ms | 3.80x / 4.33x |
| `sum_loop (50M)` | 49.6 ms | 55.5 ms | 15.3 ms | 3.24x / 3.63x |
| `fib(38)` | 205.3 ms | 142.9 ms | 62.9 ms | 3.26x / 2.27x |
| `bitwise (30M)` | 88.1 ms | 44.8 ms | 34.2 ms | 2.58x / 1.31x |

### 零修改开源生态基准（`--no-builtin-compat --fast`，P-Core）

| Package | 计算 / 总耗时 (N / B / J) | Peak RSS (N / B / J) | Size | 备注 |
| --- | ---: | ---: | ---: | --- |
| `@trpc/server@11.37.2` | 158.5 / 106.8 / 85.8 ms（wall 151.3 ms） | 94.7 / 49.7 / 9.6 MB | 5.04 MB | 4,663 req/s KA |
| `serve-handler@6.1.8` | 231.1 / 199.1 / 169.3 ms（wall 202.0 ms） | 93.4 / 51.0 / 13.1 MB | 4.80 MB | 2,953 req/s KA |
| `graphql@17.2.0` (1x) | 197.2 / 81.9 / 54.6 ms wall | 79.1 / 31.2 / 10.8 MB | 10.90 MB | 2.97 ms 计算 |
| `graphql@17.2.0` (500x) | 119.4 / 128.6 / 983.4 ms | 104.0 / 67.6 / 16.7 MB | 10.90 MB | 6.2x / 4.0x RSS |
| `date-fns@4.4.0` | 854.2 / 118.5 / 98.6 ms wall | 478.3 / 42.8 / 5.5 MB | 2.15 MB | 87.8x / 7.9x RSS |
| `valibot@1.6.0` | 135.7 / 79.0 / 29.2 ms wall | 77.2 / 28.9 / 5.0 MB | 1.72 MB | 15.5x / 5.8x RSS |
| `superjson@2.2.7` | 179.1 / 108.8 / 119.6 ms wall | 77.9 / 48.6 / 7.1 MB | 2.73 MB | 10.9x / 6.8x RSS |
| `sucrase@3.35.1` | 188.5 / 135.8 / 236.3 ms wall | 85.4 / 58.6 / 9.8 MB | 5.81 MB | 8.7x / 6.0x RSS |
| `terser@5.51.4` | 246.6 / 177.5 / 390.1 ms wall | 101.1 / 84.0 / 14.4 MB | 11.62 MB | 7.0x / 5.8x RSS |
| `acorn@8.19.2` | 234.5 / 177.9 / 1,302 ms wall | 84.1 / 71.1 / 18.6 MB | 4.53 MB | 4.5x / 3.8x RSS |
| `highlight.js@11.13.0` | 226.1 / 187.1 / 253.6 ms wall | 101.5 / 55.8 / 34.1 MB | 9.06 MB | 3.0x / 1.6x RSS |
| `markdown-it@15.3.0` | 327.4 / 338.4 / 5,440 ms | 110.5 / 82.7 / 27.9 MB | 4.53 MB | 4.0x / 3.0x RSS |

### 跨平台产物与 WSL2 Linux 静态 `musl` 实测

| 目标 / 负载 | 产物体积 | 耗时 / 吞吐 | Peak RSS | 模式 |
| --- | ---: | ---: | ---: | --- |
| `fib.ts` (`macos-arm64`) | 281 KB | — | — | Mach-O ARM64 |
| `fib.ts` (`linux-arm64`) | 370 KB | — | — | 静态 `musl` ELF |
| `fib.ts` (`linux-x64`) | 402 KB | — | — | 静态 `musl` ELF |
| `fib.ts` (`windows-x64`) | 657 KB | — | — | 原生 PE x64 |
| `@trpc/server` (WSL2) | 4.63 MB | 67.8 ms / 5,902 req/s | 5.1 MB | 静态 `musl` ELF |
| `serve-handler` (WSL2) | 4.36 MB | 68.9 ms / 7,257 req/s | 6.3 MB | 静态 `musl` ELF |
| `sqlite+crypto+brotli` | 3.09 MB | 0.01 s wall | 3.8 MB | 静态 `musl` ELF |
| POSIX 系统调用探针 | 1.22 MB | 0.00 s wall | 1.1 MB | 静态 `musl` ELF |

## 已通过 `jex build` 验证的 npm 包

共 48 个唯一包（50 个已验证版本，其中 38 个零修改原生直编 `--no-builtin-compat`）

| 分类 | 零修改直编 (`--no-builtin-compat`) | 内置 `compat/` 零配置 |
| --- | --- | --- |
| Web & HTTP | `hono@4.13.28`、`polka@0.5.2`、`@trpc/server@11.37.2`、`serve-handler@6.1.8`、`@koa/router@13.1.1`、`cookie@2.0.2`、`mime-types@3.0.2`、`cors@2.8.6`、`escape-html@1.0.3` | `express@4.21.2`、`express@5.3.0`、`fastify@5.12.10`、`koa@2.16.4`、`koa@3.3.1` |
| 编译器与工具链 | `graphql@17.2.0`、`highlight.js@11.13.0`、`sucrase@3.35.1`、`terser@5.51.4`、`acorn@8.19.2` | |
| CLI & Config | `picocolors@1.1.1`、`kleur@4.1.5`、`minimist@1.2.8`、`ini@7.0.0`、`pathe@2.0.3`、`dotenv@18.0.10` | `commander@15.1.0`、`chalk@6.0.1` |
| Parsers & Rendering | `yaml@2.9.1`、`qs@6.17.2`、`markdown-it@15.3.0`、`superjson@2.2.7` | `marked@18.4.5`、`fast-xml-parser@5.12.2` |
| Validation, Crypto & IDs | `valibot@1.6.0`、`tiny-invariant@1.3.3`、`nanoid@6.0.2`、`uuid@14.0.3` | `zod@4.6.7`、`jsonwebtoken@9.0.3` |
| Utilities, Async & Time | `date-fns@4.4.0`、`lodash-es@4.18.1`、`lru-cache@11.6.8`、`semver@7.8.6`、`p-limit@7.3.3`、`klona@2.0.6`、`clsx@2.1.1`、`mitt@3.0.1`、`ms@2.1.3`、`bytes@3.1.2` | `dayjs@1.11.23` |

## 文档

[变更日志](CHANGELOG.md) · [npm 兼容性与基准](docs/npm-compatibility.md) · [路线图](ROADMAP.md) · [开发规范](AGENTS.md) · [贡献指南](CONTRIBUTING.md) · [组件清单](COMPONENTS.md)