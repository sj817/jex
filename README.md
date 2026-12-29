# Jex

`JavaScript → Executable` · **`v0.1.0-alpha.51`** · Windows x64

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
| 语法与控制流 | TS 擦除、`let`/`const`/`var`/`using`、解构展开、模板字面量、`try`/`catch`/`finally` |
| 模块与依赖 | ESM、`tsconfig` `paths`、`node_modules`、静态 CJS/JSON、循环导入、内置 `compat/` 与 `jex.compat.json` |
| 类与原型 | `class`、`#private`、`get`/`set`、`static {}`、计算与 Symbol 成员、ES5 构造、`{ __proto__ }` |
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
| `node:fs` / `promises` | 🟡 | `--no-arc` 缺异步、流、`watch` 与部分 FD 读取 |
| `node:process` | 🟡 | 缺 `binding()`、`dlopen()` |
| `node:child_process` | 🟡 | 缺 `detached`、句柄传递、多 FD `stdio` |
| `node:worker_threads` | 🟡 | 缺 `new Worker()`、`transferList` |
| `node:async_hooks` | 🟡 | 缺 `AsyncResource`、`createHook()` |
| `node:stream` / `web` | 🟡 | 缺精细背压 |
| `node:timers` | 🟡 | 缺 `Timeout` 方法（`.ref()`/`.unref()`） |
| `node:http` | 🟡 | 客户端缺连接池复用与流式上传 |
| `node:http2` | 🟡 | 缺 Server Push |
| `node:net` | 🟡 | 缺 Unix Domain Socket |
| `node:crypto` | 🟡 | 缺 `parsePKCS12` |
| `node:sqlite` | 🟡 | 仅 `node:` 前缀，缺 `backup()`、Session、自定义函数 |
| `node:module` | 🟡 | 缺 `Module._extensions`、动态 `createRequire`、Loader 钩子 |
| `node:tty` | 🟡 | 缺 `ReadStream`、`WriteStream` |
| `node:test` / `reporters` | 🟡 | 仅 `node:` 前缀，缺并发执行模式 |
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
| `Error`（9 种标准子类） | 🟡 | 缺 V8 专属 `Error.prepareStackTrace` `CallSite` |
| `eval` / `new Function` | ❌ | 依赖运行期动态编译，Jex 不嵌入 JS 引擎 |
| 动态 `require()` / `import()` | ❌ | 模块依赖需在构建期静态解析与链接 |
| 原生 `.node` 插件 | ❌ | 依赖 V8/N-API 动态加载，与静态产物模型冲突 |
| `SharedArrayBuffer` / `Atomics` | ❌ | 依赖多线程共享内存，当前为单线程运行时 |
| `WeakRef` / `FinalizationRegistry` | ❌ | 依赖追踪式 GC 终结语义，Jex 不使用追踪式 GC |
| ARC 强引用闭环 | ❌ | 无追踪式 GC，触发环检测拒绝，可用 `jex.compat.json` 解环 |
| 装饰器 / TS 参数属性 / 稀疏数组 / 自定义 thenable | ❌ | 暂未实现对应语法或动态协议 |

## 实测基准

> 当前已完成首期原生 `f64` 与事件循环唤醒优化，尚未实施定长对象布局与全量 ARC 冗余消除，以下数据不代表最终性能

16 包基准：**11/16** 零修改直编通过，内置 `compat/` 零配置 **13/16** 通过，另含 55 模块 `qs` 零修改直编通过

| 计算基准（`--fast`） | Node 24 计算 | Jex 计算 | 提速 | 端到端（Node / Jex） |
| --- | ---: | ---: | ---: | ---: |
| `fib(38)` | 516.8 ms | 163.3 ms | 3.2x | 1825.6 ms / 197.3 ms |
| `mandelbrot (400×400)` | 18.8 ms | 6.6 ms | 2.9x | 417.3 ms / 19.7 ms |
| `sum_loop (50M)` | 65.1 ms | 42.7 ms | 1.5x | 428.3 ms / 72.6 ms |

| Web 框架 / 应用 | 模式 | 体积 | Node 冷启动 | Jex 冷启动 | 顺序 req/s（Node / Jex） | 并发 req/s（Node / Jex） |
| --- | --- | ---: | ---: | ---: | ---: | ---: |
| `polka@0.5.2` | 零修改 `--fast` | 3.20 MB | 292.9 ms | 23.9 ms | 2468 / 5008 | 3368 / 9924 |
| `hono@4.13.28` | 零修改 `--fast` | 6.05 MB | 281.4 ms | 57.9 ms | 1110 / 1955 | 1881 / 2433 |
| `express@5.3.0` 全栈 | 内置 `compat/` | 8.11 MB | 316.6 ms | 98.2 ms | 2542 / 1316 | 5535 / 1492 |
| 原生 SQLite API | 零依赖 `--fast` | 4.20 MB | 844.2 ms | 276.7 ms | 125 / 127 | 201 / 593 |

## 文档

[变更日志](CHANGELOG.md) · [npm 兼容性与基准](docs/npm-compatibility.md) · [路线图](ROADMAP.md) · [开发规范](AGENTS.md) · [贡献指南](CONTRIBUTING.md) · [组件清单](COMPONENTS.md)
