# Jex

`JavaScript → Executable` · **`v0.1.0-alpha.65`** · Windows x64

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

31 包基准：**23/31** 零修改直编通过（含 641 模块 `lodash-es`、73 模块 `yaml`、55 模块 `qs`、`cors`、`lru-cache`、`p-limit`），配合内置 `compat/` 全量 **31/31** 0 泄漏

| 计算基准（`--fast`） | Node 24 计算 | Jex 计算 | 提速 | 端到端（Node / Jex） |
| --- | ---: | ---: | ---: | ---: |
| `cold_boot (noop)` | 35.2 ms | 0.005 ms | 7031.40x | 114.5 ms / 8.2 ms |
| `fib(38)` | 212.2 ms | 108.5 ms | 1.96x | 341.2 ms / 120.2 ms |
| `mandelbrot (400×400)` | 9.570 ms | 6.533 ms | 1.46x | 136.9 ms / 15.8 ms |
| `sum_loop (50M)` | 50.4 ms | 36.2 ms | 1.39x | 186.5 ms / 57.5 ms |
| `bitwise (30M)` | 89.9 ms | 35.3 ms | 2.55x | 247.9 ms / 44.6 ms |
| `char_scan (40M)` | 120.5 ms | 49.3 ms | 2.44x | 243.1 ms / 61.6 ms |
| `arr_ops (20M)` | 13.7 ms | 10.1 ms | 1.36x | 135.4 ms / 18.5 ms |
| `vec_sra (20M)` | 84.7 ms | 17.8 ms | 4.76x | 209.1 ms / 26.9 ms |

| Web 框架 / 应用 | 模式 | 体积 | 内部 Boot（Node / Jex） | 冷启动（Node / Jex） | Keep-Alive 顺序 req/s（Node / Jex） | 32 并发 req/s（Node / Jex） |
| --- | --- | ---: | ---: | ---: | ---: | ---: |
| `polka@0.5.2` | 零修改 `--fast` | 2.71 MB | 74.11 ms / 6.19 ms | 181.2 ms / 49.5 ms | 11504 / 16767 | 34346 / 39128 |
| `hono@4.13.28` | 零修改 `--fast` | 5.11 MB | 89.14 ms / 1.81 ms | 225.9 ms / 63.7 ms | 8537 / 13357 | 21183 / 27212 |
| `fastify@5.12.10` | 内置 `compat/` `--fast` | 3.71 MB | 193.18 ms / 2.78 ms | 346.8 ms / 63.1 ms | 12991 / 13071 | 31807 / 30427 |
| `koa@2.16.4` | 内置 `compat/` `--fast` | 3.38 MB | 122.73 ms / 2.80 ms | 270.7 ms / 57.4 ms | 14019 / 16698 | 29004 / 33350 |
| `koa@3.3.1` | 内置 `compat/` `--fast` | 3.38 MB | 109.97 ms / 3.20 ms | 266.0 ms / 51.7 ms | 12497 / 16575 | 27013 / 33490 |
| `express@4.21.2` 全栈 | 内置 `compat/` `--fast` | 10.35 MB | 153.03 ms / 10.47 ms | 291.5 ms / 79.1 ms | 8806 / 11935 | 20189 / 25648 |
| `express@5.3.0` 全栈 | 内置 `compat/` `--fast` | 12.06 MB | 131.45 ms / 14.86 ms | 288.2 ms / 110.7 ms | 10744 / 9601 | 18563 / 18557 |
| 原生 SQLite API | 零依赖 `--fast` | 3.97 MB | - | 211.0 ms / 186.1 ms | 12967 / 18312 | 26362 / 38081 |

## 文档

[变更日志](CHANGELOG.md) · [npm 兼容性与基准](docs/npm-compatibility.md) · [路线图](ROADMAP.md) · [开发规范](AGENTS.md) · [贡献指南](CONTRIBUTING.md) · [组件清单](COMPONENTS.md)
