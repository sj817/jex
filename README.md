# Jex — JavaScript → Executable

> **`v0.1.0-alpha.49`** · Windows x64 本地预览 · Oxc + Zig AOT 原生编译器

Jex 将 TypeScript / JavaScript 项目**提前编译（AOT）为独立的原生机器码可执行文件**。用户拿到产物即可直接运行，无需安装 Node.js 或携带源码：

- **真正的前置原生编译**：构建期通过 `oxc-parser` / `oxc-resolver` 解析并静态链接模块，再由 **Zig 0.16.0** 生成并编译原生二进制；产物**不含 V8、不含 JS 引擎、不含字节码解释器、不含 JIT**。
- **无追踪式 GC 双内存模式**：默认采用单线程 **ARC（引用计数 + 写时子图循环检测）**，同时保留 **`--no-arc`**（无引用计数、借用/复制/转移所有权）模式，支持 `--memory-stats` 验证零泄漏退出。
- **自动裁剪与按需原生链接**：编译期裁剪不可达顶层函数，并基于 IR 特性标志按需嵌入 Zig 运行时子系统；SQLite 3.49.1、Brotli 1.1.0、Mbed-TLS 3.6.3、nghttp2 1.65.0 等 C 依赖仅在实际使用时自动缓存并静态链接。

---

## 快速开始

### 环境要求

- **Node.js 22.18+**（推荐 **Node.js 24**）与 **Zig 0.16.0**，均在 `PATH` 中。
- 仅构建期依赖 Node.js 与 Zig；生成的 `.exe` 产物可脱离二者独立运行。

### 编译并运行示例

```powershell
# 首次拉取仓库后安装构建依赖（无需重复运行）
npm.cmd ci --ignore-scripts

# 1. 编译单文件 TypeScript
node jex.ts build examples/fib.ts -o dist/fib.exe
.\dist\fib.exe
# 预期输出：
# fib(10) = 55
# sum = 143

# 2. 传递运行时命令行参数
node jex.ts build examples/hello.js -o dist/hello.exe
.\dist\hello.exe 世界

# 3. 多文件模块项目与零泄漏内存统计
node jex.ts build examples/modules/index.ts --memory-stats -o dist/modules.exe
.\dist\modules.exe
# 预期输出：
# shop ready
# CNY 36 38 2

# 4. 对比默认 ARC 与 --no-arc 双内存模式
node jex.ts build examples/memory.ts --memory-stats -o dist/arc.exe
node jex.ts build examples/memory.ts --no-arc --memory-stats -o dist/noarc.exe
.\dist\arc.exe
.\dist\noarc.exe
```

### 常用 CLI 与仓库命令

| 命令 | 说明 |
| --- | --- |
| `node jex.ts build <file> [-o output] [--no-arc] [--memory-stats]` | 编译 TS/JS 入口及全部可达模块为独立原生可执行文件 |
| `node jex.ts check <file> [--no-arc]` | 仅执行前端语法与名称绑定检查（不调用 Zig 编译，不做完整 TS 类型检查） |
| `node jex.ts emit-zig <file> -o output.zig [--no-arc] [--memory-stats]` | 导出生成的 Zig 业务代码与按需裁剪后的运行时源码 |
| `node jex.ts clean` | 清理 `.jex/cache` 中的生成器缓存（保留 `dist/`、依赖与 Zig 全局缓存） |
| `node jex.ts --version` / `--help` | 查看当前版本或命令行参数说明 |
| `npm.cmd run check` / `npm.cmd run format` | 仓库开发检查（`typecheck` + `lint` + 回归测试）或格式化 TS 与 Zig 源码 |

> **产物退出码约定**：`1` 为未捕获显式异常或微任务排空后未处理的 Promise rejection；`2` 为运行期触发不支持操作或 ARC 循环引用保护；`3` 为开启 `--memory-stats` 后检测到内存或容器计数不平衡。

---

## 语言与内存模型概览

