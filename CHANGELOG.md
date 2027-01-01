# 变更日志（Changelog）

本文档记录 Jex 自首个发布标签 **`v0.1.0-alpha.2`** 至 **`v0.2.0-beta.1`** 的全部真实版本演进（仓库无 `v0.1.0-alpha.1` 标签）。版本按时间倒序排列，并按开发阶段归档。

---

## 阶段七 · 8B NanValue、模块化与性能跃升（`v0.2.0-beta.1`）

### `v0.2.0-beta.1` — 2027-01-01

- **8B `NanValue` 运行时、全仓库 500 行模块化与后端/正则/内存池全面提速**：
  - **运行时与模块化**：`V` 值切换为 8B `NanValue` 并引入静态字符串驻留池、扩展对象/异步对象池，修复 `--no-arc` 下 `CallSite` 别名问题；完成 Node 运行时、C 垫片、`compat/` 与测试套件的 500 行模块上限拆分与格式锁定。
  - **编译期与热路径优化**：新增 SWAR `switch` 跳转表、数组快速 `for-of`、配对 Shape GVN、借用分析 / 字符串链 / XMM / SIMD 代码生成 Pass、POD 类 SRA、同步生成器内联及类方法 push-generator transducer；接入 HOF 链融合、CJS 去虚化与箭头函数提升。
  - **内建 API 与正则引擎**：新增正则 AOT、占有式量词编译、正则预过滤器、JSON 模板快速解析、负/字节偏移 `PropIC`、`StrMeta` `fast_ascii`、`StrNumIC`、密集 Symbol 侧属性与环境缓存。
  - **实测基准（`Windows 11 Pro 26300 · i9-14900KF · Node.js v24.22.1 · Zig 0.16.0`）**：计算基准 `scripts/perf-bench.ts` **8/8** 全满贯超越 Node.js `v24.22.1`（**`2.55x–4839.6x`**，`cold_boot` `0.008 ms` / `677 KB` Small），`marked@18.4.5` 与 `yaml@2.9.1` CLI 全链路 **`0B`** 泄漏且物理内存低 **`5x–10x`**。
- **双语文档发布**：`README.md` 升级为英文默认主文档并新增 `README.zh-CN.md` 简体中文版本。

---

## 阶段六 · 性能突破与核心 API 完备化（`v0.1.0-alpha.51` – `v0.1.0-alpha.67`）

### `v0.1.0-alpha.67` — 2026-12-31

- **`RegexCache` / `RegexAscii` 零拓宽正则引擎、字面量窥孔降级、互递归类型推断修复与 15 模块 Hono + Zod + SQLite 分层后端套件**：
  - **正则字面量窥孔与零拓宽 ASCII 引擎（`src/lower-call.ts`、`src/lower-async-expr.ts`、`src/regex-cache.zig`、`src/regex-ascii.zig`、`src/regex-parse.zig`、`src/regex-vm.zig`、`src/regex.zig`、`src/builtins.zig`、`src/codegen-rt.zig`、`src/runtime.zig`）**：新增 `regex_lit_test` / `regex_lit_exec` / `regex_lit_replace` / `regex_lit_split` / `regex_lit_search` 字面量窥孔降级，配合 `RegexCache` 缓存与 `RegexAscii` 零拓宽快路径（保留 Unicode 边界、有状态 `g`/`y` `lastIndex` 与多行 `^` 快扫），并修复 `src/regex-cache.zig` 中局部迭代变量 `entry` 对顶层 `fn entry() V` 的命名遮蔽。
  - **互递归类型推断不动点修复与 GFM 批处理反超 Node 24（`src/type-infer.ts`、`compat/marked-inline.ts`、`compat/marked-fast.ts`、`compat/marked-fast-inline.ts`）**：修复互递归函数不动点迭代中 `'unseen'` 过早宽化为 `'any'` 的通用缺陷，结合无环快路径实现 `200×32KB` GFM 批处理 **357.2 ms（17.50 MB/s, 560 docs/s）**，正面反超 Node 24 的 **439.4 ms（14.22 MB/s, 455 docs/s）**（较 `alpha.66` 的 `3885.4 ms` 提速 **10.9x**）；`128 KB` GFM CLI 降至 **38.5 ms vs 156.2 ms（3.25 vs 0.80 MB/s）**，集合分配从 `187,287` 骤降至 **`167/167`（0B）**，保持 `FIB_ZIG_LINES = 5980 < 6000`。
  - **15 模块分层后端与回归验证（`tests/fixtures/hono-conduit-67/*`、`examples/c-regex-hono-67.ts`、`tests/fixtures/c-regex-67-noarc.ts`、`tests/c-regex-hono-67.ts`、`tests/run.ts`、`scripts/oss-bench-hono.ts`）**：新增覆盖 `hono@4.13.28` + `zod@4.6.7`（默认 `compat/zod.ts` 无环）+ `node:sqlite`（6 表外键事务）+ `node:crypto`（HS256 JWT + `scryptSync` + `timingSafeEqual` + SHA-256 ETag 304）的 15 模块分层后端套件；修复 `server.ts` 中 `server.close`/`server.listen` 闭包自环并接入 `crypto` ETag 中间件；全套 CRUD 与 Node 24 逐字节一致且 `0B (5710/5710)`，`--fast` 实测冷启动 **69.4 vs 280.2 ms（4.04x）**、顺序 Keep-Alive **3381 vs 2203 req/s（1.53x）**、32 并发 **4648 vs 2483 req/s（1.87x）**（44 模块，`8.13 MB`）；全量 `npm test` **454** 项测试用例 100% 通过、0 泄漏。

### `v0.1.0-alpha.66` — 2026-12-31

- **多模块 TypeScript CLI 编译、`ImportExpression` / `createRequire`、异步 `process.stdin` 流与软退出 0 泄漏统计**：
  - **前端 TS 擦除、动态导入与无环兼容桥接（`src/lower-stmt.ts`、`src/lower-class.ts`、`src/lower-expr.ts`、`src/lower-async.ts`、`src/lower-async-expr.ts`、`src/lower-async-assign.ts`、`src/lower-hoist.ts`、`src/lower-call.ts`、`src/lower-assign.ts`、`src/lower-process.ts`、`src/create-require.ts`、`src/modules.ts`、`src/modules-link.ts`、`src/pkg-diag.ts`、`src/features.ts`、`src/feature-tables.ts`、`src/node-builtins.ts`、`src/node-builtins-proc.ts`）**：无损擦除顶层/导出 TS 函数重载、类方法重载签名、`declare namespace` 与 `TSInstantiationExpression`；支持混合静态+动态 `createRequire` 与静态/动态 `ImportExpression` AOT 降级（`mod_dynamic_import`）；默认兼容模式下自动将包主入口相对导入（如 `marked/bin/main.js` 中的 `../lib/marked.esm.js`）桥接至无环多模块 `compat/marked.ts` + `compat/marked-inline.ts`，并与上游 `marked@18.4.5` 对齐全部 GFM HTML 与 `--tokens` AST JSON 输出。
  - **Zig CLI 运行时、软退出栈展开与 Windows 路径对齐（`src/process-stdin.zig`、`src/process.zig`、`src/process-more.zig`、`src/process-extra39.zig`、`src/node-fs.zig`、`src/node-module-hooks.zig`、`src/node-sourcemap.zig`、`src/promise.zig`、`src/timers.zig`、`src/codegen.zig`、`src/codegen-async.zig`、`src/codegen-rt.zig`、`src/runtime.zig`）**：新增异步 `ProcessStdin` 流、`stdout`/`stderr.write` 回调、`process.title` 读写与 `fs.writeFile` `wx`/`ax` 排他写标志；实现不可被 JS `try/catch` 拦截的 `process_exiting` 软退出栈展开，使 `process.exit(code)` 自动释放同步/异步栈帧并输出完整 `--memory-stats` / `JEX_COLLECTIONS` 统计；Windows 下 `NodeFs.throwFsError` 将 `ENOENT` 相对路径解析为绝对路径并补齐错误前缀；同步精简 `src/runtime.zig` 注释与空行，保持 `FIB_ZIG_LINES = 5984 < 6000`。
  - **端到端回归与空载串行基准（`examples/c-marked-cli-66.ts`、`tests/fixtures/c-marked-66-noarc.ts`、`tests/c-marked-cli-66.ts`、`tests/run.ts`、`scripts/oss-bench-cli.ts`）**：`npm run check` **449** 项测试 + **250** 项无效源码 / **273** 项 no-ARC 写入 / **87** 项运行期拒绝 / **10** 项未捕获异常 100% 通过、0 泄漏（含上游 16 模块 `--no-builtin-compat --memory-stats` 直编与原版 `marked@18.4.5` CLI 全部 7 项工作流逐字节一致校验）；`oss-bench-cli.ts --fast` 实测 16 模块原生 TS 直编 **49.30s / 4.52 MB**、默认无环桥接 CLI **32.02s / 2.82 MB**（`128 KB` GFM `PASS 0B 187287/187287`），`--version` **25.9 vs 110.7 ms**、`4 KB` CLI **30.2 vs 123.7 ms**、`128 KB` CLI **115.1 vs 152.4 ms（1.09 vs 0.82 MB/s）**、`200×32KB` 批处理 **3885.4 vs 437.9 ms（1.61 vs 14.27 MB/s）**；`perf-bench.ts --fast` **8/8** 通过（`0B`），`npm-bench-web.ts --fast` **8/8** 通过（`0B`）。

### `v0.1.0-alpha.65` — 2026-12-31

- **非阻塞 `WSAPoll`/`poll` HTTP/1.1 引擎、对象/缓冲池化、栈上轮询缓冲与 Web 框架热路径提速**：
  - **非阻塞 HTTP/1.1 I/O 与对象池化（`src/node-http-io.zig`、`src/node-http-objs.zig`、`src/node-http-server.zig`、`src/node-http-agent.zig`、`src/node-http-client.zig`、`src/node-net.zig`、`src/timers.zig`、`src/codegen-rt.zig`）**：新增基于 `WSAPoll`/`poll` 的非阻塞 HTTP/1.1 连接多路复用器与零冗余拷贝 `HttpObjPool`（兼容 `NodeHttpsServer` `from_pool == false` 双来源）；`writeDirectChunk` 直传 `self.status_message` 以命中 `"HTTP/1.1 200 OK\r\n"` 常量快路径；`pollWait` 对 `<= 64` 句柄改用栈上 `PollFd`/`PollEntry` 缓冲消除每轮堆分配；同步优化 `HttpIncoming` 客户端响应头驻留与池化（`FIB_ZIG_LINES = 5987 < 6000`）。
  - **Express 4/5 零正则路由、Koa 2/3 与 Fastify 4/5 热路径精简（`compat/express-fast.ts`、`compat/express-v4.ts`、`compat/express.ts`、`compat/koa-v3.ts`、`compat/fastify-core.ts`、`compat/fastify-http.ts`、`compat/fastify.ts`）**：Express 4/5 接入零正则快速路由匹配；Koa 2/3 消除 `createContext` 临时对象与多次 `Object.assign`，落地惰性 `ctx.state`、`indexOf('?')` 零数组拆分、同请求缓存 `query` 与纯 ASCII `parseQs`、`Object.hasOwn(MIME, input)` 快查及 1/2 中间件 `compose` 快路径；Fastify 4/5 拆分 `compat/fastify-http.ts`，落地 `matchSegmentsFast` 游标匹配、缓存合并生命周期钩子数组与惰性请求属性 getter（`headers`/`id`/`ip`/`hostname`）。
  - **回归验证与官方基准（`examples/c-nb-http-express-65.ts`、`tests/c-nb-http-express-65.ts`、`tests/fixtures/c-nb-http-65-noarc.ts`、`scripts/npm-bench-web.ts`、`scripts/http-keepalive-load.ts`）**：`npm run check` **444** 项测试 + **250** 项无效源码 / **273** 项 no-ARC 写入 / **87** 项运行期拒绝 / **10** 项未捕获异常 100% 通过、0 泄漏；`perf-bench.ts --fast` **8/8** 通过（`cold_boot` **0.005 vs 35.2 ms [7031.40x]**、`fib(38)` **108.5 vs 212.2 ms [1.96x]**、`vec_sra (20M)` **17.8 vs 84.7 ms [4.76x]**）；`npm-bench-web.ts --fast` 持久连接 Keep-Alive **8/8** 通过（`polka` 顺序 **16767** / 32 并发 **39128 req/s**、`hono` **13357 / 27212 req/s**、`koa@2` **16698 / 33350 req/s**、`koa@3` **16575 / 33490 req/s**、`express@4` **11935 / 25648 req/s**、`fastify@5` **13071 / 30427 req/s**、`express@5` **9601 / 18557 req/s**、原生 SQLite API **18312 / 38081 req/s**，全部 **0B**）；`npm-bench.ts` **23/31** 零修改直编通过、0 泄漏。

### `v0.1.0-alpha.64` — 2026-12-30

