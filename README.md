# Jex

`JavaScript → Executable` · **`v0.1.0-alpha.64`** · Windows x64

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

> 当前已完成 IR 小函数内联、标量替换（SRA）与结构体数组（SoA）拆解、16 槽位内联对象池、`DefineIC` 构造属性定义缓存、`inst_cap_hint` 实例预分配与栈上 `JSON.parse` 构造，结合直接 C 寄存器传参 ABI、零拷贝子串共享、异步 HTTP 微任务即时排水与 16 工人连接线程池，以下数据基于当前空载宿主实测，不代表最终性能

31 包基准：**23/31** 零修改直编通过（含 641 模块 `lodash-es`、73 模块 `yaml`、55 模块 `qs`、`cors`、`lru-cache`、`p-limit`），配合内置 `compat/` 全量 **31/31** 0 泄漏

| 计算基准（`--fast`） | Node 24 计算 | Jex 计算 | 提速 | 端到端（Node / Jex） |
| --- | ---: | ---: | ---: | ---: |
| `cold_boot (noop)` | 44.9 ms | 0.007 ms | 6414.43x | 133.0 ms / 9.6 ms |
| `fib(38)` | 235.3 ms | 111.0 ms | 2.12x | 403.7 ms / 122.0 ms |
| `mandelbrot (400×400)` | 10.9 ms | 7.488 ms | 1.45x | 150.4 ms / 21.8 ms |
| `sum_loop (50M)` | 52.9 ms | 38.1 ms | 1.39x | 203.5 ms / 49.1 ms |
| `bitwise (30M)` | 97.5 ms | 36.3 ms | 2.69x | 314.3 ms / 51.2 ms |
| `char_scan (40M)` | 133.9 ms | 49.1 ms | 2.73x | 324.3 ms / 58.7 ms |
| `arr_ops (20M)` | 13.6 ms | 10.7 ms | 1.27x | 141.7 ms / 20.0 ms |
| `vec_sra (20M)` | 87.6 ms | 18.2 ms | 4.82x | 225.2 ms / 29.3 ms |

| Web 框架 / 应用 | 模式 | 体积 | 内部 Boot（Node / Jex） | 冷启动（Node / Jex） | 顺序 req/s（Node / Jex） | 并发 req/s（Node / Jex） |
| --- | --- | ---: | ---: | ---: | ---: | ---: |
| `polka@0.5.2` | 零修改 `--fast` | 2.69 MB | 80.94 ms / 0.56 ms | 298.4 ms / 19.8 ms | 3710 / 4689 | 6078 / 7423 |
| `hono@4.13.28` | 零修改 `--fast` | 5.09 MB | 256.61 ms / 0.68 ms | 233.5 ms / 72.0 ms | 1253 / 2743 | 2764 / 6627 |
| `fastify@5.12.10` | 内置 `compat/` `--fast` | 3.50 MB | 214.49 ms / 0.89 ms | 507.8 ms / 21.1 ms | 3617 / 4281 | 4776 / 5209 |
| `koa@2.16.4` | 内置 `compat/` `--fast` | 3.32 MB | 106.59 ms / 0.94 ms | 252.3 ms / 22.0 ms | 3591 / 4385 | 7591 / 8915 |
| `koa@3.3.1` | 内置 `compat/` `--fast` | 3.32 MB | 99.85 ms / 1.84 ms | 262.1 ms / 18.7 ms | 3132 / 4735 | 5137 / 8058 |
| `express@4.21.2` 全栈 | 内置 `compat/` `--fast` | 10.02 MB | 121.86 ms / 8.31 ms | 259.5 ms / 50.7 ms | 2898 / 2745 | 6651 / 6963 |
| `express@5.3.0` 全栈 | 内置 `compat/` `--fast` | 11.81 MB | 151.79 ms / 10.62 ms | 273.3 ms / 59.4 ms | 2247 / 2951 | 3283 / 7146 |
| 原生 SQLite API | 零依赖 `--fast` | 3.96 MB | - | 237.7 ms / 44.0 ms | 3261 / 5745 | 7214 / 5473 |

## 文档

[变更日志](CHANGELOG.md) · [npm 兼容性与基准](docs/npm-compatibility.md) · [路线图](ROADMAP.md) · [开发规范](AGENTS.md) · [贡献指南](CONTRIBUTING.md) · [组件清单](COMPONENTS.md)
