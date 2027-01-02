[English](./README.md) | 简体中文

# Jex

`TypeScript / JavaScript → Zig 0.16.0 → Native Executable` · **`v0.6.0-beta.1`**

基于 Oxc + Zig 0.16.0 的 AOT 原生编译器 — 不含 V8、字节码解释器、JIT 与追踪式 GC

- **`699–833 KB`** `cold_boot` Windows 产物 · **`0.009 ms`** Fast 冷启动（Small **`0.004 ms`**）· **8/8** 基准快过 Node.js `v24.22.1`（**`2.56x–5355x`**）与 Bun `1.5.0`（**`2.20x–1009x`**）
- Linux x64/ARM64 零依赖静态 `musl` ELF · `@trpc/server` **`5.88 MB`** RSS（`5,509 req/s`）· `serve-handler` **`6.27 MB`** RSS（`6,925 req/s`）· `SO_REUSEPORT` 4-Worker **`49.2k req/s`**（单进程 `2.55 MB` RSS）
- 峰值内存最高比 Node 低 **`70.9x`**、比 Bun 低 **`7.0x`**（`date-fns@4.4.0`：`6.54 MB` vs `463.38 MB`，`superjson`：`7.07 MB` vs `49.08 MB`）
- **`85+`** 个已验证唯一 npm 生态包且内置 `compat/` 精简至仅 **6** 项 — `marked`、`dayjs`、`chalk`、`commander` 全部纯原生零修改直编
- 1024 槽 `InstanceofIC`、4096 槽短切片哈希驻留 + 64 KB 零拷贝切片、多分片并行 AOT 正则 `.obj` 缓存、持久化前端缓存与全量 43 个 `Date.prototype` 方法

> [!WARNING]
> 当前为 **`v0.6.0-beta.1`** 活跃迭代版本，支持 **Windows x64**、**Linux x64/ARM64**（零依赖静态 `musl` ELF）与 **macOS ARM64**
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

Linux 目标默认链接静态 `musl`，通过纯内置跨平台解压与 `zig cc` 自动交叉归档 C 依赖（SQLite、Brotli、Mbed-TLS、nghttp2）

退出码：`0` 正常 · `1` 未捕获异常或拒绝 · `2` 不支持操作或严格环检测 · `3` 内存计数不平衡

## 架构与语言特性

| 层级 | 设计 |
| --- | --- |
| 语法与控制流 | TS 擦除、`let`/`const`/`var`/`using`、解构、展开、模板字面量、`try`/`catch`/`finally`、43 个 `Date.prototype` 动态方法 |
| 模块与缓存 | ESM、`tsconfig` `paths`、`node_modules`、静态 CJS/JSON、循环导入、6 项 `compat/`、持久化前端缓存与内置依赖解压 |
| 对象与派发 | 64 槽 `PropShape`、1024 槽 `InstanceofIC`、末端属性借用消除、零捕获闭包、ES5 原型 `MethodIC`、`#private` |
| 字符串与正则 | 4096 槽短切片哈希驻留、64 KB 零拷贝切片、零拓宽 ASCII、多分片并行 AOT 正则 `.obj` 缓存 |
| 内存模式 | 4 色 Bacon-Rajan `CycleGc` + SLUB `pool4..64` / `fastDropInline` · `--strict-acyclic` · `--no-arc` |
| 原生 HTTP I/O | Win32 `WSAPoll` / POSIX `eventfd`、Linux `SO_REUSEPORT` (`reusePort: true`)、`std.crypto.tls` + `mbedTLS 3.6.3` HTTPS/HTTP2 与 `fetch` |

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
| `node:http`、`node:http2`、`node:crypto`、`node:test` | ✅ | Linux `SO_REUSEPORT` (`reusePort: true`) |
| `node:fs` / `promises`、`node:process`、`node:child_process` | ✅ | |
| `node:worker_threads`、`node:module` | ✅ | |
| `node:cluster` | ❌ | 多进程句柄共享与单进程 AOT 模型冲突 — 请用 `SO_REUSEPORT` |
| `node:vm`、`node:repl` | ❌ | 依赖运行期动态执行 — 不嵌入 JS 引擎 |
| `node:inspector`、`node:trace_events` | ❌ | 依赖 V8 调试与追踪管线 |
| `node:domain` | ❌ | Node.js 已废弃 — 请改用 `node:async_hooks` |
| `node:wasi` | ❌ | 依赖 WebAssembly 运行时 |

### 全局与 Web API

| API | 状态 | 备注 |
| --- | :---: | --- |
| `Object`、`Array`、`String`、`Number`、`Math`、`BigInt`、`Symbol`、`Date`、`JSON`、`RegExp` | ✅ | 全量 43 个 `Date.prototype` 动态方法 |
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

实测环境：`Windows 11 x86_64 · P-Core（EcoQoS 关闭，HIGH_PRIORITY_CLASS）· Node.js v24.22.1 · Bun 1.5.0 · Zig 0.16.0 · WSL2 Ubuntu-24.04`