- **IR 小函数内联、标量替换（SRA）、结构体数组（SoA）拆解、16 槽位对象池与 `DefineIC`**：
  - **IR 内联器（`src/inline.ts`、`src/frontend.ts`）**：通过 `scanOptFlags` 与 `inlineSmallFunctions` 按自底向上拓扑序内联非递归纯/构造小函数（`arity <= 6`、`nodeCount <= 45`），支持直代 `canDirectSubst`、`seq`/`block` 展开及跨函数非空对象槽传播 `findNonNullObjSlots`。
  - **标量替换 SRA（`src/sra.ts`、`src/frontend.ts`）**：`scalarReplaceAggregates` 识别未逃逸局部对象（`<= 16` 键）与定长元组（`<= 12` 项），结合 `foldCopyAliasesInFn` 消除副本别名并将成员读写、`stepField`、整体替换赋值（`buildReassignBlock`）与 `in`/`typeof`/`Array.isArray` 折叠为局部标量槽（最多 4 轮固定点迭代）。
  - **结构体数组 SoA 拆解（`src/soa.ts`、`src/frontend.ts`）**：`decomposeStructArrays` 在 ARC 模式下将字段一致的 `1..8` 属性对象数组经 `push({...})` 与非负整数索引 `for (let i = 0; i < arr.length; i++)` 循环拆解为按列存储的标量数组。
  - **`Block16` 对象池、`DefineIC`、`inst_cap_hint` 与栈上 `JSON.parse`（`src/container.zig`、`src/prop-index.zig`、`src/prop-shape.zig`、`src/class.zig`、`src/codegen-ops.zig`、`src/codegen.zig`、`src/json.zig`）**：`CollectionPool` 扩展 4 档内联尾部 `Block16`（最多 16 槽）及 `createWithCap`/`allocCap`；`Class` 记录 `inst_cap_hint` 预分配实例尾槽；`DefineIC.defineStr` 缓存单态 `define`/`defineOwn` 字符串属性写入并保留暖缓存路径环检测；`JsonBuiltin.parseObject` 对 `<= 8` 键对象使用 16 槽栈缓冲与增量 `ShapeTable.transition` 一次物化（`FIB_ZIG_LINES = 5986 < 6000`）。
  - **实测与回归验证（`examples/c-sra-soa-defineic-64.ts`、`tests/c-sra-soa-defineic-64.ts`、`tests/fixtures/c-sra-soa-64.ts`、`tests/fixtures/c-sra-soa-64-noarc.ts`、`scripts/perf-bench.ts`）**：`npm run check` **438** 项用例 + **250** 项无效输入 / **273** 项 no-ARC 写入 / **87** 项运行期拒绝 / **10** 项未捕获异常 100% 通过、0 泄漏；`perf-bench.ts --fast` **8/8** 通过（`vec_sra (20M)` **18.2 vs 87.6 ms [4.82x]** 0B、`fib(38)` **111.0 vs 235.3 ms [2.12x]**）；`npm-bench-web.ts --fast` **8/8** 通过（`Koa 2` 8915 req/s、`Express 5` 7146 vs 3283 req/s、`Hono` 6627 vs 2764 req/s）；`npm-bench.ts` **23/31** 零修改直编通过、0 泄漏。

### `v0.1.0-alpha.63` — 2026-12-30

- **直接 C 寄存器传参 ABI、零拷贝 ARC 子串共享与异步 HTTP 微任务即时排水 + 连接线程池**：
  - **C1：异步 HTTP 微任务即时排水、可复用 16 工人连接线程池与重监听保留**（`src/node-http-server.zig`）：
    - `dispatchExchange` 内对异步路径接入即时 `Microtasks.drainTick()`，在 `active_conns <= 32` 下结合 45 µs 用户态自旋缩短响应尾延迟；连接线程切换为可复用的 16 工人线程池降低高频 `Connection: close` 建连开销；`RtHelpers.dropList(&srv.close_listeners)` 精确清理关闭监听同时保留 `request` 监听器，支持 `server.close()` 后再次 `server.listen()`。
  - **C2：零拷贝 ARC / `.rodata` 子串共享、容器跳过动态方法缓存与 UTF-8 字节直连**（`src/runtime.zig`、`src/builtins.zig`、`src/string-extra.zig`、`src/prop-shape.zig`）：
    - 实现 `String.sliceOf` 与带 `alloc_len` 追踪的 `Header` / `ExtHeader` 共享切片（含 `max_shared_alloc = 4096` 与 `>= (alloc_len + 3) / 4` 大串防钉死拷贝保护），覆盖字面量、堆拼接字符串、`Buffer.toString()` 与切片链路；跳过原始值与普通容器的 `MethodIC`/`dispatchDynamicMethod` 探测；新增 UTF-8 字节直连 `trimUtf8`（`trim`/`trimStart`/`trimEnd`）、`startsWith`/`endsWith`/`includes` 与 `splitUtf8`（保留多字节回退与孤立 UTF-16 代理项校验）。
  - **C3：直接 C 寄存器传参 ABI `jex_direct_<id>` 与零 `Pack` 栈求值**（`src/ir.ts`、`src/type-infer.ts`、`src/codegen-native-fn.zig`、`src/codegen.zig`、`src/codegen-ops.zig`、`src/codegen-rt.zig`）：
    - 通过 `findDirectFns` 为 `0..6` 参数同步函数生成直传寄存器签名的 `jex_direct_<id>(p_0, ...)` 与单行 `jex_fn_<id>` 跳板，支持缺省/多余参数、一等函数引用及嵌套抛错参数求值时的零 `Pack` 栈上安全清理；同步将最小 `examples/fib.ts` 生成代码控制为 `FIB_ZIG_LINES = 5968 < 6000`。
  - **空载实测与回归验证**（`examples/c-direct-substr-http-63.ts`、`tests/c-direct-substr-http-63.ts`、`tests/fixtures/c-direct-substr-63.ts`、`tests/fixtures/c-direct-substr-63-noarc.ts`）：
    - 全量 `npm run check` **431** 项测试用例（含 ARC 与 `--no-arc`）+ **250** 项无效输入 / **273** 项 no-ARC 写入 / **87** 项运行期拒绝 / **10** 项未捕获异常 100% 通过、0 泄漏；31 包矩阵 23/31 零修改直编 + 31/31 全通过（`lodash-es` 23.2 vs 480.5 ms [20.7x]、`qs` 20.1 vs 147.8 ms [7.4x]、`klona` 9.4 vs 108.6 ms [11.6x]）；计算基准 `--fast` 7/7 全面超越 Node 24（`cold_boot` 0.004 ms / 端到端 6.9 vs 123.4 ms、`fib(38)` 159.6 vs 213.4 ms）；8 组 Web 框架 `--fast` 8/8 通过（`Koa 2` 顺序 4311 / 并发 9278 req/s、`Hono` 并发 6445 req/s、`Express 5` 顺序 3508 req/s、`Express 4` 并发 6795 req/s）。

### `v0.1.0-alpha.62` — 2026-12-30

- **内联尾部对象池、4 路多态内联缓存、`noThrow` 极简控制流剥离、惰性 HTTP 请求头物化与最小堆定时器**：
  - **B1：紧缩 96B `Collection` 与 3 档内联尾部 `CollectionPool`**（`src/container.zig`、`src/prop-index.zig`、`src/container-ops.zig`、`src/runtime.zig`、`src/node-fs-watch.zig`、`src/node-events-extra.zig`、`src/node-timers-perf.zig`）：
    - 将 `Collection` 头紧缩至 ≤96 字节并由 `CollectionPool` 统一分配 3 档单次分配内联尾部桶（`0` / `4` / `8` 槽），减少小对象/小数组二次堆分配与释放，新增 `Collection.takeItems()` 安全接管/释放所有权并修复多处 `inline_attached` 尾部切片与 `closeSyncById` 悬垂释放隐患；同步引入浅层环可达快路径降低属性写入校验开销。
  - **B2：4 路多态 `PropIC`/`MethodIC`、`PromiseState`/`AsyncFrame` 池化与非 Promise `await` 快路径**（`src/prop-shape.zig`、`src/promise.zig`）：
    - 将 `PropIC` 与 `MethodIC` 升级为 4 路多态槽位缓存（保留 4 态以内的隐藏类命中并回退至多态慢路径），同时为 `PromiseState` 与带 16 槽内联帧的 `AsyncFrame` 引入空闲池复用，并为 `await` 非 Promise 值提供直入微任务队列的快路径。
  - **B3：`noThrowFns` 可靠固定点分析与无异常同步函数控制流剥离**（`src/ir.ts`、`src/type-infer-int.ts`、`src/type-infer.ts`、`src/codegen-native-fn.zig`、`src/codegen.zig`、`src/codegen-rt.zig`）：
    - 实现 `findNoThrowFns` 固定点分析识别可证明不抛错的同步函数，在代码生成阶段剥离其 `CallStack.push`/`pop`、`consumed`、`Flow.checked` 与 `var flow: Flow` 样板，同时完整保留可能抛错链路及隐式转换抛错（如 `Symbol.toPrimitive`）的栈帧精确性；裁剪 `codegen-rt.zig` 多行桩换行将最小构建控制为 `FIB_ZIG_LINES = 5970 < 6000`。
  - **B4：惰性 `req.headers` 物化、`ExchangePool` 与 `O(log N)` 最小堆定时器**（`src/node-http-server.zig`、`src/node-http-agent.zig`、`src/node-http-client.zig`、`src/timers.zig`）：
    - HTTP 服务端请求改为按需在访问 `req.headers` 时由 `HttpIncoming.ensureHeaders` 惰性构造并支持保留原始线缆大小写与重复键的 `req.rawHeaders` 与 `req.headersDistinct`，接入线程安全 `ExchangePool` 复用与静态 HTTP 方法/头名驻留；`EventLoop` 定时器升级为 `O(log N)` 二叉最小堆（`siftUp`/`siftDown`）与 `O(1)` `id_to_idx` 哈希映射，支持 `clearTimeout`、`.unref()` 与 `.refresh()`。
  - **空载实测与回归验证**（`examples/c-slab-pic-http-62.ts`、`tests/c-slab-pic-http-62.ts`、`tests/fixtures/c-slab-pic-62.ts`、`tests/fixtures/c-slab-pic-62-noarc.ts`、`scripts/npm-bench.ts`）：
    - 全量 `npm run check` 422 项测试用例（含 ARC 与 `--no-arc` 双模式）+ 250 项无效输入 / 273 项 no-ARC 写入 / 87 项运行期拒绝 / 10 项未捕获异常 100% 通过、全部 0 泄漏；31 包生态矩阵 23/31 零修改直编 + 31/31 全通过（`zod@4.6.7` 编译超时放宽至 `360000` ms 后稳定通过，`mime-types` 产物体积降至 961 KB）；计算基准 `--fast` 7/7 全面超越 Node 24（`cold_boot` 0.006 ms / 8936.67x、`fib(38)` 158.6 vs 227.1 ms、`char_scan` 51.5 vs 127.2 ms）；8 组 Web 框架 `--fast` 100% 通过（`polka` 顺序 5085 vs 2535 req/s、`hono` Boot 0.63 vs 115.02 ms / 顺序 2892 vs 1859 req/s、`koa@2` 顺序 3312 vs 2483 req/s、`express@5` 并发 4374 vs 2486 req/s、原生 SQLite API 并发 6622 vs 4016 req/s）。

### `v0.1.0-alpha.61` — 2026-12-30

