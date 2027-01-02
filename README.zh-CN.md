[English](./README.md) | 简体中文

# Jex

`TypeScript / JavaScript → Zig 0.16.0 → Native Executable` · **`v0.9.0-beta.1`**

基于 Oxc + Zig 0.16.0 的 AOT 原生编译器 — 不含 V8、字节码解释器、JIT 与追踪式 GC

- **`822–960 KB`** `cold_boot` Windows 产物 · **`0.002 ms`** Small 冷启动（Fast **`0.010 ms`**）· **8/8** 基准快过 Node.js `v24.22.1`（**`2.61x–3360x`**）与 Bun `1.5.0`（**`2.66x–698x`**）
- **`2.09 MB`** Linux 静态 `musl` 零分配 HTTP/1.1 Keep-Alive Pipelined 反应堆：`SO_REUSEPORT` 4-Worker **`482,637 req/s`** 中位数（峰值 **`521,806 req/s`**，单核 **`164,622 req/s`**）
- 峰值内存最高比 Node 低 **`70.3x`**、比 Bun 低 **`6.5x`**（`date-fns@4.4.0`：`6.77 MB` vs `475.90 MB`，`superjson@2.2.7`：`7.66 MB` vs `48.56 MB`）
- **`142`** 个零修改实测 npm 包（**`136`** 个纯 `--no-builtin-compat` 零垫片包）— 含 4 款 Rust `napi-rs` `.node` 原生包，内置 `compat/` 维持 **4** 项
- `jex run` 缓存热启动、`rt-*.obj` + `fn-*.obj` 分片全命中（增量提速 **`2.34x`**）、137 符号零 V8 Node-API、`.ts:line:col` 错误栈、4 槽多态 `PropIC`、`2 GiB` 零装箱 `TypedArray`

> [!WARNING]
> 当前为 **`v0.9.0-beta.1`** 活跃迭代版本，支持 **Windows x64**、**Linux x64/ARM64**（零依赖静态 `musl` ELF）与 **macOS ARM64**
> 默认 ARC 通过自适应阈值 4 色 Bacon-Rajan `CycleGc` 回收引用环 — 传入 `--strict-acyclic` 可在成环时以退出码 `2` 显式拒绝

## 快速开始

环境要求：Node.js 22.18+（推荐 24）与 Zig 0.16.0 — 或通过 `scripts/install.sh`（POSIX）/ `scripts/install.ps1`（Windows）一键安装

```bash
npm ci --ignore-scripts
node jex.ts run examples/fib.ts
node jex.ts build examples/fib.ts -o dist/fib.exe
```