| 维度 | 当前支持范围 |
| --- | --- |
| **TS/JS 语法与控制流** | TS 类型标注/别名/接口擦除；`let`/`const`/`var` 提升、`using`/`await using`、解构/展开/默认与剩余参数、`?.`/`??`/`&&`/`||`、普通与标签模板字面量；`for`/`for...of`/`for await...of`/`for...in`/`while`/`do...while`/`switch`、带标签 `break`/`continue`；`throw`/`try`/`catch`/`finally`、9 种标准错误子类、`Error.stack` 与自定义 `extends Error` |
| **模块、CJS 与 JSON** | 静态 ESM 导入/导出/重导出/`import.meta`、`tsconfig.json` `paths`、`node_modules`（条件 `exports`/子路径/`@scope/pkg`）、静态 CJS（`.cjs`/`.js`、静态 `require`、可选 `try { require(...) } catch {}` 裁剪、`module.exports`/`__dirname`/`__filename`）、静态 `.json`（含 `with { type: 'json' }`）、2-Phase 实时循环导入与 `jex.compat.json` v1/v2 补丁 |
| **类、对象与原型** | 具名类与类表达式、`#private`、`get`/`set`、`static {}`、计算/Symbol 成员、单继承（含 `extends Error`/`EventEmitter`）、构造器返回值覆写；ES5 原型构造器（`function Foo(){}`、`Foo.prototype`、`new`/`instanceof`）、函数动态属性、`{ __proto__ }`、`Object.create`/`setPrototypeOf`/`defineProperty` 与无环弱构造器回链 |
| **闭包、异步与生成器** | 词法闭包（ARC 支持共享可变捕获、自引用与互递归）、动态 `this`、`arguments`、`call`/`apply`/`bind`；`Promise`、`async`/`await`、同步 `function*` 与异步 `async function*` 生成器、ESM 顶层 `await`（全部编译为原生显式状态机 + FIFO 微任务队列与单线程事件循环） |
| **ARC vs `--no-arc`** | **默认 ARC**：单线程引用计数，容器/闭包写操作检测子图闭环，析构确定性释放。**`--no-arc`**：禁用引用计数，变量读取按需复制、传参/返回转移所有权；支持同步与只读子集，编译期拒绝共享可变写入、异步、`Promise`、生成器、流与网络 I/O |

---

## Node.js API 兼容情况

> 图例：`✅` 已兼容核心与常用能力 ｜ `🟡` 主体可用，下方列出缺失 API ｜ `❌` 暂不支持

### 1. `node:*` 内置模块（已支持 49 个入口）

| 分类 | 模块兼容状态 |
| --- | --- |
| **文件系统与路径** | `node:path` ✅ · `node:path/posix` ✅ · `node:path/win32` ✅ · `node:fs` 🟡 · `node:fs/promises` 🟡 |
| **进程、系统与诊断** | `node:os` ✅ · `node:constants` ✅ · `node:v8` ✅ · `node:diagnostics_channel` ✅ · `node:process` 🟡 · `node:perf_hooks` ✅ · `node:async_hooks` 🟡 · `node:child_process` 🟡 · `node:worker_threads` 🟡 |
| **二进制、流与编解码** | `node:buffer` ✅ · `node:string_decoder` ✅ · `node:zlib` ✅ · `node:url` ✅ · `node:querystring` ✅ · `node:punycode` ✅ · `node:stream` 🟡 · `node:stream/promises` ✅ · `node:stream/consumers` ✅ · `node:stream/web` 🟡 · `node:readline` ✅ · `node:readline/promises` ✅ |
| **网络与协议** | `node:dgram` 🟡 · `node:dns` ✅ · `node:dns/promises` ✅ · `node:net` 🟡 · `node:tls` ✅ · `node:http` 🟡 · `node:https` ✅ · `node:http2` 🟡 |
| **安全、数据与工具** | `node:assert` ✅ · `node:assert/strict` ✅ · `node:util` ✅ · `node:util/types` ✅ · `node:sys` ✅ · `node:console` ✅ · `node:events` 🟡 · `node:timers` 🟡 · `node:timers/promises` ✅ · `node:crypto` 🟡 · `node:sqlite` *(仅 `node:` 前缀)* 🟡 · `node:module` 🟡 · `node:tty` 🟡 · `node:test` / `node:test/reporters` *(仅 `node:` 前缀)* 🟡 |