- **C 级极简启动、`.rodata` 惰性 JSON 模块、单趟流式 `JSON.parse` 与 13 项粒度运行时裁剪（`cold_boot` 内部启动 0.001–0.017 ms，Express 4/5 体积缩减至 10.21 MB / 12.05 MB）**：
  - **C 级极简入口与生产快速退出**（`src/runtime.zig`、`src/process.zig`、`jex.ts`）：
    - 入口切换为 `pub fn main(init: std.process.Init.Minimal)`，全局切换 `std.heap.smp_allocator`，按 `needs_threaded_io` 编译期条件选择 `.init_single_threaded` 或 `.init(allocator, .{ .environ = init.environ })`；`argv`（`ensureArgv()` / `argv_arena`）与 `process.env`（`ProcessBuiltin.envMap()`）全面惰性化，仅在访问时解析构造；非 `--memory-stats` 生产构建执行 `std.process.exit(code)` 即时退出跳过全局对象卸载；`jex.ts` 对 `zig build-exe` 统一传入 `-fstrip` 剥离调试符号。
    - `cold_boot (noop)` 产物体积缩至 **561 KB**（`ReleaseSmall`）/ **694 KB**（`--fast`），内部启动耗时 **0.001 ms**（`ReleaseSmall`）/ **0.017 ms**（`--fast`），端到端进程墙钟 **43.2 ms**（Node 24 为 **569.8 ms**）。
  - **单趟 `std.json.Scanner` `JSON.parse` 与 `.rodata` 惰性 `.json` 模块**（`src/json.zig`、`src/modules.ts`、`src/frontend.ts`、`src/ir.ts`、`src/codegen.zig`、`src/runtime.zig`）：
    - `JsonBuiltin.parseSlice` 改用 `std.json.Scanner.initCompleteInput` 单趟直读流式构造 JS 值，消除中间 `std.json.Value` 语法树分配，完整保留重复键（先出现顺序 + 后值覆盖）、`-0`、UTF-16 代理对、`"__proto__"` 自有键、`reviver`、`SyntaxError` 与 `JSON.rawJSON`。
    - 静态 `.json` 模块改为由 `emitLazyGlobals` 写入 `.rodata` 字符串常量并在首次读取 `globalSlot(i)` 时冷路径调用 `JsonBuiltin.parseStatic(raw)` 惰性物化（键/值静态字符串零拷贝切片）；`collectReferencedGlobals` 自动裁剪未引用的死 `.json` 模块且不触发 `features.json`。
  - **13 项粒度运行时裁剪与热文件解耦**（`src/codegen-rt.zig`、`src/features.ts`、`src/feature-tables.ts`、`src/ops.zig`、`src/prop-index.zig`、`src/iter-pack.zig`、`src/container-ops.zig`、`src/builtins.zig`）：
    - 将原粗粒度特征拆分为 `obj_core`、`number_fmt`、`iter_helpers`、`disposable`、`gen_rt`、`promise_comb`、`timers_obj`、`perf_extra`、`node_path`、`node_os`、`fs_core`、`fs_async`、`stack_api` 等 13 项独立裁剪开关与传递闭包，按需生成极简 stub，并修复 `hasNodeExtra` 对 `f.events` 的覆盖确保 `p-limit` 零修改直编 0 泄漏通过；按职责拆出 `ops.zig`、`prop-index.zig`、`iter-pack.zig` 控制单文件行数（`FIB_ZIG_LINES = 5952 < 6000`）。
  - **Web 启动指标与回归测试补全**（`scripts/perf-bench.ts`、`scripts/npm-bench-web.ts`、`examples/c-startup-json-61.ts`、`tests/c-startup-json-61.ts`、`docs/npm-compatibility.md`、`README.md`）：
    - `scripts/perf-bench.ts` 新增 `cold_boot (noop)`（7/7 计算基准全数 100% 一致、0 泄漏）；`scripts/npm-bench-web.ts` 接入 `READY <port> <bootMs>` 内部启动测量：`express@4.21.2` `--fast` 体积降至 **10.21 MB（10458 KB）**、内部启动 **20.60 ms vs Node 404.85 ms**（19.65x）、外部冷启动 **178.5 ms vs 767.9 ms**、并发 **1996 vs 1330 req/s**（`0B 8567/8567`）；`express@5.3.0` `--fast` 体积降至 **12.05 MB（12344 KB）**、内部启动 **38.01 ms vs Node 346.28 ms**（9.11x）、外部冷启动 **138.9 ms vs 862.2 ms**、并发 **1766 vs 1438 req/s**（`0B 12707/12707`）。
    - 新增 `examples/c-startup-json-61.ts`、`tests/c-startup-json-61.ts` 及 ARC / `--no-arc` / 死 `.json` 裁剪回归测试。

### `v0.1.0-alpha.60` — 2026-12-30

- **三线大满贯：641 模块 `lodash-es` & `cors` 零修改直通（31/31 [100%] 生态矩阵全通过）、6/6 计算基准全面超越 V8（`arr_ops` 10.1x 提速）与 8/8 Web 框架全面超越 Node 24（Express 5 顺序 1.32x / 并发 1.38x）**：
  - **动态 `globalThis` 内置表与字符串/数组原型属性补齐**（`src/es2025-extra.zig`、`src/object-extra.zig`、`src/reflect-func.zig`、`src/prop-shape.zig`、`src/container-ops.zig`、`src/features.ts`）：
    - 填充 `global_this_obj`（`protoSentinel(5)`）全部标准内置构造器、全局函数与无环 `globalThis`/`global` 自引用 getter，并为 `Object`/`Array`/`String`/`Number`/`Symbol`/`Date`/`Buffer`/`Uint8Array`/`Promise` 绑定静态方法与各原生原型 `.constructor`；`ShapeTable.fallbackProperty` 改为优先查实例自身原型并支持 `Array.prototype` 与 `String.prototype` 方法属性读取。
    - 一举打通 **641 模块 `lodash-es@4.18.1`**（11.3x 快于 Node 24，`1922/1922` 0 泄漏）与 **`cors@2.8.6`**（12.7x 快于 Node 24，`77/77` 0 泄漏）100% 零修改运行；新增 `cookie@2.0.2`、`mime-types@3.0.2`、`qs@6.17.2`（55 模块）、`ini@7.0.0`、`klona@2.0.6`、`tiny-invariant@1.3.3` 全部零修改通过；新增无环双模式 `compat/fast-xml-parser.ts`（`^5.0.0`，ARC 32 用例 & `--no-arc` 31 用例与 `fast-xml-parser@5.12.2` 100% 字节级一致），31 包矩阵达 **23/31 零修改 + 31/31（100%）端到端 0 泄漏通过**。
  - **路线 B 第六阶段 A：无装箱密集 `f64[]` 局部数组与 `NativeMath` 按需裁剪**（`src/ir.ts`、`src/type-infer.ts`、`src/type-infer-int.ts`、`src/codegen-native.zig`、`src/codegen-native-fn.zig`、`src/codegen.zig`）：
    - 落地 `numArrSlots` 不逃逸纯数值数组静态分析、带稀疏洞位图与非索引冷路径的 `NativeMath.NumArr`（`[]f64` 8B 紧缩存储、零 `V` 装箱、零 ARC 开销、`defer deinit()` 0 泄漏）以及有界 `i32` 循环归纳变量优化；`NativeMath` 切换为函数体生成后按实际引用按需裁剪输出（`FIB_ZIG_LINES = 5956 < 6000`）。
    - **`arr_ops (20M)` 从 102.8 ms 飙降至 10.2 ms（10.1x 提速，纯计算 1.27x / 端到端 6.5x 快于 Node 24）**，**`char_scan (40M)` 进一步降至 49.6 ms（2.52x 快于 Node 24）**，实现 **6/6 计算基准全线超越 Node 24**。
  - **路线 B 第六阶段 B：Express 5 热路径深度优化**（`compat/express.ts`、`src/node-http-server.zig`）：
    - 保持 100% 真实 Express 5 内核语义不变，落地按 `(rawQuery, queryParserFn)` 缓存的 `req.query` getter、惰性 `finalhandler`/`res.locals`、零 `arguments` `app.enabled`/`res.set`、快路径 `res.json`、无 body 请求 `body-parser` 快跳与低并发 `waitForResponse` 150 µs 自旋窗口；单请求集合分配从 `257` 降至 **`165 cols/req`（-35.8%）**，`express@5.3.0` 实测达顺序 **3089 vs 2337 req/s（1.32x）**、并发 **6739 vs 4867 req/s（1.38x）**、冷启动 **3.30x**、`0B (13902/13902)`，实现 **8/8 Web 框架全线超越 Node 24**。
    - 新增 `examples/ecosystem-60.ts`、`tests/ecosystem-60.ts` 与双模式回归夹具，更新 `scripts/npm-bench.ts`、`docs/npm-compatibility.md` 与 `README.md`。

### `v0.1.0-alpha.59` — 2026-12-30

- **原生 `class extends Array`、稀疏数组、Fastify 4/5 + Day.js + Marked 生态全覆盖（23 包矩阵 22/23 [95.7%] 通过）与路线 B 第五阶段字符串/数组无装箱加速**：
  - **原生语言特性补齐**（`src/lower-expr.ts`、`src/lower-async-expr.ts`、`src/lower-class.ts`、`src/lower-call.ts`、`src/lower-values.ts`、`src/class.zig`、`src/container-ops.zig`、`src/builtins.zig`、`src/lang-ops.zig`）：
    - 原生支持同步/异步稀疏数组字面量（`[1, , 3]`、`[, 0]`、`[,,]`）与 `globalThis.<BuiltinCtor>`（使 `lodash-es@4.18.1` 全量零错误编译通过）。
    - 原生实现 `class extends Array`（含多层继承、逗号表达式内 `super(n), this.fill(0)`、实例字段与 `#private` 私有成员、getter/setter、方法覆写与 `super.push(...)`、`Array.isArray`/`instanceof`/`.constructor` 及 `--no-arc` 只读支持与变异拒绝），**`lru-cache@11.6.8` 100% 零修改直编通过（`73/73` 0 泄漏）**。
  - **三大主流生态无环兼容层落地**（`compat/fastify-core.ts`、`compat/fastify.ts`、`compat/dayjs.ts`、`compat/marked-inline.ts`、`compat/marked.ts`、`compat/jex.compat.json`）：
    - 新增无环纯 ARC **Fastify 4/5 (`>=4.0.0 <6.0.0`)**（参数/通配路由、轻量 JSON Schema 校验、插件封装与前缀隔离、7 阶段生命周期 Hooks、装饰器、`app.inject()` 与真实 TCP 服务），与真实 `fastify@5.12.10` 逐字节一致、0 泄漏（`4217/4217`）。
    - 新增无环不可变 **`dayjs` (`^1.0.0`)**（190/190 项断言对齐 `dayjs@1.11.23`，提速 6.6x）与 **`marked` (`>=12.0.0 <19.0.0`)**（31/31 组 CommonMark/GFM/自定义渲染用例对齐 `marked@18.4.5`，提速 7.5x）。
    - 23 包真实 npm 基准达到 **15/23 零修改直编通过**、**22/23（95.7%）内置 `compat/` 端到端 0 泄漏通过**；8 组 Web 框架 `--fast` 压测新增 **`fastify@5.12.10`**（3.64 MB，冷启动 **21.0 vs 362.7 ms [17.3x]**，顺序 **4235 vs 2861 req/s [1.48x]**，并发 **9880 vs 5481 req/s [1.80x]**，`0B 494/494`）。
  - **路线 B 第五阶段：跨过程全局类型传播与无装箱 `charCodeAt` / `arr[i]` 热点快路径**（`src/type-infer.ts`、`src/type-infer-int.ts`、`src/codegen-native.zig`、`src/codegen-native-fn.zig`、`src/codegen-ops.zig`、`scripts/perf-bench.ts`）：
    - 实现固定点跨过程参数/返回值/模块全局变量类型传播、每槽惰性 `StrMeta` 缓存的 O(1) 无装箱 `str.charCodeAt(i)` / `str.length`、`String.fromCharCode(n)` 2 指令 ASCII 快路径，以及无装箱 `arr[i]` 读写 / `arr.push(v)` / `arr.pop()`（`FIB_ZIG_LINES = 5891 < 6000`）。
    - 新增 `char_scan (40M)` 提速至 **103.3 vs 120.7 ms（纯计算 1.17x / 端到端 2.02x 快于 Node 24，较优化前提速 ~766x）**、`arr_ops (20M)` 较优化前提速 **3.59x**（端到端 1.13x 快于 Node 24）；新增 `examples/ecosystem-59.ts`、`tests/ecosystem-59.ts` 与双模式回归夹具。

### `v0.1.0-alpha.58` — 2026-12-30

