[English](./README.md) | 简体中文

# Jex

`TypeScript / JavaScript → Zig 0.16.0 → Native Executable` · **`v0.7.0-beta.1`**

基于 Oxc + Zig 0.16.0 的 AOT 原生编译器 — 不含 V8、字节码解释器、JIT 与追踪式 GC

- **`702–840 KB`** `cold_boot` Windows 产物 · **`0.005 ms`** Small 冷启动（Fast **`0.018 ms`**）· **8/8** 基准快过 Node.js `v24.22.1`（**`2.61x–4879x`**）与 Bun `1.5.0`（**`2.54x–1140x`**）
- **`2.09 MB`** Linux 静态 `musl` 零分配 HTTP/1.1 Keep-Alive Pipelined 反应堆：`SO_REUSEPORT` 4-Worker **`482,637 req/s`** 中位数（峰值 **`521,806 req/s`**，单核 **`164,622 req/s`**）
- 峰值内存最高比 Node 低 **`69.3x`**、比 Bun 低 **`7.4x`**（`date-fns@4.4.0`：`6.70 MB` vs `464.21 MB`，`superjson@2.2.7`：`6.66 MB` vs `49.02 MB`）
- **`106`** 个零修改实测 npm 包（`108` 个版本条目，**`100`** 个纯 `--no-builtin-compat` 零垫片包）— 96 模块 **`zod@4.6.7`** 原生直编，`compat/` 缩减至终极 **5** 项
- `.rodata` `--embed` 虚拟文件系统、寄存器级 `--include-c` + `"jex:ffi"`、`SharedArrayBuffer` + 12 项 `Atomics.*` + 内核 `Futex`、AVX2/NEON SIMD、`HttpObjPool` 与 bit-63 `HAS_REF_BIT`

> [!WARNING]
> 当前为 **`v0.7.0-beta.1`** 活跃迭代版本，支持 **Windows x64**、**Linux x64/ARM64**（零依赖静态 `musl` ELF）与 **macOS ARM64**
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
| 模块与虚拟文件系统 | ESM、`tsconfig` `paths`、`node_modules`、静态 CJS/JSON、5 项 `compat/`、`--embed` `.rodata` 零拷贝 VFS、持久化前端缓存 |
| 对象与原生 FFI | `ScopedArena.makeObjValsCached` 无 Key 预成型对象、64 槽 `PropShape`、1024 槽 `InstanceofIC`、`--include-c` + `"jex:ffi"`（562 KB 静态 ELF） |
| 字符串与 SIMD | 256-bit AVX2 / 128-bit NEON 自适应 SIMD、4096 槽短切片哈希驻留、64 KB 零拷贝切片、多分片并行 AOT 正则 `.obj` 缓存 |
| 内存与并发同步 | `HAS_REF_BIT` bit-63 O(1) 环回收快速拒绝、4 色 `CycleGc`、SLUB `pool4..64`、`SharedArrayBuffer` + 12 项 `Atomics.*` + 内核 `Futex` |
| 原生 HTTP I/O | 零分配 HTTP/1.1 直通反应堆（`HttpObjPool` 壳复用、借用 `read_buf` 零拷贝切片、秒级缓存 `Date:`）、`SO_REUSEPORT`、`mbedTLS 3.6.3` |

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
| `node:worker_threads`、`node:module`、`jex:ffi` | ✅ | 寄存器级 `--include-c` 调用 |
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
| `SharedArrayBuffer`、`Atomics`（12 项硬件原子操作 + `wait`/`notify`） | ✅ | 内核 `Futex` 同步原语 |
| `fetch`、`Headers`/`Request`/`Response`、`FormData`、`Blob`/`File`、`URL`/`URLPattern`、`WebSocket` | ✅ | |
| `Promise`、`queueMicrotask`、定时器、`EventTarget`、`AbortController`、通信通道 | ✅ | |
| `Intl`、`crypto.subtle`、`performance`、`structuredClone`、`globalThis`、`navigator` | ✅ | |
| `Error`（9 种标准子类、`Error.prepareStackTrace` `CallSite`） | ✅ | |
| `eval` / `new Function` | ❌ | 依赖运行期编译 — 不嵌入 JS 引擎 |
| 动态 `require()` / `import()` | ❌ | 仅静态 AOT — 支持 N-API `.node` |
| V8 C++ 原生插件 | ❌ | 请使用 N-API `.node` 或 `"jex:ffi"` |
| `WeakRef` / `FinalizationRegistry` | ❌ | 依赖追踪式 GC 终结语义 |
| 装饰器 / 参数属性 / 自定义 thenable | ❌ | 暂未实现对应语法或协议 |

## 实测基准

实测环境：`Windows 11 x86_64 · P-Core（EcoQoS 关闭，HIGH_PRIORITY_CLASS）· Node.js v24.22.1 · Bun 1.5.0 · Zig 0.16.0 · WSL2 Ubuntu`

### 计算与冷启动基准（`perf-bench`，P-Core）

