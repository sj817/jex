[English](./README.md) | 简体中文

# Jex

`TypeScript / JavaScript → Zig 0.16.0 → Native x64 Executable` · **`v0.2.0-beta.1`**

基于 Oxc + Zig 0.16.0 的 AOT 原生编译器 — 不含 V8、字节码解释器、JIT 与追踪式 GC

- **`677 KB`** 独立二进制 · **`0.008 ms`** 计算冷启动 · **8/8** 计算基准全满贯快于 Node.js `v24.22.1` **`2.54x–4839x`**
- 真实 npm 包物理内存低 **`5x–10x`**（`yaml@2.9.1`：`7.3 MB` vs `70.8 MB`）
- 双内存模式：默认确定性无环 **ARC** 与零引用计数 **`--no-arc`**
- 编译期 IR 特性裁剪，SQLite / Brotli / Mbed-TLS / nghttp2 按需静态链接

> [!WARNING]
> 当前为 **`v0.2.0-beta.1`** 活跃迭代版本，面向 Windows x64 原生可执行文件编译
> 默认采用确定性无环 ARC — 循环强引用对象图以退出码 `2` 显式拒绝并输出路径诊断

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
| `node jex.ts build <file> --no-arc` | 禁用引用计数的无 ARC 模式编译 |
| `node jex.ts build <file> --no-builtin-compat` | 禁用内置 `compat/` 兼容注册表 |
| `node jex.ts build <file> --memory-stats` | 启用退出时内存与容器零泄漏统计 |
| `node jex.ts check <file>` | 仅做前端语法与绑定检查 |
| `node jex.ts emit-zig <file> -o out.zig` | 导出生成的 Zig 源码与裁剪运行时 |
| `node jex.ts clean` | 清理 `.jex/cache` 生成器缓存 |
| `npm run check` | 运行类型检查、格式与全量回归测试 |

退出码：`0` 正常 · `1` 未捕获异常或拒绝 · `2` 不支持操作或 ARC 环检测 · `3` 内存计数不平衡

## 语言与内存

| 能力 | 范围 |
| --- | --- |
| 语法与控制流 | TS 擦除、`let`/`const`/`var`/`using`、解构、展开、模板字面量、`try`/`catch`/`finally` |
| 模块与依赖 | ESM、`tsconfig` `paths`、`node_modules`、静态 CJS/JSON、循环导入、SemVer `compat/` |
| 类与原型 | `class`、`extends Array`、`#private`、`get`/`set`、`static {}`、`new.target`、`__proto__` |
| 函数与异步 | 词法闭包、递归、`this`/`arguments`、`Promise`、`async`/`await`、生成器 |
| 内存模式 | 默认 ARC（共享可变 + 环检测）· `--no-arc`（零引用计数，同步只读子集） |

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
| ARC 强引用闭环 | ❌ | 触发成环路径诊断拒绝（退出码 `2`） |
| 装饰器 / 参数属性 / 自定义 thenable | ❌ | 暂未实现对应语法或协议 |

## 实测基准

实测环境：`Windows 11 Pro for Workstations (Build 26300) · Intel Core i9-14900KF (24C/32T) · Node.js v24.22.1 · Zig 0.16.0`

### 计算基准（`scripts/perf-bench.ts`，8/8 `0B` 泄漏）

| 基准项 | Node v24.22.1 | Jex Small | Jex Fast | 提速 |
| --- | ---: | ---: | ---: | ---: |
| `cold_boot (noop)` | 38.7 ms | 0.001 ms | 0.008 ms | 4839.6x (677/804 KB) |
| `char_scan (40M)` | 115.4 ms | 38.3 ms | 22.6 ms | 5.11x |
| `vec_sra (20M)` | 82.9 ms | 20.6 ms | 17.1 ms | 4.84x |
| `mandelbrot (400x400)` | 8.73 ms | 2.29 ms | 2.25 ms | 3.87x |
| `arr_ops (20M)` | 12.3 ms | 5.17 ms | 3.25 ms | 3.79x |
| `sum_loop (50M)` | 49.2 ms | 15.1 ms | 15.1 ms | 3.26x |
| `fib(38)` | 204.8 ms | 75.4 ms | 62.2 ms | 3.30x |
| `bitwise (30M)` | 87.4 ms | 34.3 ms | 34.2 ms | 2.55x |

### 真实 CLI 与包基准（`marked@18.4.5` & `yaml@2.9.1`，`0B` 泄漏）

| 工作负载 | Node v24.22.1 | Jex v0.2.0-beta.1 | 对比 |
| --- | ---: | ---: | ---: |
| `marked@18.4.5 --version` | 119.8 ms | 37.8 ms | 3.17x |
| `marked@18.4.5 4 KB CLI` | 135.5 ms | 41.8 ms | 3.24x |
| `marked@18.4.5 128 KB CLI` | 151.9 ms (0.82 MB/s) | 44.9 ms (2.78 MB/s) | 3.38x |
| `marked@18.4.5 200x32 KB` | 372.1 ms (537 docs/s) | 233.4 ms (857 docs/s) | 1.59x |
| `yaml@2.9.1 --bench 1 (wall)` | 147.1 ms (70.8 MB RSS) | 25.5 ms (7.3 MB RSS) | 5.78x · 内存低 9.7x |
| `yaml@2.9.1 --bench 50 (wall)` | 172.4 ms (77.7 MB RSS) | 39.9 ms (7.7 MB RSS) | 4.32x · 16 vs 17 ms |
| `yaml@2.9.1 --bench 1000` | 144/295.7 ms (81.7 MB) | 299/323.3 ms (16.4 MB) | 内存低 5.0x |

### 分层后端（`hono-conduit-67`，15 模块 Hono + Zod + SQLite + Crypto）

| 目标 | 体积 | 冷启动 | 顺序 Keep-Alive | 32 并发 req/s |
| --- | ---: | ---: | ---: | ---: |
| Node 24 | - | 280.2 ms | 2203 | 2483 |
| Jex Fast（44 模块，`0B`） | 8.13 MB | 69.4 ms | 3381 | 4648 |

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

## 文档

[变更日志](CHANGELOG.md) · [npm 兼容性与基准](docs/npm-compatibility.md) · [路线图](ROADMAP.md) · [开发规范](AGENTS.md) · [贡献指南](CONTRIBUTING.md) · [组件清单](COMPONENTS.md)
