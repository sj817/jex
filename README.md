# Jex

`JavaScript → Executable` · **`v0.1.0-alpha.67`** · Windows x64

将 TypeScript / JavaScript 提前编译（AOT）为独立原生机器码可执行文件

- 基于 Oxc + Zig 0.16.0，产物不含 V8、JS 引擎、字节码解释器或 JIT
- 无追踪式 GC，支持默认 ARC 与 `--no-arc` 双内存模式
- 编译期按 IR 特性裁剪运行时，SQLite / Brotli / Mbed-TLS / nghttp2 按需静态链接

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
| `node jex.ts build <file> --fast` | 启用 `-O ReleaseFast` 最高性能编译档位 |
| `node jex.ts build <file> --no-arc` | 禁用引用计数的无 ARC 模式编译 |
| `node jex.ts build <file> --no-builtin-compat` | 禁用内置 `compat/` 社区兼容注册表 |
| `node jex.ts build <file> --memory-stats` | 启用退出时内存与容器零泄漏统计 |
| `node jex.ts check <file>` | 仅做前端语法与绑定检查 |
| `node jex.ts emit-zig <file> -o out.zig` | 导出生成的 Zig 源码与裁剪后运行时 |
| `node jex.ts clean` | 清理 `.jex/cache` 生成器缓存 |
| `npm run check` | 运行类型检查、格式与全量回归测试 |

退出码：`1` 未捕获异常或未处理拒绝，`2` 不支持操作或 ARC 环检测，`3` 内存计数不平衡

## 语言与内存

| 能力 | 范围 |
| --- | --- |
| 语法与控制流 | TS 擦除、`let`/`const`/`var`/`using`、解构与解构赋值、展开、模板字面量、`typeof` 静态折叠、`try`/`catch`/`finally` |
| 模块与依赖 | ESM、`tsconfig` `paths`、`node_modules`、静态 CJS/JSON、循环导入、内置多版本 SemVer `compat/` 与 `jex.compat.json` |
| 类与原型 | `class`、`class extends Array`、`#private`、`get`/`set`、`static {}`、`new.target`、`Cls.prototype`/`inst.constructor`、一等类方法、ES5 构造、`{ __proto__ }` |
| 函数与异步 | 词法闭包、自引用与互递归、`this`/`arguments`、`Promise`、`async`/`await`、生成器 |
| 内存模式 | 默认 ARC 支持共享可变与环检测，`--no-arc` 禁用引用计数并限制同步只读子集 |

## Node.js API 兼容

### 内置模块

| 模块 | 兼容情况 | 备注 |
| --- | :---: | --- |
| `node:path` / `posix` / `win32` | ✅ | |
| `node:os` | ✅ | |
| `node:buffer` | ✅ | |
| `node:string_decoder` | ✅ | |
| `node:zlib` | ✅ | |
| `node:url` | ✅ | |
| `node:querystring` | ✅ | |
| `node:punycode` | ✅ | |
| `node:dns` / `promises` | ✅ | |
| `node:tls` | ✅ | |
| `node:https` | ✅ | |
| `node:readline` / `promises` | ✅ | |
| `node:stream/promises` / `consumers` | ✅ | |
| `node:timers/promises` | ✅ | |
| `node:assert` / `strict` | ✅ | |
| `node:util` / `types` / `sys` | ✅ | |
| `node:console` | ✅ | |
| `node:constants` | ✅ | |
| `node:perf_hooks` | ✅ | |
| `node:diagnostics_channel` | ✅ | |
| `node:v8` | ✅ | |
| `node:events` | ✅ | |
| `node:dgram` | ✅ | |
| `node:timers` | ✅ | |
| `node:async_hooks` | ✅ | |
| `node:net` | ✅ | |
| `node:sqlite` | ✅ | |
| `node:tty` | ✅ | |
| `node:stream` / `web` | ✅ | |
| `node:http` | ✅ | |
| `node:http2` | ✅ | |
| `node:crypto` | ✅ | |
| `node:test` / `reporters` | ✅ | |
| `node:fs` / `promises` | ✅ | |
| `node:process` | ✅ | |
| `node:child_process` | ✅ | |
| `node:worker_threads` | ✅ | |
| `node:module` | ✅ | |
| `node:cluster` | ❌ | 依赖多进程句柄共享，与单进程原生 AOT 模型冲突 |
| `node:vm` | ❌ | 依赖运行期动态执行，Jex 不嵌入 JS 引擎 |
| `node:inspector` | ❌ | 依赖 V8 调试协议，Jex 不依赖 V8 |
| `node:repl` | ❌ | 依赖运行期解释求值，Jex 为静态 AOT 编译 |
| `node:domain` | ❌ | Node.js 官方已废弃，请改用 `node:async_hooks` |
| `node:trace_events` | ❌ | 依赖 V8 内部追踪管线 |
| `node:wasi` | ❌ | 依赖 WebAssembly 引擎，暂未接入 WASM 运行时 |