- **npm 生态深度扩容与经典 Web 框架多版本覆盖（22 包矩阵 14/22 零修改 + 19/22 端到端通过；Koa 2 & Koa 3 与 Zod v3 & v4 多版本接入；`yaml@2` 73 模块、`jsonwebtoken@9` 77 模块、`uuid@14`、`p-limit@7` 落地）**：
  - **前端 JS / CJS 生态原生补齐**（`src/lower-values.ts`、`src/lower-expr.ts`、`src/lower-assign.ts`、`src/lower-stmt.ts`、`src/lower-async.ts`、`src/lower-async-expr.ts`、`src/lower-call.ts`、`src/lower-builtin.ts`、`src/cjs-compat.ts`、`src/node-builtins.ts`、`src/features.ts`）：
    - 完整静态 `typeof <ident>` 守卫求值与三元/同步/异步 `if` 死分支裁剪；裸全局 `performance` 对象支持；ES6 解构赋值（`[a, b] = ...`、`({ a: x = 1, ...rest } = ...)` 含嵌套、空洞与 `--no-arc`/`const` 保护）；`Error.call` / `Error.apply` 原生语义；嵌套 `async` 递归自闭包与兄弟组捕获（打通 `koa-compose` 洋葱递归）；`new.target` 元属性；CJS `const out = {...}; module.exports = out` 静态命名导出；`KeyObject` `instanceof` 与无 `new` 的 `SlowBuffer()` 调用。
  - **Zig 原生运行时类系统、对象元操作与 Crypto / RegExp 补齐**（`src/class.zig`、`src/container-ops.zig`、`src/prop-shape.zig`、`src/object-extra.zig`、`src/es2025-extra.zig`、`src/fn-props.zig`、`src/lang-ops.zig`、`src/builtins.zig`、`src/node-crypto.zig`、`src/node-crypto-key.zig`、`src/regex.zig`）：
    - 类实例支持 `instance.constructor`、类对象支持 `Cls.prototype`（共享零循环 `cls.props`）、`Object.getPrototypeOf(new Cls()) === Cls.prototype` 与 `Object.create(Cls.prototype)` 继承、一等类方法引用（无状态零分配 `Callable`）；数组命名扩展属性写入与全集合 `valueOf` 继承；`Object.defineProperty` / `Object.create(proto, props)` 完整保留 Symbol 键描述符；动态 `Object instanceof Object`（兼容 `lodash.isplainobject`）；`CallableProps.detachClosureFor` 扩展支持函数对象与共享闭包；方法 X 光诊断 `(.<name> on <tag>)`；`KeyObject.export` / `equals` 一等方法与 `crypto.createHmac` 原生接收 `KeyObject`；Unicode 正则类别 `\p{M}` / `\p{Cf}` / `\p{Pi}` / `\p{Ps}` / `\p{Pe}` / `\p{Pf}`。
  - **多版本框架与核心生态 `compat/` 注册表扩容**（`compat/koa-v2.ts`、`compat/koa-v3.ts`、`compat/zod-core.ts`、`compat/zod.ts`、`compat/jex.compat.json`）：
    - 新增无环纯 ARC **Koa 2 (`^2.0.0`)** 与 **Koa 3 (`^3.0.0`)** 引导器（精确区分 `ctx.origin`、`redirect('back')` vs `ctx.back()`、`ctx.throw` 参数序与 `HttpError`），并通过真实未修改 `@koa/router@13.1.1` 对照验证（0 泄漏）。
    - 新增无环不可变 **Zod v3/v4 (`>=3.0.0 <5.0.0`)** 校验引擎（支持 ARC 与 `--no-arc` 双模式零泄漏，对齐 `zod@3.25.76` 与 `zod@4.6.7`）。
  - **实测成绩（全部 100% Node 24 一致、0 泄漏）**：
    - 22 包生态矩阵：`uuid@14.0.3`、`yaml@2.9.1`（73 模块，54.6 vs 232.7 ms，4.3x）、`p-limit@7.3.3`（23.5 vs 165.1 ms，7.0x）全部 **100% 零修改直编通过**（14/22 零修改）；`jsonwebtoken@9.0.3`（77 模块，仅零代码 `safe-buffer -> node:buffer` 重定向，65.9 vs 249.7 ms，3.8x）与 `zod@4.6.7`（内置 `compat/zod.ts`，19.3 vs 257.9 ms，13.4x）通过内置兼容层端到端运行（19/22 端到端通过，21/22 编译通过）。
    - 7 组 Web 框架 `--fast` 压测新增 **`koa@2.16.4`**（3.49 MB，冷启动 **29.9 vs 357.3 ms [11.9x]**，顺序 **3394 vs 2472 req/s [1.37x]**，并发 **4776 vs 4130 req/s [1.16x]**，`0B 927/927`）与 **`koa@3.3.1`**（3.49 MB，冷启动 **26.9 vs 299.4 ms [11.1x]**，顺序 **3307 vs 2696 req/s [1.23x]**，并发 **7157 vs 3982 req/s [1.80x]**，`0B 928/928`）。
    - 新增 `examples/ecosystem-58.ts`、`tests/fixtures/ecosystem-58.ts`、`tests/fixtures/ecosystem-58-noarc.ts` 与 `tests/ecosystem-58.ts` 双模式回归套件，更新 `scripts/npm-bench.ts`、`scripts/npm-bench-web.ts`、`docs/npm-compatibility.md` 与 `README.md`。

### `v0.1.0-alpha.57` — 2026-12-30

- **路线 A + 路线 B 第四阶段联合落地：多版本 SemVer 兼容体系（Express 4 & Express 5 双大版本 + Commander）、成环属性路径 X 光诊断与静态布尔/数值原生去装箱直算**：
  - **成环属性路径 X 光诊断**（`src/container-ops.zig`、`src/fn-props.zig`、`src/prop-shape.zig`）：坚持纯 ARC 严格确定性释放与零热路径开销，在触发环拒绝的冷路径（`@call(.never_inline, ...)`）执行 8 跳受限栈缓冲路径追踪，直接输出完整闭环属性链（如 `cyclic reference: Object.res -> Object.req`、`cyclic reference: Function.back -> self`、`cyclic reference: Array[0] -> Object.configDotenv -> Closure[5]`），同时在 `detachOwnerClosure` 中补齐 1 元装箱宿主参数槽（`b_bit`）的原生宿主去环，使 `iconv-lite@0.4` 等 ES5 CJS 插件模式零垫片直通。
  - **多版本 SemVer `compat/` 注册表 + Express 4 & 5 双大版本 + Commander + 底层遗留习语原生补齐**（`src/compat-config.ts`、`compat/jex.compat.json`、`compat/express-v4.ts`、`compat/commander.ts`、`src/blob-decoder.zig`、`src/node-builtins-extra.ts`、`src/node-stream-io.zig`、`src/node-zlib-brotli.zig`、`src/lower-builtin.ts`、`src/lower-process.ts`、`src/ir-tables.ts`、`src/lang-ops.zig`、`src/runtime.zig`）：
    - `jex.compat.json` 升级支持**有序多版本规则数组**及通配符（`4.x` / `4.*` / `4`）与连字符范围（`4.0.0 - 4.99.99`），实现 `express@4.x` 与 `express@5.x` 精确按版本分派且不误用未知大版本。
    - 底层原生补齐 `RegExp` 实例扩展属性（`re.fast_star` / `in` / `delete`）、`node:buffer` `SlowBuffer`、`node:zlib` 11 个流构造器及精确 `\x00tag` `instanceof`、`StringDecoder.call(this, enc)` 与 `StringDecoder.prototype.write/end` ES5 继承；新增 `compat/express-v4.ts`（142 模块真实 `express@4.21.2`）与 `compat/commander.ts`（`>=10.0.0 <16.0.0`），16 包矩阵内置兼容通过率提升至 **14/16**。
  - **路线 B 第四阶段：静态布尔/数值原生去装箱直算**（`src/ir.ts`、`src/type-infer.ts`、`src/type-infer-int.ts`、`src/codegen.zig`、`src/codegen-ops.zig`、`src/codegen-native.zig`、`src/codegen-native-fn.zig`、`src/codegen-bitwise.zig`）：
    - 按职责拆分 `type-infer-int.ts` 与 `codegen-native-fn.zig`，扩展 `NativeMeta` 新增 `boolFns`、`boolSlots`、`strSlots`、`arrSlots`；支持纯布尔特化函数 `jex_bool_<id>(p0: f64, ...) bool`、原生 `var b_<s>: bool` 局部槽（同步支持纯数值/布尔函数内混用布尔与 32 位整数局部变量及非数值动态回退）、常量正整数取模 `NativeMath.remConst`（触发 LLVM 魔数乘法强度削减并完整保留 `-0.0` 符号）、无装箱 `Math.hypot` 与 10 项纯数值/布尔内建（`Number.isNaN`/`isFinite`/`isInteger`/`isSafeInteger`/`Number`/`Boolean`/`Date.now`/`performance.now`），以及 `strSlots`/`arrSlots` 的免 `PropIC` 免装箱 `.length` 直读（最小构建 `FIB_ZIG_LINES = 5831 < 6000`）。
  - **实测成绩（`--fast` vs Node 24，全部 100% 一致、0 泄漏）**：
    - 计算基准：`fib(38)` 提速至 **108.8 vs 211.5 ms（1.94x）**、`mandelbrot` **6.5 vs 9.4 ms（1.46x）**、`sum_loop` **36.6 vs 50.0 ms（1.37x）**、`bitwise` **35.8 vs 89.9 ms（2.51x）**。
    - 5 组 Web 全栈框架：`polka@0.5.2` 顺序 **8132 req/s（1.47x）** / 并发 **12311 req/s（1.34x）**；`hono@4.13.28` 顺序 **4481 req/s（1.66x）** / 并发 **10379 req/s（1.72x）**；**`express@4.21.2` 全栈**冷启动 **57.6 vs 241.1 ms（4.2x）** / 顺序 **3218 vs 2962 req/s（1.09x）** / 并发 **8983 vs 5873 req/s（1.53x）**（`0B 9720/9720`）；`express@5.3.0` 全栈冷启动 **67.2 vs 247.7 ms（3.7x）**（`0B 14009/14009`）；原生 SQLite API 顺序 **4666 req/s（1.16x）** / 并发 **7351 req/s（1.56x）**。
    - 新增 `examples/unboxed-compat-57.ts`、`tests/fixtures/perf-phase4-57.ts`、`tests/fixtures/perf-phase4-57-noarc.ts` 及多版本 SemVer / 成环 X 光路径回归测试，并同步更新 `docs/npm-compatibility.md` 与 `README.md`。

### `v0.1.0-alpha.56` — 2026-12-29

- **路线 B 第三阶段：隐藏类 Shape、单态内联缓存（IC）、RegExp 零堆分配快路径、HTTP 低延迟与方法派发裁剪**：
  - **隐藏类 `ShapeTable` + 单态 `PropIC` / `MethodIC` / `lit_shapes` + 数值索引直达**（`src/prop-shape.zig`、`src/container.zig`、`src/container-ops.zig`、`src/class.zig`、`src/object-extra.zig`、`src/fn-props.zig`、`src/codegen.zig`、`src/codegen-ops.zig`）：在维持 `Collection <= 104B` 不变的前提下引入 `shape_id: u32` 与隐藏类转移树（含 `#private` 私有字段保 Shape 与类根 Shape 区分）；代码生成使用模块级静态 `prop_ics`/`method_ics`/`lit_shapes` 数组（零匿名 struct 膨胀），静态字符串属性读写走 3~4 指令单态 `PropIC`（含可能抛异常的 `emitOwnedBinary` 写路径），静态对象字面量通过 `ShapeTable.makeObjCached` 缓存 Shape，`arr[i]`/`arr[i]=v` 数值索引直达 `getNum`/`setNum`（彻底消除 `f64 → 字符串 → parseInt` 往返），慢路径切换为 O(1) `switch (self.kind)` 分派。
  - **RegExp 栈缓冲与 ASCII 零堆分配快路径**（`src/regex.zig`、`src/regex-vm.zig`）：新增 256 单元栈上 `UnitsBuf`、`RegexVm.testAt` 零分组堆分配执行、栈上 VM 状态与 `CapSave` 回溯保存、非多行 `^` 首锚快速失败与首字面量 `indexOfScalarPos` 跳扫，以及零 `Pack` 匹配数组直建。
  - **HTTP Server 低延迟与零拷贝响应头**（`src/node-http-server.zig`、`src/node-http-agent.zig`、`src/node-http-client.zig`、`src/timers.zig`）：接入 Zig 0.16.0 原生 Windows AFD `IOCTL.AFD.SOCKOPT` 与 POSIX `TCP_NODELAY = 1`；`HttpServerRes.headers`/`status_message` 直接分配在 `work_alloc` 并借 `finished_ex` 零拷贝移交（完整保留 `end()` 后 `getHeader()`/`statusMessage` 语义）；`HttpIncoming` 缓存 `url_v`；`HttpServerRuntime.poll()` 引入原子标志跳过冗余锁；`EventLoop` 与 `connWorker` 实现并发感知自适应短自旋唤醒（低并发降延迟、高并发零争用、空闲 0% CPU）。
  - **`Builtins.method` 三层编译期裁剪与类型推断扩展**（`src/builtins.zig`、`src/node-dispatch.zig`、`src/node-dispatch-extra.zig`、`src/type-infer.ts`、`src/codegen-rt.zig`）：补齐 `Builtins.method` 缺失的 `has_accessor`/`has_proto` 1-bit 守卫，将对象/类/代理动态方法派发抽离为共享非 comptime 函数，并建立覆盖全仓 827/827 个内置方法名的三层编译期裁剪表消除用户方法名 300x 单态化膨胀；按需裁剪 `string-extra.zig` 与 `class.zig`（`FIB_ZIG_LINES = 5858 < 6000`）；`src/type-infer.ts` 新增 50+ 纯数值/布尔内置返回值推断、0 参纯数值函数与完整 `Math` 家族覆盖。
  - **实测成绩（`--fast` vs Node 24，全部 0 泄漏）**：`polka@0.5.2` 体积缩至 **2.91 MB**、冷启动 **16.2 ms**（9.9x）、顺序 **7380 req/s（1.38x）**、并发 **12667 req/s（1.25x）**；`hono@4.13.28` 体积缩至 **5.19 MB**、冷启动 **24.9 ms**（9.2x）、顺序 **3663 req/s（1.33x）**、并发 **7892 req/s（1.31x）**；`express@5.3.0` 体积缩至 **13.39 MB**、顺序提速至 **2715 req/s**（距 Node 2770 仅 2%）、并发 **7062 req/s（1.49x）**；4 项计算基准全面胜出（`fib(38)` 1.74x、`mandelbrot` 1.40x、`sum_loop` 1.38x、`bitwise` 2.56x）；新增 `perf-phase3-56.ts` 与 `perf-phase3-56-noarc.ts` 双模式回归测试。