| 命令 | 用途 |
| --- | --- |
| `node jex.ts run <entry.ts> [...args]` | 按依赖指纹缓存编译结果并热启动运行原生二进制 |
| `node jex.ts build <file> [-o out]` | 编译入口及依赖模块为原生可执行文件 |
| `node jex.ts build <file> --target <spec>` | 交叉编译 `windows-x64`、`linux-x64`、`linux-arm64`、`macos-arm64` |
| `node jex.ts build <file> --fast` | 启用 `-O ReleaseFast` 最高性能档位 |
| `node jex.ts build <file> --fn-shards` | 复用缓存 `rt-*.obj` 与 `fn-*.obj` 并行执行 C-ABI 分片增量编译 |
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
| 语法与控制流 | TS 擦除、`let`/`const`/`var`/`using`、解构、展开、模板字面量、`try`/`catch`/`finally`、原生脱敏 `.ts:line:col` 源码错误栈 |
| 构建与模块 | `jex run` 依赖指纹缓存、`rt-*.obj` + `fn-*.obj` 并行 C-ABI 分片（热增量 `2.34x`）、ESM、`tsconfig` `paths`、4 项 `compat/`、`--embed` VFS |
| 对象与内联缓存 | 4 槽多态 `PropIC`、2-way `CtorIC`、4x `MegaIC`/`ShapeTable`、`setStrBorrowedIC` 引用写快路径、1024 槽 `InstanceofIC` |
| 原生插件与 FFI | 零 V8 137 符号 Node-API（`.node`）加载器（PE 导入表缓存重写与 Linux `-rdynamic`）、`--include-c` + `"jex:ffi"` |
| 多线程与内存 | 按需 `threadlocal` `node:worker_threads`、原子 `SharedBlock` `SharedArrayBuffer`、`2 GiB` 零装箱 `TypedArray`、`CycleGc`、SLUB |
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
| `node:worker_threads`、`node:module`、`jex:ffi` | ✅ | OS `std.Thread` + `threadlocal` + 137 符号 N-API |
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
| `ArrayBuffer`、`DataView`、12 种 `TypedArray`、`Buffer`、`TextEncoder`/`TextDecoder`、`atob`/`btoa` | ✅ | `2 GiB` 零装箱 `TypedArray` 直访 |
| `SharedArrayBuffer`、`Atomics`（12 项硬件原子操作 + `wait`/`notify`） | ✅ | 原子 `SharedBlock` + 内核 `Futex` |
| `fetch`、`Headers`/`Request`/`Response`、`FormData`、`Blob`/`File`、`URL`/`URLPattern`、`WebSocket` | ✅ | |
| `Promise`、`queueMicrotask`、定时器、`EventTarget`、`AbortController`、通信通道 | ✅ | |
| `Intl`、`crypto.subtle`、`performance`、`structuredClone`、`globalThis`、`navigator` | ✅ | |
| `Error`（9 种标准子类、`Error.prepareStackTrace` `CallSite`） | ✅ | 原生脱敏 `.ts:line:col` 源码级栈帧 |
| `eval` / `new Function` | ❌ | 依赖运行期编译 — 不嵌入 JS 引擎 |
| 动态 `require()` / `import()` | ❌ | 仅静态 AOT — 支持 137 符号 N-API `.node` |
| V8 C++ 原生插件 | ❌ | 请使用 N-API `.node`（`napi-rs` 或传统 PE）或 `"jex:ffi"` |
| `WeakRef` / `FinalizationRegistry` | ❌ | 依赖追踪式 GC 终结语义 |
| 装饰器 / 参数属性 / 自定义 thenable | ❌ | 暂未实现对应语法或协议 |
## 实测基准

实测环境：`Windows 11 x86_64 · P-Core（EcoQoS 关闭，HIGH_PRIORITY_CLASS）· Node.js v24.22.1 · Bun 1.5.0 · Zig 0.16.0 · WSL2 Ubuntu`

### 计算与冷启动基准（`perf-bench`，P-Core）

| Benchmark | Node v24.22.1 | Bun 1.5.0 | Jex Fast | vs Node / Bun |
| --- | ---: | ---: | ---: | ---: |
| `cold_boot (noop)` | 33.6 ms | 6.98 ms | 0.010 ms（Small 0.002 ms） | 3360x / 698x |
| `char_scan (40M)` | 116.3 ms | 78.2 ms | 20.0 ms | 5.82x / 3.91x |
| `vec_sra (20M)` | 78.9 ms | 64.8 ms | 17.6 ms | 4.48x / 3.68x |
| `mandelbrot (400x400)` | 9.83 ms | 10.9 ms | 2.27 ms | 4.34x / 4.81x |
| `fib(38)` | 205.2 ms | 142.2 ms | 53.5 ms | 3.84x / 2.66x |
| `arr_ops (20M)` | 12.3 ms | 12.1 ms | 3.25 ms | 3.79x / 3.73x |
| `sum_loop (50M)` | 49.4 ms | 53.9 ms | 15.2 ms | 3.25x / 3.55x |
| `bitwise (30M)` | 89.5 ms | 152.1 ms | 34.3 ms | 2.61x / 4.43x |

### 零修改开源生态基准（`--no-builtin-compat --fast`，P-Core，3 次中位数）

| Package | 计算耗时 (N / B / J) | Peak RSS (N / B / J) | Size | 备注 |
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

### 跨平台产物与 WSL2 Linux 静态 `musl` 实测

