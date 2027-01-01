[English](./README.md) | 简体中文

# Jex

`TypeScript / JavaScript → Zig 0.16.0 → Native x64 Executable` · **`v0.2.0-beta.1`**

基于 Oxc + Zig 0.16.0 的 AOT 原生编译器 — 不含 V8、字节码解释器、JIT 与追踪式 GC

- **`694 KB`** 独立二进制 · **`0.011 ms`** 计算冷启动（Small `0.001 ms`）· **8/8** 计算基准同时快过 Node.js `v24.22.1`（**`2.56x–3355x`**）与 Bun `1.5.0`（**`2.27x–838x`**）
- 峰值内存比 Node 低 **`5.8x–87.7x`**、比 Bun 低 **`3.2x–8.7x`**（`date-fns@4.4.0`：`5.4 MB` vs `476.2 MB` / `47.2 MB`）
- `hono-conduit-67` 32 并发吞吐 **`8,770 req/s`** — 超越 Bun `1.5.0`（`6,165 req/s`，**`1.42x`**）与 Node 24（`4,623 req/s`，**`1.90x`**）
- 三种内存模式：默认 **ARC + 侵入式 Bacon-Rajan `CycleGc`**（`Collection` 维持 `96B`）、**`--strict-acyclic`**（退出码 `2` + 环路径诊断）与零引用计数 **`--no-arc`**
- 编译期 IR 特性裁剪，SQLite / Brotli / Mbed-TLS / nghttp2 按需静态链接

> [!WARNING]
> 当前为 **`v0.2.0-beta.1`** 活跃迭代版本，面向 Windows x64 原生可执行文件编译
> 默认 ARC 通过侵入式 Bacon-Rajan `CycleGc` 自动回收引用环 — 传入 `--strict-acyclic` 可在成环时以退出码 `2` 显式拒绝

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
| `node jex.ts build <file> --fast` | 启用 `-O ReleaseFast` 最高性能档位 |
| `node jex.ts build <file> --strict-acyclic` | 禁用环回收并在成环时以退出码 `2` 报错 |
| `node jex.ts build <file> --no-arc` | 禁用引用计数的无 ARC 模式编译 |
| `node jex.ts build <file> --no-builtin-compat` | 禁用内置 `compat/` 兼容注册表 |
| `node jex.ts build <file> --memory-stats` | 启用退出时内存与容器零泄漏统计 |
| `node jex.ts check <file>` | 仅做前端语法与绑定检查 |
| `node jex.ts emit-zig <file> -o out.zig` | 导出生成的 Zig 源码与裁剪运行时 |
| `node jex.ts clean` | 清理 `.jex/cache` 生成器缓存 |
| `npm run check` | 运行类型检查、格式与全量回归测试 |

退出码：`0` 正常 · `1` 未捕获异常或拒绝 · `2` 不支持操作或严格环检测 · `3` 内存计数不平衡

## 语言与内存

| 能力 | 范围 |
| --- | --- |
| 语法与控制流 | TS 擦除、`let`/`const`/`var`/`using`、解构、展开、模板字面量、`try`/`catch`/`finally` |
| 模块与依赖 | ESM、`tsconfig` `paths`、`node_modules`、静态 CJS/JSON、循环导入、SemVer `compat/` |
| 类与原型 | `class`、`extends Array`/`Map`/`Set`、`#private`、`get`/`set`、`static {}`、`new.target`、`__proto__` |
| 函数与异步 | 词法闭包、递归、`this`/`arguments`、`Promise`、`async`/`await`、生成器 |
| 内存模式 | ARC + `CycleGc`（`96B` `Collection`）· `--strict-acyclic`（环报错）· `--no-arc`（同步只读） |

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

实测环境：`Windows 11 Pro for Workstations (Build 26300) · Intel Core i9-14900KF (24C/32T) · Node.js v24.22.1 · Bun 1.5.0 · Zig 0.16.0`

### 计算与冷启动基准（`node scripts/perf-bench.ts --bun`）