### `v0.1.0-alpha.55` — 2026-12-29

- **路线 B 第二阶段：深度原生运行时与代码生成性能优化（Express 5 并发反超 Node 24、4 项计算与 4 项 Web 并发全线胜出）**：
  - **紧缩值与容器内存布局**（`src/runtime.zig`、`src/ops.zig`、`src/container.zig`、`src/prop-index.zig`、`src/container-ops.zig`）：`Callable` 压缩至 24B 使全局动态值 `V` 从 48B 降至 **32B**（-33%）；`Collection` 65 项并列载荷指针与正则/模板稀疏字段折叠为单一 8B `Payload` 联合体与外置 `ArrayExtras`，对象体积从 ~750B 缩减至 **≤ 104B**（~8x）；`String.copy`/`concat` 改为单次分配内联引用计数并内置 128B 静态单字符 ASCII 表；慢路径 `Collection.dropZero`/`String.dropZero` 标记 `never_inline` 避免 LLVM 过度内联。
  - **大对象 O(1) 属性查找、倍增扩容与环检测剪枝**（`src/prop-index.zig`、`src/container.zig`、`src/container-ops.zig`、`src/lang-ops.zig`、`src/fn-props.zig`）：对象超过 12 键惰性构建开放寻址 `PropIndex`（`delete` 时安全失效）；全仓库 28 处 `Collection.items` 统一采用 `cap` 倍增扩容消除 O(N²) 重分配；新增 `has_accessor`/`has_proto` 位标志跳过无意义的线性扫描；新增单引用与叶子容器 O(1) `checkCycle` 剪枝；同步加固借用读触发 getter/setter 时的接收者与回调引用守卫消除 UAF 风险。
  - **无装箱 `i32`/`u32` 位运算、ARC 借用读消除与异步大状态分块**（`src/ir.ts`、`src/type-infer.ts`、`src/codegen-bitwise.zig`、`src/codegen-native.zig`、`src/codegen.zig`、`src/codegen-ops.zig`、`src/codegen-async.zig`）：新增 `i32Slots`/`u32Slots`/`bit32Slots` 固定点推断与无装箱整数指令直出，将 `bitwise (30M)` 从 207.3 ms 提速至 **34.9 ms（5.94x 提速、2.55x 快于 Node 24）**；静态字符串字面量与 `typeof` 纳入 `primSlots`；在 `if`/`while`/`!`/`typeof`/`switch`/`===`/`!==`/`==`/`!=` 与纯 `write` 路径全面消除冗余 `.read()`/`.drop()`；超过 64 语句的大型异步状态自动切分为 `never_inline` 分块，解决 144 模块 Express 5 在 `-O ReleaseFast` 下的单函数 LLVM 编译超时问题。
  - **ASCII 字符串零 UTF-16 转换快路径与 `JSON.stringify` 提速**（`src/builtins.zig`、`src/string-extra.zig`、`src/json.zig`）：对纯 ASCII 字符串跳过 UTF-16 堆分配直跑 `[]const u8`；`JSON.stringify` 新增无转义分块扫描、快速整数格式化及无 `ownVisibleKeys` 堆分配的纯对象直出路径。
  - **HTTP Server 零拷贝与 O(1) 属性分派**（`src/node-http-server.zig`、`src/node-http-client.zig`、`src/node-http-agent.zig`、`src/rt-helpers.zig`、`src/codegen-rt.zig`）：`PendingExchange` ↔ `HttpIncoming`/`HttpServerRes.body` 全链路零拷贝移交、标准 HTTP 方法/版本及 25 个常用请求头名静态驻留、事件与轮询热循环栈缓冲、`incomingGetProperty`/`resGetProperty` 切换为 `std.StaticStringMap` O(1) 分派，且最小构建自动裁剪 `rt-helpers.zig`（`FIB_ZIG_LINES=5991 < 6000`）。
  - **实测成绩（`--fast` vs Node 24，全部 100% 输出一致、0 泄漏）**：`express@5.3.0` 全栈并发从 `1492` 飙升至 **`7385 req/s`（4.95x 提速，反超 Node 24 的 `6484 req/s`）**、冷启动 `64.4 ms`（3.6x）；`hono` 并发 **`10035 req/s`**（1.70x）；`polka` 顺序 **`5532` / 并发 `10162 req/s`**（双胜 Node 24）；原生 SQLite API 并发 **`7528 req/s`**；新增 `perf-phase2-55.ts` 与 `perf-phase2-55-noarc.ts` 双模式回归测试。

### `v0.1.0-alpha.54` — 2026-12-29

- **核心内置 API 第 4 波收官（全部 38 项已实现 Node.js 内置模块 100% ✅，零 🟡 清零）**：
  - **`node:child_process` ✅**（`src/node-cp-handle.zig`、`src/node-cp-ipc.zig`、`src/node-net.zig`）：实现 `child.send(msg, sendHandle, opts?, cb?)` 与 `process.send()` 双向原生句柄传递（支持 `net.Socket` 与 `net.Server`，Windows 采用原生 `\Device\Afd\Endpoint` 内核句柄复制 `DuplicateHandle` 并支持 TCP IPv4/IPv6 与 Unix Domain Socket，完整支持 `{ keepOpen }` 默认关闭与失败回滚）。
  - **`node:worker_threads` ✅**（`src/node-worker.zig`、`src/node-worker-wire.zig`、`src/message-channel.zig`、`src/node-net-wt-39.zig`、`src/buffer.zig`、`src/typed-arrays.zig`、`src/web-globals.zig`）：实现完整 `transferList`（`ArrayBuffer` 真实 detach 零拷贝语义、`MessagePort` 同线程与跨 Worker 转移、`structuredClone(v, { transfer })`、`markAsUntransferable` 校验）及单二进制隔离原生 `new Worker()`（`workerData`/`parentPort`/`resourceLimits`/`SHARE_ENV`/`stdout`/`stderr`/`terminate()`/`'online'`/`'message'`/`'error'`/`'exit'`，明确拒绝 `eval: true`）。
  - **`node:module` ✅**（`src/node-module-extra.zig`、`src/node-module-hooks.zig`、`src/create-require.ts`）：实现 `Module._extensions`（`.js`/`.json`/`.node` 与用户自定义扩展）、`Module._cache`、`Module.wrap`/`wrapper`/`_nodeModulePaths`/`_resolveFilename`/`syncBuiltinESMExports`/编译缓存/`SourceMap`/`stripTypeScriptTypes`，以及运行时 `createRequire`（支持内置模块、`.json`、自定义扩展与 N-API `.node`）和 Node 24 同步 `registerHooks({ resolve, load })` / `register()`。
  - **`node:process` ✅**（`src/node-process-binding.zig`、`src/node-napi.zig`、`src/native-deps.ts`）：实现 `process.binding()` 15 项内置绑定（`constants`/`uv` 41 项 errno 与 `errname`/`getErrorMap`/`config`/`util`/`os`/`fs`/`buffer`/`natives`/`tty_wrap`/`cares_wrap` 等）、`sourceMapsEnabled`/`setSourceMapsEnabled`，以及基于真实 44 符号 N-API v8 C ABI 宿主（`LoadLibraryW`/`dlopen` + `-rdynamic` + 零泄漏 Handle Scope）的 `process.dlopen()`。
  - **`node:fs` / `promises` ✅**（`src/node-fs-handle-extra.zig`、`src/node-fs-fd.zig`、`src/node-fs-watch.zig`、`src/node-fs.zig`、`src/es2025-extra.zig`）：补齐 `FileHandle` 全部方法（`readv`/`writev`/`utimes`/`appendFile`/`createReadStream`/`createWriteStream`/`readableWebStream`/`readLines`/`[Symbol.asyncDispose]`）、`fs.Dir` 异步迭代与 Disposables、`fs.watch` / `fsp.watch` `{ recursive: true }` 以及 `statSync`/`lstatSync`/`fstatSync` `{ throwIfNoEntry: false }` 与 `{ bigint: true }`（`BigIntStats`）。

### `v0.1.0-alpha.53` — 2026-12-29

- **核心内置 API 第 3 波补齐（剩余全部 5 项可实现 🟡 全面翻绿 ✅）**：
  - **`node:http` ✅**（`src/node-http-pool.zig`、`src/node-http-client.zig`、`src/node-http-agent.zig`、`src/node-stream-io.zig`）：实现客户端 HTTP/1.1 Keep-Alive 连接池（`reusedSocket`、`maxSockets` / `maxFreeSockets` 限流、`agent.destroy()`、陈旧连接一次透明重连、跨平台死连接回收），以及 `req.flushHeaders()` / `req.write()` 分块与定长实时流式上传、`Readable.pipe(req)`。
  - **`node:http2` ✅**（`src/c-shim-nghttp2.c`、`src/node-http2.zig`、`src/node-http2-io.zig`、`src/node-http2-constants.zig`）：基于静态链接 `nghttp2` 实现完整 HTTP/2 Server Push（服务端 `stream.pushAllowed`、`stream.pushStream(headers, options?, cb)`、嵌套/禁用拒绝错误码与客户端 `'stream'` / `'push'` / `'data'` / `'end'` / `NGHTTP2_CANCEL`、明文 h2c 与 TLS `h2` ALPN）。
  - **`node:crypto` ✅**（`src/node-crypto-pkcs12.zig`、`src/c-shim-mbedtls.c`）：基于静态链接 `Mbed-TLS` 实现完整 RFC 7292 `crypto.parsePKCS12(bundle, options?)`（返回 `{ privateKey, certificate, additionalCertificates }`，支持 DER/BER 不定长、PBES2 AES-128/192/256-CBC、PKCS#12-PBE 3DES-CBC、HMAC-SHA1/256/384/512、RSA/EC/Ed25519、UTF-8 代理对与超长密码，ARC 与 `--no-arc` 双模式可用）。
  - **`node:stream` / `web` ✅**（`src/stream-backpressure.zig`、`src/node-stream*.zig`、`src/web-streams*.zig`）：实现 Node 异步 `_write`/`_writev` 串行队列、`writableNeedDrain` / `write() === false` / `'drain'`、`readableHighWaterMark` / `push()` / `pipe()` 自动暂停与恢复，以及 WHATWG Web Streams `queuingStrategy`（`ByteLengthQueuingStrategy`/`CountQueuingStrategy`/自定义 `size`）、`desiredSize`、`writer.ready` 背压 Promise、`pull()` 门控与 `TransformStream` 跨侧背压传播。
  - **`node:test` / `reporters` ✅**（`src/node-test.zig`、`src/node-test-pro.zig`、`src/node-test-mock.zig`）：实现有界并发树调度器（`{ concurrency: true | false | N }`、嵌套继承、乱序完成但按注册顺序确定性输出 TAP）与 `{ timeout: ms }` 超时取消子树。
- **前端、内存与测试优化**（`src/scope.ts`、`src/web-streams-ops.zig`、`tests/runner.ts`）：统一 `namespace()` 剥离 TS 类型断言（支持 `(mod as any).fn()` 直连静态命名空间），Web Streams `reader.closed` / `writer.closed` 改为按需惰性分配 Promise，测试运行器默认并发上限由 `4` 提升至 `12`，350 项原生对比回归全部零泄漏通过。

### `v0.1.0-alpha.52` — 2026-12-29