### 计算与冷启动基准（`perf-bench`，P-Core）

| Benchmark | Node v24.22.1 | Bun 1.5.0 | Jex Fast | vs Node / Bun |
| --- | ---: | ---: | ---: | ---: |
| `cold_boot (noop)` | 48.2 ms | 9.085 ms | 0.009 ms（Small 0.004 ms） | 5355x / 1009x |
| `char_scan (40M)` | 118.6 ms | 80.6 ms | 21.5 ms | 5.51x / 3.74x |
| `vec_sra (20M)` | 81.7 ms | 79.0 ms | 17.5 ms | 4.66x / 4.50x |
| `mandelbrot (400x400)` | 10.5 ms | 10.3 ms | 2.253 ms | 4.65x / 4.56x |
| `arr_ops (20M)` | 12.5 ms | 12.6 ms | 3.252 ms | 3.85x / 3.86x |
| `sum_loop (50M)` | 50.3 ms | 54.4 ms | 15.0 ms | 3.34x / 3.61x |
| `fib(38)` | 205.4 ms | 141.1 ms | 64.1 ms | 3.21x / 2.20x |
| `bitwise (30M)` | 87.5 ms | 152.5 ms | 34.2 ms | 2.56x / 4.45x |

### 零修改开源生态基准（`--no-builtin-compat --fast`，P-Core，3 次中位数）

| Package | 计算耗时 (N / B / J) | Peak RSS (N / B / J) | Size | 备注 |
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

### 跨平台产物与 WSL2 Linux 静态 `musl` 实测

| 目标 / 负载 | 产物体积 | 耗时 / 吞吐 | Peak RSS | 模式 |
| --- | ---: | ---: | ---: | --- |
| `cold_boot` (`windows-x64`) | 699 KB | 0.004 ms 计算 | — | Small（Fast 833 KB） |
| `fib.ts` (`windows-x64`) | 700 KB | 86.8 ms 计算 | — | Small（Fast 834 KB） |
| `@trpc/server` (WSL2) | 4.76 MB | 72.61 ms / 5,509 req/s | 5.88 MB | 静态 `musl` ELF |
| `serve-handler` (WSL2) | 4.48 MB | 72.20 ms / 6,925 req/s | 6.27 MB | 静态 `musl` ELF |
| `SO_REUSEPORT` 4-Worker (WSL2) | 2.25 MB | 40.62 ms / 49.2k req/s | 2.55 MB | 静态 `musl` · 0 错误 |

## 已通过 `jex build` 验证的 npm 包

共 85+ 个零泄漏验证的唯一 npm 包 — 内置 `compat/` 精简至仅 6 项

| 分类 | 零修改直编 (`--no-builtin-compat`) | 内置 `compat/`（共 6 项） |
| --- | --- | --- |
| Web & HTTP | `hono@4.13.28`、`polka@0.5.2`、`@trpc/server@11.37.2`、`serve-handler@6.1.8`、`@koa/router@13.1.1`、`cookie@2.0.2`、`mime-types@3.0.2`、`cors@2.8.6`、`escape-html@1.0.3`、`content-type@1.0.5`、`etag@1.8.1`、`negotiator@0.6.5`、`range-parser@1.2.1` | `express@4.21.2`/`5.3.0`、`fastify@5.12.10`、`koa@2.16.4`/`3.3.1` |
| 编译器与工具链 | `graphql@17.2.0`、`highlight.js@11.13.0`、`sucrase@3.35.1`、`terser@5.51.4`、`acorn@8.19.2` | |
| CLI & Config | `commander@15.1.0`、`chalk@6.0.1`、`picocolors@1.1.1`、`kleur@4.1.5`、`minimist@1.2.8`、`ini@7.0.0`、`pathe@2.0.3`、`dotenv@18.0.10` | |
| Parsers & Rendering | `marked@18.4.5`、`yaml@2.9.1`、`qs@6.17.2`、`markdown-it@15.3.0`、`superjson@2.2.7`、`entities@8.1.0` | `fast-xml-parser@5.12.2` |
| Validation, Crypto & IDs | `valibot@1.6.0`、`tiny-invariant@1.3.3`、`nanoid@6.0.2`、`uuid@14.0.3` | `zod@4.6.7`、`jsonwebtoken@9.0.3` |
| Utilities, Async & Time | `dayjs@1.11.23`、`date-fns@4.4.0`、`lodash-es@4.18.1`、`lru-cache@11.6.8`、`semver@7.8.6`、`p-limit@7.3.3`、`klona@2.0.6`、`clsx@2.1.1`、`mitt@3.0.1`、`ms@2.1.3`、`bytes@3.1.2`、`picomatch@4.0.7`、`ipaddr.js@1.9.1` 等 25+ 新增包 | |

## 文档

[变更日志](CHANGELOG.md) · [npm 兼容性与基准](docs/npm-compatibility.md) · [路线图](ROADMAP.md) · [开发规范](AGENTS.md) · [贡献指南](CONTRIBUTING.md) · [组件清单](COMPONENTS.md)
