# Jex

`JavaScript → Executable` · **`v0.1.0-alpha.50`** · Windows x64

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
| `node:fs` / `promises` | 🟡 | `--no-arc` 缺异步、流、`watch` 与部分 FD 读取 |
| `node:process` | 🟡 | 缺 `binding()`、`dlopen()` |
| `node:child_process` | 🟡 | 缺 `detached`、句柄传递、多 FD `stdio` |
| `node:worker_threads` | 🟡 | 缺 `new Worker()`、`transferList` |
| `node:async_hooks` | 🟡 | 缺 `AsyncResource`、`createHook()` |
| `node:stream` / `web` | 🟡 | 缺精细背压、`cork()`/`uncork()`、BYOB reader |
| `node:events` | 🟡 | 缺 `Symbol` 事件名、`newListener`/`removeListener` |
| `node:timers` | 🟡 | 缺 `Timeout` 方法（`.ref()`/`.unref()`） |
| `node:http` | 🟡 | 缺连接池复用与流式上传 |
| `node:http2` | 🟡 | 缺 Server Push |
| `node:net` | 🟡 | 缺 Unix Domain Socket |
| `node:dgram` | 🟡 | 缺组播与广播 |
| `node:crypto` | 🟡 | 缺 WebCrypto RSA、`parsePKCS12` |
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
| `Object`、`Array`、`String`、`Number`、`Math`、`BigInt`、`Symbol`、`Date`、`JSON` | ✅ | |
| `Map`、`Set`、`WeakMap`、`WeakSet`、`Proxy`、`Reflect`、`Iterator`、`DisposableStack` | ✅ | |
| `ArrayBuffer`、`DataView`、12 种 `TypedArray`、`Buffer`、`TextEncoder`/`TextDecoder`、`atob`/`btoa` | ✅ | |
| `fetch`、`Headers`/`Request`/`Response`、`FormData`、`Blob`/`File`、`URL`/`URLPattern`、`WebSocket`、Web Streams | ✅ | |
| `Promise`、`queueMicrotask`、定时器、`Event`/`EventTarget`、`AbortController`、`MessageChannel`/`BroadcastChannel` | ✅ | |
| `Intl`、`crypto.subtle`、`performance`、`console`、`process`、`structuredClone`、`globalThis`、`navigator` | ✅ | |
| `RegExp` | 🟡 | 缺 `d`/`v` 标志 |
| `Error`（9 种标准子类） | 🟡 | 缺 V8 专属 `Error.prepareStackTrace` `CallSite` |
| `eval` / `new Function` | ❌ | 依赖运行期动态编译，Jex 不嵌入 JS 引擎 |
| 动态 `require()` / `import()` | ❌ | 模块依赖需在构建期静态解析与链接 |
| 原生 `.node` 插件 | ❌ | 依赖 V8/N-API 动态加载，与静态产物模型冲突 |
| `SharedArrayBuffer` / `Atomics` | ❌ | 依赖多线程共享内存，当前为单线程运行时 |
| `WeakRef` / `FinalizationRegistry` | ❌ | 依赖追踪式 GC 终结语义，Jex 不使用追踪式 GC |
| ARC 强引用闭环 | ❌ | 无追踪式 GC，触发环检测拒绝，可用 `jex.compat.json` 解环 |
| 装饰器 / TS 参数属性 / 稀疏数组 / 自定义 thenable | ❌ | 暂未实现对应语法或动态协议 |

## 实测基准

> 当前尚未实施静态类型原生化、定长对象布局与 ARC 冗余消除优化，以下数据仅为功能兼容阶段实测，不代表最终性能

16 包基准：**11/16** 零修改直编通过，内置 `compat/` 零配置 **13/16** 通过，另含 55 模块 `qs` 零修改直编通过

| Web 框架 / 应用 | 版本 | 模式 | 模块 | 体积 | Node 24 | 原生 EXE | 提速 |
| --- | --- | --- | ---: | ---: | ---: | ---: | ---: |
| `hono` | 4.13.28 | 零修改直编 | 27 | 3.22 MB | 231.1 ms | 108.8 ms | 2.1x |
| `polka` | 0.5.2 | 零修改直编 | 6 | 1.68 MB | 185.4 ms | 63.5 ms | 2.9x |
| `express` 全栈 | 5.3.0 | 内置 `compat/` 零配置 | 145 | 8.17 MB | 516.1 ms | 356.8 ms | 1.4x |
| 原生 SQLite API | - | 零依赖原生 | 1 | 2.83 MB | 449.2 ms | 397.9 ms | 1.1x |

## 文档

[变更日志](CHANGELOG.md) · [npm 兼容性与基准](docs/npm-compatibility.md) · [路线图](ROADMAP.md) · [开发规范](AGENTS.md) · [贡献指南](CONTRIBUTING.md) · [组件清单](COMPONENTS.md)