| 目标 / 负载 | 产物体积 | 耗时 / 吞吐 | Peak RSS | 模式 |
| --- | ---: | ---: | ---: | --- |
| `cold_boot` (`windows-x64`) | 822 KB | 0.002 ms 计算 | — | Small（Fast 960 KB） |
| `fib(38)` (`windows-x64`) | 823 KB | 53.5 ms 计算 | — | Fast（Small 88.3 ms） |
| `@trpc/server` (WSL2) | 4.93 MB | 126.63 ms / 3,159 req/s | 6.03 MB* | 静态 `musl` ELF |
| `serve-handler` (WSL2) | 4.67 MB | 150.86 ms / 3,314 req/s | 6.17 MB* | 静态 `musl` ELF (ext4) |
| `http_pico` 1-Worker (WSL2) | 2.09 MB | 210.55 ms / 189,981 req/s | 2.52 MB* | Pipelined 16x16 |
| `http_pico` 4-Worker (WSL2) | 2.09 MB | 82.88 ms / 482,637 req/s | — | `SO_REUSEPORT` · 峰值 521,806 |

*WSL2 独立峰值 RSS 通过 `/usr/bin/time -v` 实测

## 已通过 `jex build` 验证的 npm 包

共 142 个零修改实测唯一 npm 包 — 136 个纯 `--no-builtin-compat` 与 4 项内置 `compat/`

| 分类 | 零修改直编 (`--no-builtin-compat`, 136 包) | 内置 `compat/`（共 4 项） |
| --- | --- | --- |
| Web & HTTP | `hono@4.13.28`、`polka@0.5.2`、`@trpc/server@11.37.2`、`serve-handler@6.1.8`、`@koa/router@13.1.1`、`cookie@2.0.2`、`mime-types@3.0.2`、`cors@2.8.6`、`escape-html@1.0.3`、`content-type@1.0.5`、`etag@1.8.1`、`negotiator@0.6.5`、`range-parser@1.2.1` | `express@4.21.2`/`5.3.0`、`koa@2.16.4`/`3.3.1`、`fastify@5.12.10`、`depd` |
| 原生 `napi-rs`（`.node`） | `oxc-parser`、`oxc-resolver`、`@napi-rs/magic-string`、`lightningcss` | |
| 编译器与工具链 | `graphql@17.2.0`、`highlight.js@11.13.0`、`sucrase@3.35.1`、`terser@5.51.4`、`acorn@8.19.2` | |
| CLI & Config | `commander@15.1.0`、`chalk@6.0.1`、`picocolors@1.1.1`、`kleur@4.1.5`、`minimist@1.2.8`、`ini@7.0.0`、`pathe@2.0.3`、`dotenv@18.0.10` | |
| Parsers & Rendering | `marked@18.4.5`、`yaml@2.9.1`、`qs@6.17.2`、`markdown-it@15.3.0`、`superjson@2.2.7`、`entities@8.1.0`、`fast-xml-parser@5.12.2` | |
| Validation, Crypto & IDs | `zod@4.6.7`、`valibot@1.6.0`、`tiny-invariant@1.3.3`、`nanoid@6.0.2`、`uuid@14.0.3`、`jsonwebtoken@9.0.3`、`safe-buffer` | |
| Utilities, Async & Time | `dayjs@1.11.23`、`date-fns@4.4.0`、`lodash-es@4.18.1`、`lru-cache@11.6.8`、`semver@7.8.6`、`p-limit@7.3.3`、`klona@2.0.6`、`clsx@2.1.1`、`mitt@3.0.1`、`ms@2.1.3`、`bytes@3.1.2`、`picomatch@4.0.7`、`ipaddr.js@1.9.1` 等其余 79 包 | |

## 文档

[变更日志](CHANGELOG.md) · [npm 兼容性与基准](docs/npm-compatibility.md) · [路线图](ROADMAP.md) · [开发规范](AGENTS.md) · [贡献指南](CONTRIBUTING.md) · [组件清单](COMPONENTS.md)