### 2. 全局与 Web 标准 API

- **基础与集合** ✅：`String`、`Array`、`Number`、`Math`、`BigInt`、`Symbol`、`Object`、`Map`、`Set`、`WeakMap`、`WeakSet`、`Proxy`、`Reflect`、`Iterator`、`DisposableStack` / `AsyncDisposableStack`、`Date`、`RegExp`、`JSON`、9 种 `Error` 子类
- **二进制与编码** ✅：`ArrayBuffer`（可调整大小/转移）、`DataView`、全部 12 种 `TypedArray`、`Buffer`、`TextEncoder` / `TextDecoder`、`atob` / `btoa`、`encodeURI*` / `decodeURI*` / `escape` / `unescape`
- **Web 网络、流与事件** ✅：`fetch`、`Headers` / `Request` / `Response`、`FormData`、`Blob` / `File`、`URL` / `URLSearchParams` / `URLPattern`、`WebSocket`、`ReadableStream` / `WritableStream` / `TransformStream`、`CompressionStream` / `DecompressionStream`、`TextEncoderStream` / `TextDecoderStream`、`Event` / `CustomEvent` / `EventTarget`、`AbortController` / `AbortSignal`、`DOMException`、`MessageChannel` / `MessagePort` / `BroadcastChannel`
- **异步、加密与宿主** ✅：`Promise`、`queueMicrotask`、定时器、`Intl`（系统 `icu.dll`）、`crypto` / `crypto.subtle`、`performance` / `PerformanceObserver`、`console`、`process`、`structuredClone`、`globalThis`、`navigator`

### 3. 未兼容模块与缺失 API 清单

#### ❌ 尚未实现的 `node:*` 内置模块
- `node:cluster`、`node:vm`、`node:inspector`、`node:repl`、`node:domain`、`node:trace_events`、`node:wasi`

#### 🟡 已支持模块中尚未兼容的具体 API / 特性
| 模块 | 尚未兼容项 |
| --- | --- |
| `node:fs` / `fs/promises` | `--no-arc` 模式不支持 `fs/promises`、回调异步、`readSync`/`readvSync`/`opendirSync`/`openAsBlob`、文件流与 `watch`/`watchFile` |
| `node:process` | `process.binding()`、`process.dlopen()`；`--no-arc` 不支持 `env` 写入/删除、`nextTick`、事件与 IPC |
| `node:child_process` | `detached` 选项、句柄传递（socket/server handle）、多 FD `stdio` 数组 |
| `node:worker_threads` | `new Worker()` 多线程 JS 隔离执行、`transferList` |
| `node:async_hooks` | 底层 `AsyncResource` / `createHook()` 生命周期钩子（仅提供 `AsyncLocalStorage`） |
| `node:stream` / `stream/web` | `highWaterMark` 精细背压、`cork()`/`uncork()`、`ReadableStreamBYOBReader` |
| `node:events` | `Symbol` 事件名、`newListener` / `removeListener` 元事件 |
| `node:timers` | `Timeout` 对象方法（`.ref()` / `.unref()` / `.refresh()`，当前返回数字句柄） |
| `node:http` / `node:http2` | HTTP/1.1 `Agent` 连接池复用与逐帧流式请求体上传；HTTP/2 服务器推送（Server Push） |
| `node:net` / `node:dgram` | Unix Domain Socket / Named Pipe；UDP 组播（multicast）与广播（broadcast） |
| `node:crypto` | WebCrypto `subtle` RSA 密钥操作、`crypto.parsePKCS12` |
| `node:sqlite` | `DatabaseSync.backup()`、Session/Changeset、自定义 JS SQL 函数（`function()`/`aggregate()`） |
| `node:module` | `Module._extensions`、动态参数 `createRequire(expr)`、`register()` Loader 钩子 |
| `node:tty` | `tty.ReadStream` / `tty.WriteStream`（仅支持 `isatty(fd)`） |
| `node:test` | `concurrency` 并发执行模式（当前为串行运行器） |