### 全局与 Web API

| API | 兼容情况 | 备注 |
| --- | :---: | --- |
| `Object`、`Array`、`String`、`Number`、`Math`、`BigInt`、`Symbol`、`Date`、`JSON`、`RegExp` | ✅ | |
| `Map`、`Set`、`WeakMap`、`WeakSet`、`Proxy`、`Reflect`、`Iterator`、`DisposableStack` | ✅ | |
| `ArrayBuffer`、`DataView`、12 种 `TypedArray`、`Buffer`、`TextEncoder`/`TextDecoder`、`atob`/`btoa` | ✅ | |
| `fetch`、`Headers`/`Request`/`Response`、`FormData`、`Blob`/`File`、`URL`/`URLPattern`、`WebSocket`、Web Streams | ✅ | |
| `Promise`、`queueMicrotask`、定时器、`Event`/`EventTarget`、`AbortController`、`MessageChannel`/`BroadcastChannel` | ✅ | |
| `Intl`、`crypto.subtle`、`performance`、`console`、`process`、`structuredClone`、`globalThis`、`navigator` | ✅ | |
| `Error`（9 种标准子类、`Error.prepareStackTrace` `CallSite`） | ✅ | |
| `eval` / `new Function` | ❌ | 依赖运行期动态编译，Jex 不嵌入 JS 引擎 |
| 动态 JS 执行式 `require()` / `import()` | ❌ | 静态 AOT 编译不嵌入 JS 引擎，运行时 `createRequire` 支持内置/JSON/自定义扩展与 N-API `.node` |
| V8 C++ 原生插件 | ❌ | 依赖 V8 内部 C++ ABI，原生插件请使用 N-API `.node`（`process.dlopen` 已支持） |
| `SharedArrayBuffer` / `Atomics` | ❌ | 依赖多线程共享内存，当前为单线程运行时 |
| `WeakRef` / `FinalizationRegistry` | ❌ | 依赖追踪式 GC 终结语义，Jex 不使用追踪式 GC |
| ARC 强引用闭环 | ❌ | 无追踪式 GC，触发成环属性路径诊断拒绝，可用 `jex.compat.json` 多版本规则解环 |
| 装饰器 / TS 参数属性 / 自定义 thenable | ❌ | 暂未实现对应语法或动态协议 |

## 实测基准

> 当前已完成非阻塞 `WSAPoll`/`poll` HTTP/1.1 引擎、HTTP 对象与缓冲池化、`pollWait` 栈缓冲、状态行常量快路径、Express 4/5 零正则路由及 Koa/Fastify 热路径精简，结合 IR 小函数内联、SRA/SoA、16 槽位内联对象池、`DefineIC` 与直接 C 寄存器传参 ABI；Web 基准表为持久连接 Keep-Alive 顺序与 32 并发 `req/s`（含 `--memory-stats`），以下数据基于当前空载宿主实测，不代表最终性能

31 包基准：**23/31** 零修改直编通过（含 641 模块 `lodash-es`、73 模块 `yaml`、55 模块 `qs`、`cors`、`lru-cache`、`p-limit`），配合内置 `compat/` 全量 **31/31** 0 泄漏；全量回归 **454** 项测试用例 + **249** 项无效源码 / **273** 项 no-ARC 写入 / **87** 项运行期拒绝 / **10** 项未捕获异常全部 0 泄漏通过（`FIB_ZIG_LINES = 5980`）

多模块 TS/CLI 端到端基准（`marked@18.4.5`）：16 模块原生 TS 源码 `--no-builtin-compat` 直编 `53.67s` / `4.63 MB`；默认无环桥接 CLI `42.99s` / `3.76 MB`，`128 KB` GFM 校验 `PASS (0B 167/167)`

