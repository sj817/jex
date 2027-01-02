[English](./README.md) | 简体中文

# Jex

`TypeScript / JavaScript → Zig 0.16.0 → Native Executable` · **`v0.8.0-beta.1`**

基于 Oxc + Zig 0.16.0 的 AOT 原生编译器 — 不含 V8、字节码解释器、JIT 与追踪式 GC

- **`822–960 KB`** `cold_boot` Windows 产物 · **`0.002 ms`** Small 冷启动（Fast **`0.011 ms`**）· **8/8** 基准快过 Node.js `v24.22.1`（**`2.58x–3027x`**）与 Bun `1.5.0`（**`1.26x–744x`**）
- **`2.09 MB`** Linux 静态 `musl` 零分配 HTTP/1.1 Keep-Alive Pipelined 反应堆：`SO_REUSEPORT` 4-Worker **`482,637 req/s`** 中位数（峰值 **`521,806 req/s`**，单核 **`164,622 req/s`**）
- 峰值内存最高比 Node 低 **`70.4x`**、比 Bun 低 **`6.6x`**（`date-fns@4.4.0`：`6.75 MB` vs `475.17 MB`，`superjson@2.2.7`：`7.50 MB` vs `49.15 MB`）
- **`122`** 个零修改实测 npm 包（**`116`** 个纯 `--no-builtin-compat` 零垫片包）— `safe-buffer` 与 `zod@4.6.7` 原生直编，`compat/` 缩减至终极 **4** 项
- 预编译 `jex_rt.obj` + `--fn-shards` 并行分片、132 符号零 V8 Node-API（`.node`）、同进程 `node:worker_threads` + 零拷贝 `SharedArrayBuffer`、`CtorIC` + 4x `MegaIC`/`ShapeTable`

> [!WARNING]
> 当前为 **`v0.8.0-beta.1`** 活跃迭代版本，支持 **Windows x64**、**Linux x64/ARM64**（零依赖静态 `musl` ELF）与 **macOS ARM64**
> 默认 ARC 通过自适应阈值 4 色 Bacon-Rajan `CycleGc` 回收引用环 — 传入 `--strict-acyclic` 可在成环时以退出码 `2` 显式拒绝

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
| `node jex.ts build <file> --fn-shards` | 复用缓存 `jex_rt.obj` 并行执行 C-ABI 分片增量编译 |
| `node jex.ts build <file> --embed <dir>[:<mount>]` | 将静态资源打包进 `.rodata` 零拷贝虚拟文件系统供 `node:fs` 直读 |
| `node jex.ts build <file> --include-c <file.c>` | 编译 C 源码供寄存器级 `"jex:ffi"` 零转换税调用 |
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
| 构建与模块 | 预编译 `jex_rt.obj` + `--fn-shards` 按 SHA-256 并行 C-ABI 分片、ESM、`tsconfig` `paths`、4 项 `compat/`、`--embed` `.rodata` VFS |
| 对象与内联缓存 | 2-way `CtorIC` 消除双重 HashMap、4x `MegaIC`/`ShapeTable`、`setStrBorrowedIC` 引用写快路径、1024 槽 `InstanceofIC` |
| 原生插件与 FFI | 零 V8 132 符号 Node-API（`.node`）加载器（PE 导入表缓存重写与 Linux `-rdynamic`）、`--include-c` + `"jex:ffi"` |
| 多线程与内存 | 按需 `threadlocal` `node:worker_threads`、原子 `SharedBlock` 零拷贝 `SharedArrayBuffer`、`HAS_REF_BIT`、自适应 `CycleGc`、SLUB |
| 字符串与 HTTP | AVX2/NEON SIMD、4096 槽短切片驻留、零分配 HTTP/1.1 反应堆（`HttpObjPool`、借用 `read_buf`）、`SO_REUSEPORT`、`mbedTLS 3.6.3` |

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
| `node:http`、`node:http2`、`node:crypto`、`node:test` | ✅ | `HttpObjPool` + Linux `SO_REUSEPORT` |
| `node:fs` / `promises`、`node:process`、`node:child_process` | ✅ | 支持 `--embed` `.rodata` 零磁盘 IO |
| `node:worker_threads`、`node:module`、`jex:ffi` | ✅ | OS `std.Thread` + `threadlocal` + 132 符号 N-API |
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
| `SharedArrayBuffer`、`Atomics`（12 项硬件原子操作 + `wait`/`notify`） | ✅ | 原子 `SharedBlock` + 内核 `Futex` |
| `fetch`、`Headers`/`Request`/`Response`、`FormData`、`Blob`/`File`、`URL`/`URLPattern`、`WebSocket` | ✅ | |
| `Promise`、`queueMicrotask`、定时器、`EventTarget`、`AbortController`、通信通道 | ✅ | |
| `Intl`、`crypto.subtle`、`performance`、`structuredClone`、`globalThis`、`navigator` | ✅ | |
| `Error`（9 种标准子类、`Error.prepareStackTrace` `CallSite`） | ✅ | |
| `eval` / `new Function` | ❌ | 依赖运行期编译 — 不嵌入 JS 引擎 |
| 动态 `require()` / `import()` | ❌ | 仅静态 AOT — 支持 132 符号 N-API `.node` |
| V8 C++ 原生插件 | ❌ | 请使用 N-API `.node`（`napi-rs` 或传统 PE）或 `"jex:ffi"` |
| `WeakRef` / `FinalizationRegistry` | ❌ | 依赖追踪式 GC 终结语义 |
| 装饰器 / 参数属性 / 自定义 thenable | ❌ | 暂未实现对应语法或协议 |

## 实测基准