#### ❌ 明确不支持的全局与语言边界
- **动态执行与加载**：`eval`、`new Function`（`node_modules` 内降级为可捕获 `EvalError`）、动态 `require(expr)`、动态 `import()`、原生 `.node` C++ 插件、装饰器、TS 参数属性
- **内存与并发边界**：ARC 模式拒绝运行期强引用闭环（需用 `jex.compat.json` 解环）；不支持 `SharedArrayBuffer`、`Atomics`、`WeakRef`、`FinalizationRegistry`、`structuredClone` `transfer` 列表
- **其他细粒度差异**：`RegExp` `d`/`v` 标志、稀疏数组、自定义 thenable、V8 专属 `Error.prepareStackTrace` `CallSite` API（如 `getFileName()`）；`--no-arc` 模式统一拒绝共享可变写入、异步/`Promise`/生成器、流与网络 I/O

---

## 第三方 npm 生态与实测亮点

> 测试环境：Windows x64 · Node.js v24.22.1 · Zig 0.16.0 · Jex `v0.1.0-alpha.49` · 复现命令：`node scripts/npm-bench.ts --compat`

- **16 个主流 npm 包实测矩阵**：**11/16** 零修改直编并端到端原生运行通过（冷启动提速 **4.2x – 10.0x**，与 Node 24 逐字节一致且 `live_bytes=0`）；**15/16** 零错误编译为原生 EXE（包含 96 模块 `zod@4.6.7`、47 模块 `semver@7.8.6`、8 模块 `commander@15.1.0`）；配合 `jex.compat.json` v2 补丁共 **13/16** 端到端原生运行通过。
- **三大经典 Web 框架真实本地 TCP HTTP 实测**（中间件、路径参数、Query、JSON/文本响应、404，全部 0 泄漏）：

| 框架 | 版本 | 编译模式 | 模块数 | 产物体积 | Node 24 | 原生 EXE | 冷启动提速 |
| --- | --- | --- | ---: | ---: | ---: | ---: | ---: |
| **`hono`** | 4.13.28 | **零修改直编** | 27 | 3.05 MB | 179.7 ms | **56.7 ms** | **3.2x** |
| **`polka`** | 0.5.2 | **零修改直编** | 6 | 1.35 MB | 185.4 ms | **63.5 ms** | **2.9x** |
| **`express`** | 5.3.0 | `jex.compat.json` ARC 适配（保留 58 个真实核心模块） | 58 | 3.90 MB | 375.0 ms | **153.7 ms** | **2.4x** |

- **包感知诊断与 `jex.compat.json` v2 补丁**：当 `node_modules` 内发生构建错误时，诊断自动附带包名、版本号与最短依赖链；可在项目目录配置 `jex.compat.json`（支持 semver 版本范围与平台条件），无侵入将不兼容包或子路径静态重定向至本地 TS 垫片或原生 `node:*` 模块。

完整 16 包基准数据、包感知依赖链诊断示例与 `jex.compat.json` v2 规则说明见 **[npm 生态兼容性文档](docs/npm-compatibility.md)**。

---

## 延伸文档导航

| 文档 | 内容说明 |
| --- | --- |
| [CHANGELOG.md](CHANGELOG.md) | `v0.1.0-alpha.2` 至 `v0.1.0-alpha.49` 完整版本与阶段变更记录 |
| [docs/npm-compatibility.md](docs/npm-compatibility.md) | 16 个主流 npm 包与三大 Web 框架基准矩阵、依赖链诊断与 `jex.compat.json` v2 指南 |
| [ROADMAP.md](ROADMAP.md) | 长期阶段规划（纯 TS/JS → Node.js → npm 生态 → Lynx 移动端与静态优化） |
| [AGENTS.md](AGENTS.md) | 仓库目录布局、TypeScript/Zig 编码规范与模块化行数上限 |
| [CONTRIBUTING.md](CONTRIBUTING.md) | 贡献流程、回归对照方法与内部架构边界说明 |
| [COMPONENTS.md](COMPONENTS.md) | 构建期与运行期现成组件选型清单 |
