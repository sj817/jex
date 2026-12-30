# Jex

`JavaScript → Executable` · **`v0.1.0-alpha.59`** · Windows x64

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

> 当前已完成对象紧缩、隐藏类与单态内联缓存、无装箱数值/布尔/位运算、RegExp 栈缓冲与 HTTP 零拷贝热路径优化，尚未实施全量静态对象去装箱与跨模块特化，以下数据不代表最终性能

23 包基准：**15/23** 零修改直编通过，内置 `compat/` 零配置 **22/23** 通过，另含 55 模块 `qs` 与 `@koa/router@13` 零修改直编通过

| 计算基准（`--fast`） | Node 24 计算 | Jex 计算 | 提速 | 端到端（Node / Jex） |
| --- | ---: | ---: | ---: | ---: |
| `fib(38)` | 212.6 ms | 160.0 ms | 1.33x | 320.4 ms / 169.9 ms |
| `mandelbrot (400×400)` | 10.1 ms | 6.6 ms | 1.53x | 117.5 ms / 14.9 ms |
| `sum_loop (50M)` | 51.7 ms | 36.9 ms | 1.40x | 160.6 ms / 46.8 ms |
| `bitwise (30M)` | 92.0 ms | 35.9 ms | 2.56x | 203.0 ms / 45.8 ms |
| `char_scan (40M)` | 120.7 ms | 103.3 ms | 1.17x | 230.7 ms / 114.3 ms |
| `arr_ops (20M)` | 12.6 ms | 103.5 ms | 0.12x | 128.1 ms / 113.2 ms |

| Web 框架 / 应用 | 模式 | 体积 | Node 冷启动 | Jex 冷启动 | 顺序 req/s（Node / Jex） | 并发 req/s（Node / Jex） |
| --- | --- | ---: | ---: | ---: | ---: | ---: |
| `polka@0.5.2` | 零修改 `--fast` | 2.93 MB | 160.9 ms | 18.3 ms | 5549 / 8132 | 9198 / 12311 |
| `hono@4.13.28` | 零修改 `--fast` | 5.20 MB | 198.0 ms | 28.0 ms | 2696 / 4481 | 6026 / 10379 |
| `fastify@5.12.10` | 内置 `compat/` `--fast` | 3.64 MB | 362.7 ms | 21.0 ms | 2861 / 4235 | 5481 / 9880 |
| `koa@2.16.4` | 内置 `compat/` `--fast` | 3.49 MB | 357.3 ms | 29.9 ms | 2472 / 3394 | 4130 / 4776 |
| `koa@3.3.1` | 内置 `compat/` `--fast` | 3.49 MB | 299.4 ms | 26.9 ms | 2696 / 3307 | 3982 / 7157 |
| `express@4.21.2` 全栈 | 内置 `compat/` `--fast` | 11.80 MB | 241.1 ms | 57.6 ms | 2962 / 3218 | 5873 / 8983 |
| `express@5.3.0` 全栈 | 内置 `compat/` `--fast` | 13.33 MB | 247.7 ms | 67.2 ms | 2949 / 2858 | 7302 / 6001 |
| 原生 SQLite API | 零依赖 `--fast` | 4.18 MB | 199.1 ms | 26.9 ms | 4029 / 4666 | 4717 / 7351 |

## 文档

[变更日志](CHANGELOG.md) · [npm 兼容性与基准](docs/npm-compatibility.md) · [路线图](ROADMAP.md) · [开发规范](AGENTS.md) · [贡献指南](CONTRIBUTING.md) · [组件清单](COMPONENTS.md)