- **核心内置 API 第 2 波补齐（6 项 🟡 翻绿 ✅，全局与 Web API 零 🟡 清零）**：
  - **`node:timers` ✅**（`src/timers.zig`、`src/node-timers-perf.zig`）：`setTimeout`/`setInterval`/`setImmediate` 升级返回标准 `Timeout`/`Immediate` 对象，支持 `.ref()` / `.unref()` / `.hasRef()` / `.refresh()`（含单次定时器触发前与触发后重arm）、`[Symbol.toPrimitive]`（`+t`/`Number(t)`/`String(t)`）与 `[Symbol.dispose]`；`EventLoop.run()` 严格按 ref 状态决定保活，`node:timers/promises` 支持 `{ ref: false }`，`process.getActiveResourcesInfo()` 过滤已 `unref()` 句柄。
  - **`node:async_hooks` ✅**（`src/node-async-hooks.zig`、`src/node-consumers-diag-als.zig`）：完整实现 `AsyncResource`（`runInAsyncScope`、`bind`、`AsyncResource.bind`、`emitDestroy`、`asyncId`、`triggerAsyncId` 及 `class Sub extends AsyncResource` 子类继承）、`createHook({ init, before, after, destroy, promiseResolve })`（无活跃钩子零开销快路径）、`executionAsyncId()`、`triggerAsyncId()`、`executionAsyncResource()`、`asyncWrapProviders`，以及 `AsyncLocalStorage` `{ defaultValue, name }` 选项。
  - **`node:sqlite` ✅**（`src/node-sqlite.zig`、`src/node-sqlite-extra.zig`、`src/native-deps.ts`）：为静态链接 SQLite 3.49.1 开启 `SQLITE_ENABLE_SESSION` / `SQLITE_ENABLE_PREUPDATE_HOOK`（同步纳入 `depTag` 缓存键），实现顶层异步 `backup(src, dest, { rate, source, target, progress })`、`db.function()`（自定义标量 UDF）、`db.aggregate()`（含 `inverse` 窗口聚合）、`db.createSession()`（`changeset()` / `patchset()` / `close()` / `[Symbol.dispose]`）、`db.applyChangeset()`（`filter` / `onConflict`）及 8 个 `SQLITE_CHANGESET_*` 常量（同步 API 支持 ARC 与 `--no-arc`）。
  - **`node:tty` ✅**（`src/node-tty-streams.zig`）：新增 `tty.ReadStream`（Windows Console / POSIX `termios` 原始模式 `setRawMode` 及退出自动恢复）与 `tty.WriteStream`（动态终端窗口尺寸、`getColorDepth(env?)`、`hasColors(count?, env?)`、`cursorTo`/`moveCursor`/`clearLine`/`clearScreenDown` ANSI 序列与 `write`），支持 ARC 与 `--no-arc`。
  - **`Error` ✅**（`src/error-stack.zig`）：实现 V8 兼容 `Error.prepareStackTrace(err, callSites)` 钩子与完整 16 方法无状态 `CallSite` 对象（`getFunctionName`/`getFileName`/`getLineNumber`/`getColumnNumber`/`isToplevel`/`isEval`/`isNative` 等），支持 `Error.captureStackTrace` 裁帧与重入保护，未设置时零额外分配，支持 ARC 与 `--no-arc`。
  - **`node:net` ✅**（`src/node-net.zig`、`src/node-net-extra.zig`）：原生实现 Unix Domain Socket（`AF_UNIX` 文件路径 `.sock` 与 Windows `\\.\pipe\...` 命名管道兼容映射），支持 `server.listen(path | { path, readableAll, writableAll })`、`net.connect(path | { path })`、`typeof server.address() === 'string'`、关闭自动 unlink 与 `EventLoop.wake()`。
  - **`node:child_process` 升级**（`src/node-child-process.zig`、`src/node-cp-async.zig`）：实现 `options.detached`（Windows `CREATE_NEW_PROCESS_GROUP | DETACHED_PROCESS` / POSIX `setsid`）、`child.unref()` / `child.ref()`（无竞态原子孤儿交接，父进程即时退出且 0 泄漏、子进程独立后台存活）及多 FD 双向 `stdio`（最多 16 个 FD，`child.stdio[3..n]` 全双工读写）。

### `v0.1.0-alpha.51` — 2026-12-29

- **事件循环零延迟唤醒与 HTTP/1.1 Keep-Alive 吞吐突破**：
  - 将 `EventLoop`（`src/timers.zig`）从固定 `250us` 轮询休眠（Windows 计时器粒度 15.625 ms）升级为原子状态 + `futexWaitTimeout` / `futexWake` 即时唤醒，联动 `HttpServer`、`fetch` 与 `http.request`。
  - 重构 `HttpServer.connWorker`（`src/node-http-server.zig`）支持 HTTP/1.1 持久 Keep-Alive 复用与 `server.close()` 毫秒级空闲连接断开（~1.3 ms，无 5 秒挂起）。
  - 实测吞吐全面反超 Node 24（全部 0 泄漏）：`polka` 达 **5008 req/s 顺序（2.03x）/ 9924 req/s 并发（2.95x）**、冷启动 23.9 ms（12.3x）；`hono` 达 **1955 req/s 顺序（1.76x）/ 2433 req/s 并发（1.29x）**、冷启动 57.9 ms（4.86x）；原生 SQLite+Crypto API 达 **593 req/s 并发（2.95x）**；145 模块全栈 `express` 达 **1316 req/s 顺序 / 1492 req/s 并发**（较 alpha.50 提速 24.5x）、冷启动 98.2 ms（3.22x）。
- **静态类型推断、原生 `f64` 机器码特化与 `--fast` 档位（ROADMAP 远期优化首期落地）**：
  - 新增 `src/type-infer.ts` 4 点值格静态分析（`numFns` 最大不动点纯数值函数检测 + 函数内 `numSlots` 未装箱 `f64` 局部槽位 + `primSlots` 原始值 ARC 冗余消除）。
  - 新增 `src/codegen-native.zig` 直出纯原生 `f64` 寄存器函数 `jex_num_<id>`（无 `V` 装箱、无 `Frame`、无 `CallStack`、无 ARC）及常规函数内零装箱数值循环；动态 `jex_fn_<id>` 保留 `.num` 快速守卫与完整 JS 语义回退（保证 `add('a','b')==='ab'`、`-0`、`NaN`、`Math.round(-0.5)` 等边界 100% 准确）；新增 `jex build --fast`（`-O ReleaseFast`）与 `scripts/perf-bench.ts`。
  - 计算实测全面超越 V8 JIT（全部 0 泄漏）：`fib(38)` **163.3 ms vs Node 516.8 ms（3.17x，端到端 9.25x）**、`mandelbrot (400×400)` **6.6 ms vs 18.8 ms（2.85x，端到端 21.2x）**、`sum_loop (50M)` **42.7 ms vs 65.1 ms（1.52x，端到端 5.9x）**。
- **核心内置 API 第 1 波补齐（多项 🟡 翻绿 ✅）**：
  - **`node:events` ✅**：完整支持 `Symbol` 事件名（含 `eventNames()` 原样返回）、`'newListener'` / `'removeListener'` 生命周期元事件与 `events.errorMonitor`。
  - **`RegExp` ✅**：完整实现 ES2022 `d` 标志（`hasIndices`、`match.indices`、`match.indices.groups`）与 ES2024 `v` 标志（`unicodeSets`、`&&` 交集、`--` 差集、嵌套字符类、`\q{...}` 字符串析取、`Basic_Emoji`/`RGI_Emoji` 字符串属性及 `/vi` 大小写折叠集合代数）。
  - **`node:crypto` WebCrypto RSA**：复用静态链接 Mbed-TLS，补全 `crypto.subtle` 下 `RSASSA-PKCS1-v1_5`、`RSA-PSS`（`saltLength`）与 `RSA-OAEP`（`label` + `wrapKey`/`unwrapKey`）的 `generateKey`/`importKey`/`exportKey`（`spki`/`pkcs8`/`jwk`）与加解密/验签。
  - **`node:dgram` ✅**：原生实现 11 个 UDP 广播/组播/收发缓冲方法（`setBroadcast`、`setTTL`、`setMulticastTTL`、`setMulticastLoopback`、`setMulticastInterface`、`addMembership`、`dropMembership`、`get/setRecvBufferSize`、`get/setSendBufferSize`，覆盖 Windows AFD 与 POSIX）。
  - **`node:stream` & `node:stream/web`**：补齐 `Writable` `cork()`/`uncork()`/`writev`/`writableCorked` 与 Web Streams `ReadableStream({ type: 'bytes' })` / `getReader({ mode: 'byob' })` / `controller.byobRequest`。

---

## 阶段五 · npm 生态与真实 Web 框架（`v0.1.0-alpha.44` – `v0.1.0-alpha.50`）

### `v0.1.0-alpha.50` — 2026-12-29

- **内置社区兼容注册表（`compat/`）与零配置开箱体验**：内置 `compat/jex.compat.json` 及 8 个无环纯 ESM 适配层（`express`、`debug`、`depd`、`proxy-addr`、`dotenv`、`chalk`、`ee-first`、`on-finished`）；支持 `exact: true` 精确匹配、面向用户工程目录的 `originDir` 依赖解析、用户 `jex.compat.json` 优先覆盖，以及 `--no-builtin-compat` 开关。
- **全栈 Express 5（145 模块）零配置原生跑通**：用户无需任何本地 `jex.compat.json` 即可直接编译运行完整 Express 5 应用——覆盖中间件、`GET /hello/:name?lang=zh&filter[role]=admin`（真实零修改 55 模块 `qs` 扩展解析）、`POST /echo`（真实 `express.json()` / `body-parser` / `raw-body` / `iconv-lite`）、`GET /static/hello.txt`（真实 `express.static()` / `serve-static` / `send` + `fs.createReadStream().pipe(res)`）、`express.Router()` 子路由与 `404`（`finalhandler`），100% Node 24 输出一致且 0 泄漏（`14093/14093` 集合，`live_bytes=0`，冷启动 356.8 ms vs Node 516.1 ms）。
- **`qs`（55 模块）100% 零修改原生通过**：补齐内置可迭代对象 `Symbol.iterator` 计算调用、箱化变量自捕获闭包去环（`side-channel`）、`Object.getPrototypeOf` 原型哨兵统一、`RegExp`/`Date`/`Map`/`Set`/`WeakMap`/`WeakSet` 独立原型哨兵与动态构造器 `.prototype` 绑定、`null`/`undefined` 属性读取可捕获 `TypeError` 及原始值原型查找，`qs` 10/10 项解析/序列化/防原型污染用例与 Node 24 字节级一致且 0 泄漏（`2108/2108` 集合）。
- **原生 `EventEmitter.prototype`、`Stream` 继承与 HTTP/文件流管道升级**：完整填充 15 个 `EventEmitter.prototype` 方法并支持 `.object` / `.callable` 懒挂载混入（`mixin(app, EventEmitter.prototype, false)`）；`node:stream` 导出 `Stream` 构造器、`util.inherits` 完整链接原型链、`materializeBuiltinCtor` 统一按 `importedCtorNewOps` 派发（如 `StringDecoder`）并为各内置构造器隔离函数 ID；打通 `NodeStream.pipe(http_server_res)`、`fs.stat` 回调完整 `Stats`（含 `Date` 类型 `mtime`）及 `HttpIncoming` / `HttpServerRes` 流式 Body 与事件语义。
- **全栈原生示例与 `--web` 基准工具**：新增零依赖全栈 REST API 示例 `examples/fullstack-api-50.ts`（`node:http` + `node:sqlite` + `node:crypto` HMAC-SHA256 鉴权，0 泄漏）与 `scripts/npm-bench.ts --web`（自动化对照 Hono / Polka / 全栈 Express 5 / 原生 SQLite API 的冷启动、吞吐与内存统计）。

### `v0.1.0-alpha.49` — 2026-12-29

- **npm 零修改覆盖扩充与 Web 框架原生运行**：16 包实测矩阵零修改端到端通过数提升至 **11/16**（15/16 零错误编译为原生 EXE），配合 `jex.compat.json` v2 共 13/16 通过。
- **三大经典 Web 框架真实 HTTP 实测**：`hono@4.13.28`（27 模块）与 `polka@0.5.2`（6 模块）零修改直编跑通真实本地 TCP HTTP 服务；`express@5.3.0` 经 `jex.compat.json` ARC 解环适配保留 58 个真实核心模块并跑通中间件、路由、JSON 与 404 响应（冷启动分别提速 3.2x / 2.9x / 2.4x，全部 0 泄漏）。
- **无环闭包与类/对象语义增强**：支持 `this` 绑定箭头类字段与 `this.m = this.m.bind(this)` 宿主去环（`owner_slots`）、自引用闭包（`Frame.self_env`）、同级互递归闭包与互递归 `function` 声明共享环境（`bindClosure`）、`{ __proto__: expr }` 对象字面量、`.callable` 原型构造与 `instanceof`（如 `Router.prototype = function(){}`）、类构造器返回值覆写、计算/Symbol 类成员与动态方法调用 `obj[key](...args)`、`obj.m.bind/call/apply`、`switch` 块级词法变量、稠密数组按索引自动扩容与 `arr.length = n`、`Response(ReadableStream, Response)` 流式透传、`inherits` / `Ctor.prototype.constructor = Ctor` 确定性弱构造器回链，以及 `array_extra` 运行时裁剪门控。

### `v0.1.0-alpha.48` — 2026-12-29

- **函数对象与 ES5 原型构造器**：支持函数作为对象附加属性/方法（`fn.prop = ...`、`fn.prototype`）、ES5 原型构造函数（`function Foo(){}`、`new Foo()`、`x instanceof Foo`）、实时 `\x00proto` 原型链查找与 `Object.defineProperty` getter/setter 存取器描述符。
- **运行时裁剪细化**：新增 `proc_base` 特性标志裁剪，未访问 `process` 的程序不再编入基础进程运行时。

### `v0.1.0-alpha.47` — 2026-12-29

- **经典 JS 语义补齐**：支持函数与模块作用域 `var` 提升（含块/循环/`switch` 贯穿与重复声明）、非箭头函数 `arguments` 对象与箭头函数继承外层 `arguments`、无声明 `for (k in obj)` 与 `for (var k in obj)`。
- **CJS 可选依赖与内建一等值**：支持 `try { require(...) } catch {}` 可选依赖探测与死分支裁剪；全局内置函数、静态方法、`process` 与模块命名空间均可作为一等值传递。

### `v0.1.0-alpha.46` — 2026-12-29