| Benchmark | Node v24.22.1 | Bun 1.5.0 | Jex Fast | vs Node / Bun |
| --- | ---: | ---: | ---: | ---: |
| `cold_boot (noop)` | 87.8 ms | 20.5 ms | 0.018 ms（Small 0.005 ms） | 4879x / 1140x |
| `mandelbrot (400x400)` | 21.1 ms | 21.4 ms | 2.435 ms | 8.65x / 8.79x |
| `char_scan (40M)` | 129.0 ms | 87.6 ms | 21.6 ms | 5.97x / 4.05x |
| `vec_sra (20M)` | 97.4 ms | 139.5 ms | 18.9 ms | 5.15x / 7.38x |
| `arr_ops (20M)` | 14.9 ms | 14.8 ms | 3.626 ms | 4.11x / 4.08x |
| `fib(38)` | 236.5 ms | 162.8 ms | 64.1 ms | 3.69x / 2.54x |
| `sum_loop (50M)` | 67.5 ms | 69.0 ms | 21.7 ms（Small 15.9 ms） | 3.10x / 3.17x |
| `bitwise (30M)` | 92.4 ms | 158.0 ms | 35.5 ms | 2.61x / 4.45x |

### 零修改开源生态基准（`--no-builtin-compat --fast`，P-Core，3 次中位数）

| Package | 计算耗时 (N / B / J) | Peak RSS (N / B / J) | Size | 备注 |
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

### 跨平台产物与 WSL2 Linux 静态 `musl` 实测

| 目标 / 负载 | 产物体积 | 耗时 / 吞吐 | Peak RSS | 模式 |
| --- | ---: | ---: | ---: | --- |
| `cold_boot` (`windows-x64`) | 702 KB | 0.005 ms 计算 | — | Small（Fast 840 KB） |
| `fib.ts` (`windows-x64`) | 703 KB | 92.5 ms 计算 | — | Small（Fast 841 KB） |
| `@trpc/server` (WSL2) | 4.93 MB | 126.63 ms / 3,159 req/s | 6.03 MB* | 静态 `musl` ELF |
| `serve-handler` (WSL2) | 4.67 MB | 150.86 ms / 3,314 req/s | 6.17 MB* | 静态 `musl` ELF (ext4) |
| `http_pico` 1-Worker (WSL2) | 2.09 MB | 210.55 ms / 189,981 req/s | 2.52 MB* | Pipelined 16x16 |
| `http_pico` 4-Worker (WSL2) | 2.09 MB | 82.88 ms / 482,637 req/s | — | `SO_REUSEPORT` · 峰值 521,806 |

*WSL2 独立峰值 RSS 通过 `/usr/bin/time -v` 实测

## 已通过 `jex build` 验证的 npm 包

共 106 个零修改实测 npm 包（108 个版本条目）— 100 个纯 `--no-builtin-compat` 与 5 项内置 `compat/`

| 分类 | 零修改直编 (`--no-builtin-compat`, 100 包) | 内置 `compat/`（共 5 项） |
| --- | --- | --- |
| Web & HTTP | `hono@4.13.28`、`polka@0.5.2`、`@trpc/server@11.37.2`、`serve-handler@6.1.8`、`@koa/router@13.1.1`、`cookie@2.0.2`、`mime-types@3.0.2`、`cors@2.8.6`、`escape-html@1.0.3`、`content-type@1.0.5`、`etag@1.8.1`、`negotiator@0.6.5`、`range-parser@1.2.1` | `express@4.21.2`/`5.3.0`、`fastify@5.12.10`、`koa@2.16.4`/`3.3.1` |
| 编译器与工具链 | `graphql@17.2.0`、`highlight.js@11.13.0`、`sucrase@3.35.1`、`terser@5.51.4`、`acorn@8.19.2` | |
| CLI & Config | `commander@15.1.0`、`chalk@6.0.1`、`picocolors@1.1.1`、`kleur@4.1.5`、`minimist@1.2.8`、`ini@7.0.0`、`pathe@2.0.3`、`dotenv@18.0.10` | |
| Parsers & Rendering | `marked@18.4.5`、`yaml@2.9.1`、`qs@6.17.2`、`markdown-it@15.3.0`、`superjson@2.2.7`、`entities@8.1.0` | `fast-xml-parser@5.12.2` |
| Validation, Crypto & IDs | `zod@4.6.7`、`valibot@1.6.0`、`tiny-invariant@1.3.3`、`nanoid@6.0.2`、`uuid@14.0.3` | `jsonwebtoken@9.0.3` |
| Utilities, Async & Time | `dayjs@1.11.23`、`date-fns@4.4.0`、`lodash-es@4.18.1`、`lru-cache@11.6.8`、`semver@7.8.6`、`p-limit@7.3.3`、`klona@2.0.6`、`clsx@2.1.1`、`mitt@3.0.1`、`ms@2.1.3`、`bytes@3.1.2`、`picomatch@4.0.7`、`ipaddr.js@1.9.1` 等其余 49 包 | |

## 文档

[变更日志](CHANGELOG.md) · [npm 兼容性与基准](docs/npm-compatibility.md) · [路线图](ROADMAP.md) · [开发规范](AGENTS.md) · [贡献指南](CONTRIBUTING.md) · [组件清单](COMPONENTS.md)