实测环境：`Windows 11 x86_64 · P-Core（EcoQoS 关闭，HIGH_PRIORITY_CLASS）· Node.js v24.22.1 · Bun 1.5.0 · Zig 0.16.0 · WSL2 Ubuntu`

### 计算与冷启动基准（`perf-bench`，P-Core）

| Benchmark | Node v24.22.1 | Bun 1.5.0 | Jex Fast | vs Node / Bun |
| --- | ---: | ---: | ---: | ---: |
| `cold_boot (noop)` | 33.3 ms | 8.19 ms | 0.011 ms（Small 0.002 ms） | 3027x / 744x |
| `mandelbrot (400x400)` | 10.0 ms | 9.49 ms | 2.35 ms（Small 2.27 ms） | 4.26x / 4.04x |
| `char_scan (40M)` | 116.0 ms | 78.2 ms | 21.1 ms | 5.50x / 3.71x |
| `vec_sra (20M)` | 84.5 ms | 89.0 ms | 17.6 ms | 4.80x / 5.06x |
| `arr_ops (20M)` | 13.0 ms | 12.4 ms | 3.25 ms | 4.00x / 3.82x |
| `fib(38)` | 204.4 ms | 142.1 ms | 56.0 ms | 3.65x / 2.54x |
| `sum_loop (50M)` | 49.4 ms | 53.3 ms | 15.1 ms | 3.27x / 3.53x |
| `bitwise (30M)` | 88.3 ms | 43.1 ms | 34.2 ms | 2.58x / 1.26x |

### 零修改开源生态基准（`--no-builtin-compat --fast`，P-Core，3 次中位数）

| Package | 计算耗时 (N / B / J) | Peak RSS (N / B / J) | Size | 备注 |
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

### 跨平台产物与 WSL2 Linux 静态 `musl` 实测

| 目标 / 负载 | 产物体积 | 耗时 / 吞吐 | Peak RSS | 模式 |
| --- | ---: | ---: | ---: | --- |
| `cold_boot` (`windows-x64`) | 822 KB | 0.002 ms 计算 | — | Small（Fast 960 KB） |
| `fib(38)` (`windows-x64`) | 823 KB | 56.0 ms 计算 | — | Fast（Small 87.6 ms） |
| `@trpc/server` (WSL2) | 4.93 MB | 126.63 ms / 3,159 req/s | 6.03 MB* | 静态 `musl` ELF |
| `serve-handler` (WSL2) | 4.67 MB | 150.86 ms / 3,314 req/s | 6.17 MB* | 静态 `musl` ELF (ext4) |
| `http_pico` 1-Worker (WSL2) | 2.09 MB | 210.55 ms / 189,981 req/s | 2.52 MB* | Pipelined 16x16 |
| `http_pico` 4-Worker (WSL2) | 2.09 MB | 82.88 ms / 482,637 req/s | — | `SO_REUSEPORT` · 峰值 521,806 |

*WSL2 独立峰值 RSS 通过 `/usr/bin/time -v` 实测

## 已通过 `jex build` 验证的 npm 包

共 122 个零修改实测唯一 npm 包 — 116 个纯 `--no-builtin-compat` 与 4 项内置 `compat/`

| 分类 | 零修改直编 (`--no-builtin-compat`, 116 包) | 内置 `compat/`（共 4 项） |
| --- | --- | --- |
| Web & HTTP | `hono@4.13.28`、`polka@0.5.2`、`@trpc/server@11.37.2`、`serve-handler@6.1.8`、`@koa/router@13.1.1`、`cookie@2.0.2`、`mime-types@3.0.2`、`cors@2.8.6`、`escape-html@1.0.3`、`content-type@1.0.5`、`etag@1.8.1`、`negotiator@0.6.5`、`range-parser@1.2.1` | `express@4.21.2`/`5.3.0`、`koa@2.16.4`/`3.3.1`、`fastify@5.12.10`、`depd` |
| 编译器与工具链 | `graphql@17.2.0`、`highlight.js@11.13.0`、`sucrase@3.35.1`、`terser@5.51.4`、`acorn@8.19.2` | |
| CLI & Config | `commander@15.1.0`、`chalk@6.0.1`、`picocolors@1.1.1`、`kleur@4.1.5`、`minimist@1.2.8`、`ini@7.0.0`、`pathe@2.0.3`、`dotenv@18.0.10` | |
| Parsers & Rendering | `marked@18.4.5`、`yaml@2.9.1`、`qs@6.17.2`、`markdown-it@15.3.0`、`superjson@2.2.7`、`entities@8.1.0`、`fast-xml-parser@5.12.2` | |
| Validation, Crypto & IDs | `zod@4.6.7`、`valibot@1.6.0`、`tiny-invariant@1.3.3`、`nanoid@6.0.2`、`uuid@14.0.3`、`jsonwebtoken@9.0.3`、`safe-buffer` | |
| Utilities, Async & Time | `dayjs@1.11.23`、`date-fns@4.4.0`、`lodash-es@4.18.1`、`lru-cache@11.6.8`、`semver@7.8.6`、`p-limit@7.3.3`、`klona@2.0.6`、`clsx@2.1.1`、`mitt@3.0.1`、`ms@2.1.3`、`bytes@3.1.2`、`picomatch@4.0.7`、`ipaddr.js@1.9.1` 等其余 63 包 | |

## 文档

[变更日志](CHANGELOG.md) · [npm 兼容性与基准](docs/npm-compatibility.md) · [路线图](ROADMAP.md) · [开发规范](AGENTS.md) · [贡献指南](CONTRIBUTING.md) · [组件清单](COMPONENTS.md)