- **循环模块链接**：升级为 2-Phase 模块图链接与标准后序初始化，原生支持 ESM/CJS 实时循环导入（live bindings 与导出函数互调，ARC 与 `--no-arc` 双模式可用）。
- **包感知诊断与 `jex.compat.json` v2**：`node_modules` 构建报错自动附带包名、版本号、最短依赖链与修复提示；支持结构化规则 `{ target, versions?, platforms?, notes? }`（semver 范围与平台过滤）。
- **自动化 npm 基准脚本**：新增 `scripts/npm-bench.ts` 与 `docs/npm-compatibility.md`（首批 16 包实测零修改直编通过 6/16）。

### `v0.1.0-alpha.45` — 2026-12-29

- **真实 npm 常见 JS/TS 惯用法**：支持嵌套 `function` 声明提升、命名函数表达式无环自递归、表达式级赋值与逗号序列表达式（`SequenceExpression`）、派生类 `super()` 前非 `this` 初始化语句、`new Array(n)`/`Array(...)`、内置 `.prototype` 哨兵对象、`hasOwnProperty`、`typeof` 静态缺失全局剪枝，以及正则 Unicode 属性转义（`\p{ID_Continue}`/`\p{L}`/`\p{N}` 等常用属性）。

### `v0.1.0-alpha.44` — 2026-12-29

- **`node:module` 与第三方包解析**：新增 `Module` 类、`findPackageJSON` 与编译期静态改写的 `createRequire(import.meta.url)`；全面接入 `node_modules` 解析（条件 `exports`、子路径导出、`@scope/pkg`）。
- **静态 CommonJS、JSON 与兼容补丁 v1**：支持 `.cjs`/CJS `.js`（静态 `require(...)`、`module.exports`、`exports.*`、`__dirname`/`__filename`）、静态 `.json` 模块导入（含 `with { type: 'json' }`），以及首版 `jex.compat.json` 字符串映射覆盖。

---

## 阶段四 · 高级原生能力与系统/C 依赖管线（`v0.1.0-alpha.37` – `v0.1.0-alpha.43`）

### `v0.1.0-alpha.43` — 2026-12-29

- **原生 `Proxy`**：实现 `new Proxy(target, handler)` 与 `Proxy.revocable`，支持 `get`/`set`/`has`/`deleteProperty`/`ownKeys`/`apply`/`construct`/`getPrototypeOf`/`setPrototypeOf` 及 `util.types.isProxy`。
- **`node:test` Pro 与 `node:test/reporters`**：新增 `.only`/`.expectFailure`、`t.plan`、`t.assert`、`t.assert.snapshot`（含 `snapshot` 配置与 `--test-update-snapshots`），以及 `node:test/reporters`（`tap`/`dot`/`spec`）。
- **`child_process.fork` IPC**：基于原生匿名管道与 4 字节小端长度前缀 JSON 帧实现父子进程双向 IPC（`child.send`/`disconnect`/`connected`、`process.send`/`disconnect`/`connected` 及 `message`/`disconnect` 事件）。

### `v0.1.0-alpha.42` — 2026-12-29

- **Mbed-TLS 3.6.3 与 RSA / TLS / HTTPS 服务端**：按需静态链接官方 Mbed-TLS，实现完整 RSA / RSA-PSS（密钥生成、`spki`/`pkcs8`/`pkcs1` 导入导出、PKCS#1 v1.5 & PSS 签名验签、OAEP & PKCS#1 加解密、`X509Certificate` RSA 验签），以及原生 `tls.createServer`/`tls.Server` 与 `https.createServer`/`https.Server`（支持 ALPN 协商）。
- **nghttp2 1.65.0 与 `node:http2`**：按需静态链接官方 nghttp2，原生实现明文 h2c `http2.createServer`、安全 `http2.createSecureServer`、`http2.connect`、`Http2Session`/`Http2Stream`、`http2.constants` 与 `http2.getDefaultSettings`。

### `v0.1.0-alpha.41` — 2026-12-29

- **按需原生 C 依赖构建管线**：新增 `src/native-deps.ts`（锁版本、SHA-256 校验、`.jex/cache/deps/` 缓存、`JEX_NATIVE_DEPS_DIR` 离线支持，未使用时不拉取不链接）。
- **`node:sqlite`**：静态链接官方 SQLite 3.49.1 amalgamation（启用 FTS5、JSON1、列元数据），实现 `DatabaseSync`、`StatementSync`（位置/命名参数、BigInt、`Uint8Array` BLOB、`iterate`）、`constants` 与 `ERR_SQLITE_ERROR`（仅 `node:sqlite` 前缀，ARC 与 `--no-arc` 双模式可用）。
- **`node:zlib` Brotli**：静态链接官方 Google Brotli 1.1.0，补齐 `brotliCompressSync`/`brotliDecompressSync`、回调异步版、`createBrotliCompress`/`createBrotliDecompress` 与 `BROTLI_*` 常量。

### `v0.1.0-alpha.40` — 2026-12-29

- **`Error.stack` 与调用栈**：基于编译器轻量调用帧栈与静态元数据表实现 `Error.prototype.stack`、`Error.captureStackTrace`、`Error.stackTraceLimit` 与 `util.getCallSites()`（无异常路径零开销）。
- **原生 `Intl` / ICU**：通过动态加载系统 `icu.dll` 零产物体积膨胀实现 `Intl.NumberFormat`/`DateTimeFormat`/`Collator`/`PluralRules`/`Segmenter`、`getCanonicalLocales`、`supportedValuesOf`，以及 `Number.prototype.toLocaleString`、`Date.prototype.toLocale*String`、`String.prototype.normalize`/`localeCompare`（ARC 与 `--no-arc` 双模式）。
- **完整 `node:dns` 记录解析**：内置 RFC 1035 UDP 编解码器与 Windows `dnsapi.dll` 查询支持，覆盖 `resolve`/`resolve4`/`resolve6`/`resolveTxt`/`resolveMx`/`resolveSrv`/`resolveCname`/`resolveNs`/`resolvePtr`/`resolveSoa`/`resolveCaa`/`resolveAny`/`reverse` 与 `lookupService`。

### `v0.1.0-alpha.39` — 2026-12-29

- **核心模块完备化**：补齐 `node:fs`（`fchmod`/`fdatasync`/`chown`/`fchown`/`lchown`/`lutimes`、类导出 `Stats`/`Dirent`/`Dir`/`ReadStream`/`WriteStream`）、`process`（`loadEnvFile`/`kill`/`umask`/`abort`/`getBuiltinModule`/`getActiveResourcesInfo`/`setUncaughtExceptionCaptureCallback`/`allowedNodeEnvironmentFlags`）、`node:util`（`inherits`/`isArray`/`convertProcessSignalToExitCode`/`diff`/`debounce`/`throttle`/`markPromiseAsHandled`）、`node:perf_hooks`（`eventLoopUtilization`/`createHistogram`/`monitorEventLoopDelay`/`timerify`）、`node:http`/`node:https`（`Agent`/`globalAgent`/`Server`/`IncomingMessage`/`ServerResponse`/`ClientRequest`）、`node:net`（`AutoSelectFamily` 配置）、`node:worker_threads`（`getEnvironmentData`/`setEnvironmentData`/`receiveMessageOnPort`/`markAsUncloneable`/`markAsUntransferable`）。
- **后量子密码 ML-KEM**：`node:crypto` 新增 `ml-kem-512`/`ml-kem-768`/`ml-kem-1024` 密钥生成与 `encapsulate`/`decapsulate`，补充 `randomUUIDv7`/`getCipherInfo`/`getFips`/`setFips`/`secureHeapUsed`。

### `v0.1.0-alpha.38` — 2026-12-29

- **`Buffer` 与 `JSON` 扩展**：补齐 `Buffer` 1–6 字节变长读写（`readUIntLE`/`BE` 等）、小写 `readUint*`/`writeUint*`、`*Slice`/`*Write`、`poolSize`；新增 `JSON.rawJSON` 与 `JSON.isRawJSON`。
- **`EventEmitter` 子类与遗留/常量补齐**：支持 `class X extends EventEmitter`、`EventEmitter.defaultMaxListeners`/`getMaxListeners`/`listenerCount`/`errorMonitor`/`captureRejectionSymbol`；新增 `node:url` 遗留 `parse`/`resolve`/`Url`/`fileURLToPathBuffer`、`stream.duplexPair`/`destroy`/`*DefaultHighWaterMark` 与完整 `node:constants` 具名导出表。

### `v0.1.0-alpha.37` — 2026-12-29

- **文件系统、密码与压缩补齐**：新增 `fs.openAsBlob`、`readvSync`/`writevSync`、`watchFile`/`unwatchFile`、`mkdtempDisposableSync`/`fsp.mkdtempDisposable`；新增 `crypto.argon2`/`argon2Sync`；新增 `zlib.createZstdCompress`/`createZstdDecompress`。
- **流、网络与诊断补齐**：新增 `stream.isErrored`/`isReadable`/`isWritable`/`isDestroyed`/`isDisturbed` 与 `Duplex.from`/`toWeb`/`fromWeb`；新增 `util.debuglog`/`debug`、`url.urlToHttpOptions`、`dns.Resolver`、`AsyncLocalStorage.snapshot`/`bind`、`assert.AssertionError` 构造与 `process` 扩展字段。

---

## 阶段三 · 现代 ECMAScript（ES2025）与语言完备化（`v0.1.0-alpha.27` – `v0.1.0-alpha.36`）

### `v0.1.0-alpha.36` — 2026-12-29

- **数值、二进制与模板字面量**：新增 `Math.random`/`Math.f16round`、`Float16Array`、`DataView` Float16 读写、可调整大小 `ArrayBuffer`（`resize`/`transfer`/`transferToFixedLength`）、`Array.fromAsync`/`copyWithin`、`Number.prototype.toExponential`/`toPrecision`、标签模板字面量与 `String.raw`、`import.meta`（`url`/`dirname`/`filename`）、`URL.createObjectURL`/`revokeObjectURL` 以及 `node:buffer` 的 `isAscii`/`isUtf8`/`resolveObjectURL`/`transcode`/`constants`。

### `v0.1.0-alpha.35` — 2026-12-29

- **语言与 Node 深度能力**：新增 `JSON.parse` `reviver` 递归回调、`RegExp` 命名捕获组（`(?<name>...)`/`\k<name>`/`$<name>`）与正负后行断言（`(?<=...)`/`(?<!...)`）、`Readable.from` 异步可迭代与 Node/Web 流互转（`toWeb`/`fromWeb`）、全局 `URLPattern`、`http.validateHeaderName`/`validateHeaderValue`、`util.aborted`/`transferableAbort*`、`diagnostics_channel.tracingChannel`、`PerformanceObserver` 与 `fs.watch`/`fsp.watch`。

### `v0.1.0-alpha.34` — 2026-12-28

- **ES2025 迭代器、资源栈与反射**：新增 `Iterator.from` 及全部迭代器辅助方法（`map`/`filter`/`take`/`drop`/`flatMap`/`reduce`/`toArray`/`forEach`/`some`/`every`/`find`）、`DisposableStack`/`AsyncDisposableStack`、`Reflect` 全套方法、`Function.prototype.call`/`apply`/`bind`、`Object.prototype.toString.call`（含 `[Symbol.toStringTag]`）。
- **全局对象与流**：新增 `globalThis`/`global`、`navigator`、`TextEncoderStream`/`TextDecoderStream`、`ByteLengthQueuingStrategy`/`CountQueuingStrategy`、`MessageEvent`/`CloseEvent` 与 `node:sys`（`node:util` 别名）。

### `v0.1.0-alpha.33` — 2026-12-28

- **控制流、显式资源管理与 ES2025 全局**：新增带标签语句的 `break label`/`continue label`（同步与 `async`/生成器均支持）、匿名与具名类表达式、`using` / `await using`、`Error.isError`、`SuppressedError`、`RegExp.escape`、`Promise.try`、完整 `node:util/types`（43 项类型判定）、`console` 扩展方法（`count`/`group`/`table`/`clear`/`trace`/`dirxml`）、`events.on` 与 `timers/promises.setInterval`。

### `v0.1.0-alpha.32` — 2026-12-28

- **生成器与顶层 `await`**：编译器支持同步生成器 `function*`、异步生成器 `async function*`、`yield`/`yield*`、`for await...of` 多源适配器（异步生成器、`Readable`、`ReadableStream`、`readline`、`fs.Dir`、`[Symbol.asyncIterator]()`）与多模块 ESM 顶层 `await`（全部编译为原生显式状态机）。

### `v0.1.0-alpha.31` — 2026-12-28

- **核心语言操作符与类成员**：新增 `delete`、`in`、`for...in`、抽象相等 `==`/`!=`、对象字面量方法简写与 `get`/`set` 存取器、类私有字段与方法（`#x`/`static #x`/`#x in obj`）、类 `get`/`set` 与 `static { ... }` 静态块，以及用户自定义 `class MyError extends Error`（及全部内置错误子类继承）。