| 多模块 CLI（`marked@18.4.5`, `--fast`） | `--version` (ms) | `4 KB` CLI (ms) | `128 KB` CLI (ms / MB/s) | 批处理 `200×32KB` (ms / MB/s / docs/s) |
| --- | ---: | ---: | ---: | ---: |
| Node 24 | 112.6 | 125.0 | 156.2 (0.80 MB/s) | 439.4 (14.22 MB/s, 455 docs/s) |
| Jex Native (`--fast`) | 35.7 | 36.6 | 38.5 (3.25 MB/s) | 357.2 (17.50 MB/s, 560 docs/s) |

| 分层后端（`hono-conduit-67`, 15 模块 Hono + Zod + SQLite + Crypto） | 体积 | 冷启动 (ms) | Keep-Alive 顺序 req/s | 32 并发 req/s |
| --- | ---: | ---: | ---: | ---: |
| Node 24 | - | 280.2 | 2203 | 2483 |
| Jex Native (`--fast`, 44 模块, `0B 5710/5710`) | 8.13 MB | 69.4 | 3381 | 4648 |

| 计算基准（`--fast`） | Node 24 计算 | Jex 计算 | 提速 | 端到端（Node / Jex） |
| --- | ---: | ---: | ---: | ---: |
| `cold_boot (noop)` | 37.5 ms | 0.005 ms | 7496.60x | 118.8 ms / 13.8 ms |
| `fib(38)` | 211.1 ms | 119.5 ms | 1.77x | 350.9 ms / 129.9 ms |
| `mandelbrot (400×400)` | 10.3 ms | 6.457 ms | 1.59x | 147.9 ms / 15.6 ms |
| `sum_loop (50M)` | 50.6 ms | 36.6 ms | 1.38x | 174.7 ms / 46.6 ms |
| `bitwise (30M)` | 91.3 ms | 35.0 ms | 2.61x | 211.7 ms / 54.5 ms |
| `char_scan (40M)` | 119.8 ms | 49.7 ms | 2.41x | 250.6 ms / 58.4 ms |
| `arr_ops (20M)` | 13.1 ms | 10.1 ms | 1.30x | 155.3 ms / 19.3 ms |
| `vec_sra (20M)` | 83.0 ms | 17.7 ms | 4.68x | 201.8 ms / 33.6 ms |

| Web 框架 / 应用 | 模式 | 体积 | 内部 Boot（Node / Jex） | 冷启动（Node / Jex） | Keep-Alive 顺序 req/s（Node / Jex） | 32 并发 req/s（Node / Jex） |
| --- | --- | ---: | ---: | ---: | ---: | ---: |
| `polka@0.5.2` | 零修改 `--fast` | 2.71 MB | 62.80 ms / 2.06 ms | 209.9 ms / 47.6 ms | 14281 / 18753 | 34210 / 33828 |
| `hono@4.13.28` | 零修改 `--fast` | 5.11 MB | 91.91 ms / 2.57 ms | 225.9 ms / 48.6 ms | 8921 / 13340 | 21613 / 30077 |
| `fastify@5.12.10` | 内置 `compat/` `--fast` | 3.71 MB | 237.80 ms / 3.27 ms | 412.8 ms / 50.2 ms | 12610 / 17549 | 32838 / 35749 |
| `koa@2.16.4` | 内置 `compat/` `--fast` | 3.38 MB | 118.76 ms / 3.31 ms | 272.2 ms / 76.0 ms | 13401 / 17193 | 29103 / 34171 |
| `koa@3.3.1` | 内置 `compat/` `--fast` | 3.38 MB | 116.36 ms / 2.86 ms | 248.4 ms / 47.7 ms | 12427 / 12654 | 26860 / 30743 |
| `express@4.21.2` 全栈 | 内置 `compat/` `--fast` | 10.35 MB | 144.37 ms / 11.10 ms | 289.1 ms / 83.8 ms | 9665 / 13796 | 21033 / 26676 |
| `express@5.3.0` 全栈 | 内置 `compat/` `--fast` | 12.06 MB | 140.68 ms / 16.64 ms | 301.2 ms / 93.6 ms | 10053 / 9839 | 19522 / 18272 |
| 原生 SQLite API | 零依赖 `--fast` | 3.97 MB | - | 229.1 ms / 179.2 ms | 12430 / 17163 | 23398 / 37371 |

## 文档

[变更日志](CHANGELOG.md) · [npm 兼容性与基准](docs/npm-compatibility.md) · [路线图](ROADMAP.md) · [开发规范](AGENTS.md) · [贡献指南](CONTRIBUTING.md) · [组件清单](COMPONENTS.md)