| Benchmark | Node v24.22.1 | Bun 1.5.0 | Jex Fast | vs Node / Bun |
| --- | ---: | ---: | ---: | ---: |
| `cold_boot (noop)` | 36.9 ms | 9.22 ms | 0.011 ms (`694 KB` Small 0.001 ms) | 3355x / 838x |
| `char_scan (40M)` | 115.9 ms | 77.2 ms | 20.1 ms | 5.78x / 3.85x |
| `vec_sra (20M)` | 85.3 ms | 74.3 ms | 17.5 ms | 4.87x / 4.24x |
| `mandelbrot (400x400)` | 10.4 ms | 9.74 ms | 2.251 ms | 4.64x / 4.33x |
| `arr_ops (20M)` | 12.7 ms | 12.3 ms | 3.277 ms | 3.88x / 3.76x |
| `sum_loop (50M)` | 49.6 ms | 54.6 ms | 15.1 ms | 3.29x / 3.62x |
| `fib(38)` | 204.1 ms | 143.8 ms | 63.4 ms | 3.22x / 2.27x |
| `bitwise (30M)` | 87.6 ms | 152.7 ms | 34.2 ms | 2.56x / 4.46x |

### 零修改社区巨头基准（`--no-builtin-compat --fast`，`0B` 泄漏）

| Package | 延迟 / 吞吐 (N / B / J) | Peak RSS (N / B / J) | Size | Modules |
| --- | ---: | ---: | ---: | ---: |
| `@trpc/server@11.37.2` | 2,437 / 3,774 / 4,720 req/s (KA GET+POST) | 94.6 / 50.1 / 9.5 MB | 5.23 MB | 10 |
| `serve-handler@6.1.8` | 440.2 / 325.5 / 281.9 ms (1,951 req/s KA) | 93.5 / 51.1 / 13.0 MB | 4.87 MB | 17 |
| `graphql@17.2.0` | 219.9 / 112.9 / 59.2 ms (2.94 ms 计算) | 79.0 / 35.7 / 10.7 MB | 11.3 MB | 180 |
| `date-fns@4.4.0` | 986.5 / 123.7 / 100.6 ms (5,000 UTC 管线) | 476.2 / 47.2 / 5.4 MB (87.7x / 8.7x) | 2.05 MB | 305 |
| `valibot@1.6.0` | 132.5 / 67.6 / 28.3 ms (5,000 次校验) | 77.1 / 28.6 / 4.9 MB (15.7x / 5.8x) | 1.64 MB | 按需裁剪 |

### 经典保留亮点（`marked@18.4.5`、`yaml@2.9.1`、`hono-conduit-67`）

| Workload | Node v24.22.1 | Bun 1.5.0 | Jex Fast | Notes |
| --- | ---: | ---: | ---: | --- |
| `hono-conduit-67` (32c) | 4,623 req/s | 6,165 req/s | 8,770 req/s | 1.90x / 1.42x，7.18 MB，0B 泄漏 |
| `marked 200x32 KB` | 440.5 ms (454/s) | 688.1 ms (291/s) | 255.3 ms (784/s) | 1.73x / 2.70x 吞吐 |
| `yaml --bench 1` | 5/184.5 ms (74.2 MB) | 8/150.3 ms (23.4 MB) | 2/52.2 ms (7.3 MB) | 10.2x / 3.2x 更低 RSS |

### Web 框架兼容（持久连接 Keep-Alive，`--fast`，`0B` 泄漏）

| 框架 | 模式 | 体积 | 顺序 req/s (N / J) | 32 并发 req/s (N / J) |
| --- | --- | ---: | ---: | ---: |
| `polka@0.5.2` | 零修改 | 2.71 MB | 14281 / 18753 | 34210 / 33828 |
| `hono@4.13.28` | 零修改 | 5.11 MB | 8921 / 13340 | 21613 / 30077 |
| `fastify@5.12.10` | `compat/` | 3.71 MB | 12610 / 17549 | 32838 / 35749 |
| `koa@2.16.4` | `compat/` | 3.38 MB | 13401 / 17193 | 29103 / 34171 |
| `koa@3.3.1` | `compat/` | 3.38 MB | 12427 / 12654 | 26860 / 30743 |
| `express@4.21.2` | `compat/` | 10.35 MB | 9665 / 13796 | 21033 / 26676 |
| `express@5.3.0` | `compat/` | 12.06 MB | 10053 / 9839 | 19522 / 18272 |
| 原生 `node:sqlite` | 零依赖 | 3.97 MB | 12430 / 17163 | 23398 / 37371 |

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