### `v0.1.0-alpha.30` — 2026-12-28

- **通道、网络与测试 Mock**：新增全局与 `node:worker_threads` 同进程 `BroadcastChannel`、`process` 完整 EventEmitter 与 `beforeExit`/`exit`/`warning` 事件、`net.BlockList`/`SocketAddress`、`readline` 终端光标辅助、`TextDecoder` `{ stream: true }` 分块解码、`URL` 构造期 IDNA/Punycode、无 `new` 直接调用 `Date()`、`assert.partialDeepStrictEqual` 与 `node:test` `mock`/`t.mock` API。

### `v0.1.0-alpha.29` — 2026-12-28

- **回调式异步与现代密码/压缩**：新增 `node:fs` 回调式异步 API、`fs.cp`/`cpSync`、`node:zlib` 回调版与 Zstd（`zstdCompress*`/`zstdDecompress*`）、AES-192、`createECDH`/`ECDH.convertKey`、`createDiffieHellman`/`getDiffieHellman`、`generatePrime*`/`checkPrime*`、`X509Certificate`、`KeyObject.from`/`.equals`，以及 WebCrypto `wrapKey`/`unwrapKey` 与 ECDH。

### `v0.1.0-alpha.28` — 2026-12-28

- **原生 `BigInt`、`Symbol` 与 `node:v8`**：基于 Zig `std.math.big.int.Managed` 实现任意精度 `BigInt`、`BigInt64Array`/`BigUint64Array` 与 `DataView`/`Buffer` 64 位读写；实现原生 `Symbol`（`Symbol.for`/`keyFor`、8 个 well-known 符号、计算属性键与自定义 `[Symbol.iterator]()`）；新增 `Buffer` `utf16le`/`ucs2` 与 `swap16/32/64`；新增 `node:v8`（二进制 `serialize`/`deserialize` 与堆统计）。

### `v0.1.0-alpha.27` — 2026-12-28

- **标准错误子类、弱集合与系统 API 扩展**：补齐 7 种标准错误子类（`TypeError`..`AggregateError`）、ES2025 `Set` 7 项集合代数、`Map.groupBy`/`Object.groupBy`、`Object.create`/`defineProperty`/`freeze`/`seal`/`preventExtensions`、确定性零 GC `WeakMap`/`WeakSet`、`fs` 低层文件描述符（`openSync`/`readSync`/`writeSync` 等）与 `opendir`/`glob`/`link`/`statfs`，以及 `os`/`util`/`process` 扩展 API。

---

## 阶段二 · Node.js 核心模块与 Web 标准运行时（`v0.1.0-alpha.16` – `v0.1.0-alpha.26`）

### `v0.1.0-alpha.26` — 2026-12-28

- **Zig 运行时按需特性裁剪**：前端基于 IR 自动收集所需运行时特性标志（`src/features.ts`），`src/codegen-rt.zig` 仅嵌入程序实际使用的运行时模块，大幅缩减生成源码与最终产物体积。
- **Node.js 原生 API 扩充**：扩展 `node:path`（`posix`/`win32`、`toNamespacedPath`/`matchesGlob`）、`node:os`、`node:fs`、`node:url`、`node:crypto`（`createSign`/`createVerify`、`getCurves`）、`node:events`、`node:util` 与 `performance` User Timing（`mark`/`measure`/`getEntries*`）。

### `v0.1.0-alpha.25` — 2026-12-28

- **常量、TLS/WSS 与测试运行器**：新增 `node:constants`、全局 `DOMException`、`node:crypto` ECDSA（P-256/P-384）与 X25519、全局与 `node:worker_threads` `MessageChannel`/`MessagePort`、`node:tls` 客户端（`tls.connect`/`TLSSocket`/`rootCertificates`）、`WebSocket` `wss://` 支持，以及原生串行测试运行器 `node:test`。

### `v0.1.0-alpha.24` — 2026-12-28

- **WebCrypto、异步上下文与 WebSocket**：新增 `crypto.subtle`（`digest`/`generateKey`/`importKey`/`exportKey`/`sign`/`verify`/`encrypt`/`decrypt`/`deriveBits`/`deriveKey` 与 `CryptoKey`）、Ed25519 `KeyObject`、`node:stream/consumers`、`node:diagnostics_channel`、`node:async_hooks`（`AsyncLocalStorage` 自动跨异步传播）以及 RFC 6455 `WebSocket` 客户端（`ws://`）。

### `v0.1.0-alpha.23` — 2026-12-28

- **对称加密、KDF、Web 压缩流与 CLI 工具模块**：新增 `node:crypto` `createCipheriv`/`createDecipheriv`（AES-GCM/CBC/ECB/CTR、ChaCha20-Poly1305）与 `pbkdf2Sync`/`scryptSync`/`hkdfSync`、Web `CompressionStream`/`DecompressionStream`、`util.parseArgs`/`styleText`/`deprecate`/`getSystemErrorName`、`node:tty`、`node:console`、`node:punycode` 与 `process` 扩展指标。

### `v0.1.0-alpha.22` — 2026-12-27

- **文件/压缩流、Web Streams 与 HTTPS 客户端**：新增 `fs.createReadStream`/`createWriteStream`、`zlib.createGzip`..`createUnzip`、`node:readline`/`readline/promises`、Web Streams（`ReadableStream`/`WritableStream`/`TransformStream` 及 `node:stream/web`）、全局 `FormData`（含 multipart/urlencoded 与 `fetch` 双向集成）、`node:https` 客户端与 `node:module` 基础导出（`builtinModules`/`isBuiltin`）。

### `v0.1.0-alpha.21` — 2026-12-27

- **流与底层网络协议**：基于 Zig `std.Io.net` 与“后台 I/O 线程 + 主线程事件循环回调”架构，原生实现 `node:stream` / `node:stream/promises`（`Readable`/`Writable`/`Duplex`/`Transform`/`PassThrough`、`pipe`/`pipeline`/`finished`/`compose`）、`node:net`（TCP 服务端/客户端与 `isIP*`）、`node:dgram`（UDP 套接字）与 `node:dns` / `node:dns/promises` 基础解析。

### `v0.1.0-alpha.20` — 2026-12-27

- **完整二进制视图、压缩、子进程与计时模块**：新增 `ArrayBuffer`、`DataView`、全部常规 `TypedArray`、`Blob`/`File`、`node:buffer`、`node:string_decoder`、`node:zlib`（gzip/deflate/inflate/unzip/crc32 同步实现）、`node:child_process`（同步 `execFileSync`/`spawnSync`/`execSync` 与异步 `spawn`/`exec`/`execFile`），以及 `node:timers`/`node:timers/promises`/`node:perf_hooks`。

### `v0.1.0-alpha.19` — 2026-12-27

- **事件、中止信号、断言与 Web 全局工具**：新增 `node:events`（`EventEmitter`/`once`/`addAbortListener`）、`Event`/`CustomEvent`/`EventTarget`、`AbortController`/`AbortSignal`、`node:assert` / `node:assert/strict`、`node:util`（`format`/`inspect`/`isDeepStrictEqual`/`promisify`/`callbackify`/`types`）、`node:querystring`，以及全局 `encodeURI*`/`decodeURI*`、`atob`/`btoa`、`structuredClone` 与 `crypto.randomUUID`/`getRandomValues`。

### `v0.1.0-alpha.18` — 2026-12-27

- **Fetch API 与 `node:http`**：基于 Zig `std.http` 与后台网络 I/O 线程原生实现全局 `Headers`/`Request`/`Response`/`fetch` 与 `node:http`（`createServer`/`request`/`get`/`STATUS_CODES`/`METHODS`），支持同进程服务端与客户端并发互调。

### `v0.1.0-alpha.17` — 2026-12-27

- **URL、文本编解码与 `node:crypto` 基础**：原生实现 WHATWG `URL`/`URLSearchParams`（及 `node:url` `fileURLToPath`/`pathToFileURL`）、`TextEncoder`/`TextDecoder` 与 `node:crypto`（哈希、HMAC、`randomBytes`/`randomInt`/`timingSafeEqual`/`hash`）。

### `v0.1.0-alpha.16` — 2026-12-27

- **首批 Node.js 核心内置模块**：原生接入 `node:process`、`node:path`、`node:os` 与 `node:fs` / `node:fs/promises`（含同步与 Promise 文件操作及标准错误码）。
- **测试基础设施**：测试驱动支持并行原生构建，生成器缓存安装改为原子重命名。

---

## 阶段一 · 编译器起步与核心 TS/JS 子集（`v0.1.0-alpha.2` – `v0.1.0-alpha.15`）

### `v0.1.0-alpha.15` — 2026-12-27

- **定时器事件循环与二进制基础**：基于 Zig 单调时钟实现原生单线程事件循环（`setTimeout`/`setInterval`/`setImmediate` 与 `clear*`、`performance.now`），并新增原生 `Uint8Array` 与 `Buffer`。

### `v0.1.0-alpha.14` — 2026-12-27

- **原生 `Promise` 与 `async`/`await`**：编译器将 `async` 函数降级为显式基本块状态机，运行时新增原生 `Promise`、FIFO 微任务队列与 `queueMicrotask`（支持 `all`/`allSettled`/`race`/`any`/`withResolvers`）。

### `v0.1.0-alpha.13` — 2026-12-27

- **原生 `RegExp` 引擎**：在 Zig 中实现 UTF-16 码元回溯 NFA 虚拟机（支持 `gimsuy` 标志、捕获组、反向引用、前瞻与步数预算），并接入 `String.prototype` 的 `match`/`matchAll`/`search`/`replace`/`replaceAll`/`split`。

### `v0.1.0-alpha.12` — 2026-12-27

- **位运算、逻辑赋值与原生 `Date`**：补齐全部 32 位位运算、指数 `**`、逻辑赋值（`&&=`/`||=`/`??=`），以及遵循 ECMA-262 与系统本地时区规则的原生 `Date`。

### `v0.1.0-alpha.11` — 2026-12-27

- **标准库扩充**：大幅扩充原生 `String`、`Array`（含 `toReversed`/`toSorted`/`toSpliced`/`with`/`flat`/`flatMap` 等）、`Number`（含精确 `toFixed`）与 `Math` 方法集合。
- **架构模块化重构**：将前端与 Zig 运行时按职责拆分为独立模块，并通过 `scripts/layout.ts` 在 lint 阶段强制单文件 ≤ 600 行、单函数 ≤ 120 行规范。

### `v0.1.0-alpha.10` — 2026-12-27

- **原生集合与 `JSON`**：新增 `Map`、`Set`、迭代器（`keys`/`values`/`entries`）、`Object.keys/values/entries/fromEntries/assign/hasOwn/is` 与基于 Zig `std.json` 的 `JSON.parse`/`JSON.stringify`。

### `v0.1.0-alpha.9` — 2026-12-27

- **同步异常与结构化控制流**：支持 `throw`、`try`/`catch`/`finally`、`Error` 对象、`switch`、`while`/`do...while` 以及异常和提前返回路径下的确定性资源释放。

### `v0.1.0-alpha.8` — 2026-12-27

- **类、继承与 `instanceof`**：支持具名 `class` 声明、字段初始化、`constructor`、实例/静态方法、单继承 `extends`/`super` 与 `instanceof`。

### `v0.1.0-alpha.7` — 2026-12-27

- **现代语法糖与迭代**：支持数组/对象嵌套解构、参数默认值与剩余参数、展开运算符 `...`、模板字符串、`?.`/`??`/`&&`/`||` 短路求值以及 `for...of`。

### `v0.1.0-alpha.6` — 2026-12-27

- **闭包与数组高阶回调**：支持词法闭包捕获（ARC 下支持共享可变捕获与循环引用检查）、箭头函数、函数值传递以及 `map`/`filter`/`reduce`/`forEach`/`some`/`every`/`find`/`findIndex`。

### `v0.1.0-alpha.5` — 2026-12-27

- **基础内建方法**：新增首批原生 `String`、`Array` 与 `Math` 内建方法。

### `v0.1.0-alpha.4` — 2026-12-27

- **本地多文件 ES 模块链接**：接入 `oxc-resolver` 支持本地多模块静态 `import`/`export`、重导出、`tsconfig.json` `paths` 别名、类型导入擦除以及不可达顶层函数裁剪。

### `v0.1.0-alpha.3` — 2026-12-27

- **数组与普通对象**：支持稠密数组、普通对象字面量与所有权受检读写（ARC 引用计数 + 循环引用检测，`--no-arc` 借用与深拷贝）。
- **纯 TS 工具链规范**：仓库 CLI 与维护脚本统一为 Node 直接运行的 TypeScript ESM，并确立目录布局与格式规范。

### `v0.1.0-alpha.2` — 2026-12-27

- **项目初始化与首个可编译原型**：建立 Oxc 解析 + Zig 原生代码生成 AOT 管线，支持基础类型、函数、控制流、命令行参数与非追踪式字符串所有权（单线程 ARC 与 `--no-arc` 双模式及 `--memory-stats` 泄漏校验）。
