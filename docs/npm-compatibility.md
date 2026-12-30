# Jex npm 生态兼容性与实测基准

> 测试环境：Windows x64 · Node.js v24.22.1 · Zig 0.16.0 · Jex `v0.1.0-alpha.62`
>
> 复现命令：`node scripts/npm-bench.ts`（31 包原生矩阵；加 `--compat` 运行 `compat/` 对照）与 `node scripts/npm-bench-web.ts --fast`（8 组 Web 框架与全栈 API `--fast` 基准；所有测试包均隔离安装于 `.jex/cache/`，不会修改仓库 `package.json` 或 `node_modules/`）

## 一、31 个真实主流 npm 包实测矩阵

以下数据全部来自对 npm 官方注册表未修改真实包的端到端实测（默认 `ReleaseSmall` 编译为独立 Windows x64 原生可执行文件，与 Node 24 逐字节比对 stdout，并开启 `--memory-stats` 验证 `live_bytes=0` 且 `created === destroyed`）：

| 包名 | 版本 | 模式 | 结果 | 编译耗时 (ms) | 产物体积 (KB) | Node 24 (ms) | 原生 EXE (ms) | 集合分配/销毁 | 说明 |
| --- | --- | --- | --- | ---: | ---: | ---: | ---: | --- | --- |
| `ms` | 2.1.3 | 零修改直编 | **PASS** | 6094 | 767 | 126.7 | 16.1 | 6/6 (peak 4) | 与 Node 24 100% 一致，0 泄漏 |
| `nanoid` | 6.0.2 | 零修改直编 | **PASS** | 6870 | 789 | 133.3 | 13.9 | 25/25 (peak 21) | 原生调用 `node:crypto`，0 泄漏 |
| `picocolors` | 1.1.1 | 零修改直编 | **PASS** | 6315 | 754 | 131.9 | 39.7 | 180/180 (peak 180) | CJS 零修改直编，0 泄漏 |
| `minimist` | 1.2.8 | 零修改直编 | **PASS** | 7919 | 894 | 141.5 | 23.3 | 71/71 (peak 30) | CJS 参数解析器直编，0 泄漏 |
| `clsx` | 2.1.1 | 零修改直编 | **PASS** | 3174 | 559 | 249.0 | 11.4 | 4/4 (peak 4) | ESM `var` / `arguments` / `for-in` 直编，0 泄漏 |
| `kleur` | 4.1.5 | 零修改直编 | **PASS** | 4582 | 664 | 157.5 | 26.8 | 142/142 (peak 131) | 子路径 `kleur/colors` 直编，0 泄漏 |
| `escape-html` | 1.0.3 | 零修改直编 | **PASS** | 4160 | 624 | 113.6 | 16.8 | 2/2 (peak 2) | 冷启动提速 **6.8x**，0 泄漏 |
| `mitt` | 3.0.1 | 零修改直编 | **PASS** | 3831 | 583 | 164.7 | 12.2 | 19/19 (peak 14) | ESM 事件总线零修改直编，0 泄漏 |
| `bytes` | 3.1.2 | 零修改直编 | **PASS** | 4996 | 682 | 135.6 | 14.9 | 9/9 (peak 8) | 函数属性 `bytes.parse` 零修改直编，0 泄漏 |
| `pathe` | 2.0.3 | 零修改直编 | **PASS** | 11574 | 1310 | 154.0 | 30.0 | 51/51 (peak 34) | 对象字面量 `{ __proto__ }` 零修改直编，0 泄漏 |
| `semver` | 7.8.6 | 零修改直编 | **PASS** | 13559 | 1394 | 199.9 | 20.9 | 567/567 (peak 226) | **47 模块**循环依赖 + 构造器返回覆写零修改直编，0 泄漏 |
| `uuid` | 14.0.3 | 零修改直编 | **PASS** | 15454 | 1947 | 179.6 | 21.2 | 15/15 (peak 13) | v4/v5/validate/version 全原生直编，0 泄漏 |
| `yaml` | 2.9.1 | 零修改直编 | **PASS** | 36209 | 3168 | 200.5 | 82.2 | 1358/1358 (peak 397) | **73 模块** `YAML.parse` + `YAML.stringify` 全零修改直编，0 泄漏 |
| `p-limit` | 7.3.3 | 零修改直编 | **PASS** | 20546 | 819 | 421.3 | 59.1 | 128/128 (peak 77) | 异步并发限流器全零修改直编，0 泄漏 |
| `lru-cache` | 11.6.8 | 零修改直编 | **PASS** | 39915 | 1464 | 389.5 | 148.1 | 75/75 (peak 55) | 原生 `class extends Array` + 逗号表达式 `super(e)` 零修改直编，0 泄漏 |
| `lodash-es` | 4.18.1 | 零修改直编 | **PASS** | 39781 | 2472 | 1507.1 | 37.2 | 1922/1922 (peak 1480) | **641 模块** `chunk`/`uniq`/`groupBy`/`cloneDeep` 零修改直编，提速 **40.5x**，0 泄漏 |
| `cookie` | 2.0.2 | 零修改直编 | **PASS** | 9524 | 869 | 178.0 | 24.6 | 13/13 (peak 11) | HTTP Cookie 解析与序列化零修改直编，提速 **7.2x**，0 泄漏 |
| `mime-types` | 3.0.2 | 零修改直编 | **PASS** | 9414 | 961 | 192.9 | 35.5 | 7486/7486 (peak 3562) | 含完整 `mime-db` JSON 数据库零修改直编，0 泄漏 |
| `qs` | 6.17.2 | 零修改直编 | **PASS** | 85102 | 2393 | 207.9 | 474.4 | 1597/1597 (peak 302) | **55 模块**嵌套查询字符串解析器零修改直编，0 泄漏 |
| `ini` | 7.0.0 | 零修改直编 | **PASS** | 55759 | 846 | 1587.1 | 409.5 | 56/56 (peak 18) | INI 配置解析与序列化零修改直编，0 泄漏 |
| `klona` | 2.0.6 | 零修改直编 | **PASS** | 34723 | 842 | 2210.9 | 14.1 | 27/27 (peak 17) | 深拷贝（含 `Set`/嵌套对象）零修改直编，0 泄漏 |
| `tiny-invariant` | 1.3.3 | 零修改直编 | **PASS** | 6003 | 662 | 136.7 | 17.2 | 2/2 (peak 2) | 断言库零修改直编，提速 **7.9x**，0 泄漏 |
| `cors` | 2.8.6 | 零修改直编 | **PASS** | 8565 | 901 | 238.7 | 15.0 | 77/77 (peak 62) | Express/Connect CORS 预检中间件零修改直编，提速 **15.9x**，0 泄漏 |
| `fast-xml-parser` | 5.12.2 | 内置 `compat/` | **PASS** | 10946 | 1031 | 214.3 | 20.3 | 90/90 (peak 36) | 内置无环双模式 XMLParser/Builder/Validator（`^5.0.0`，支持 ARC 与 `--no-arc`），提速 **10.6x**，0 泄漏 |
| `jsonwebtoken` | 9.0.3 | 内置 `compat/` | **PASS** | 40616 | 3438 | 155.4 | 31.5 | 946/946 (peak 360) | **77 模块**（含 `jws`/`jwa`/`lodash.isplainobject`），仅零代码重定向 `safe-buffer -> node:buffer`，0 泄漏 |
| `zod` | 4.6.7 | 内置 `compat/` | **PASS** | 13365 | 1361 | 186.7 | 21.9 | 158/158 (peak 120) | 内置无环 Zod v3/v4 校验引擎（`>=3.0.0 <5.0.0`，支持 ARC 与 `--no-arc`），提速 **8.5x**，0 泄漏 |
| `marked` | 18.4.5 | 内置 `compat/` | **PASS** | 30645 | 1132 | 401.4 | 45.6 | 108/108 (peak 78) | 内置无环 CommonMark/GFM 渲染引擎（`>=12.0.0 <19.0.0`），提速 **8.8x**，0 泄漏 |
| `dayjs` | 1.11.23 | 内置 `compat/` | **PASS** | 17224 | 829 | 316.9 | 110.1 | 28/28 (peak 20) | 内置无环不可变 Day.js v1（`^1.0.0`），提速 **2.9x**，0 泄漏 |
| `pathe` | 2.0.3 | `jex.compat.json` | **PASS** | 2543 | 497 | 133.4 | 12.3 | 0/0 | 零代码重定向到原生 `node:path/posix`（更小更快） |
| `dotenv` | 18.0.10 | 内置 `compat/` | **PASS** | 9484 | 903 | 134.6 | 17.6 | 3/3 (peak 2) | 内置无环 ESM 适配，0 泄漏 |
| `commander` | 15.1.0 | 内置 `compat/` | **PASS** | 10927 | 1063 | 169.8 | 16.2 | 86/86 (peak 49) | 内置无环 CLI 命令树适配（`>=10.0.0 <16.0.0`），0 泄漏 |
| `chalk` | 6.0.1 | 内置 `compat/` | **PASS** | 6421 | 736 | 123.2 | 17.4 | 234/234 (peak 136) | 内置无环链式 ANSI 适配，0 泄漏 |
| `dotenv` | 18.0.10 | 零修改直编 | 编译通过 / 运行期受限 | 16920 | 1417 | 116.3 | 15.9 | - | 成环 X 光诊断：`cyclic reference: Array[0] -> Object.configDotenv -> Closure[5]` |
| `commander` | 15.1.0 | 零修改直编 | 编译通过 / 运行期受限 | 20503 | 1589 | 156.0 | 21.6 | - | 8 模块全部编译通过；运行期命令树父子双向指针触发环检测 |
| `chalk` | 6.0.1 | 零修改直编 | 编译通过 / 运行期受限 | 11193 | 1132 | 131.3 | 30.3 | - | 5 模块全部编译通过；`chalk.red = builder` + `builder[GENERATOR] = chalk` 双向缓存环 |
| `zod` | 4.6.7 | 零修改直编 | 编译通过 / 运行期受限 | 52804 | 5705 | 274.9 | 29.7 | - | **96 模块**全部编译通过；成环 X 光诊断：`Array[0] -> Closure[0] -> Closure[0] -> Closure[2]` |
| `marked` | 18.4.5 | 零修改直编 | 编译通过 / 运行期受限 | 67008 | 2353 | 373.6 | 63.1 | - | 220 条正则与解析器全部编译通过；成环 X 光诊断：`Instance.options -> Object.tokenizer` |
| `dayjs` | 1.11.23 | 零修改直编 | 编译通过 / 运行期受限 | 27331 | 1038 | 500.6 | 43.1 | - | 全部编译通过；成环 X 光诊断：`Array[0] -> Closure.prototype -> Object.parse -> ...` |
| `fast-xml-parser` | 5.12.2 | 零修改直编 | 编译期诊断 | 398 | - | 186.4 | - | - | 上游 `src/util.js:38` ESM 死代码引用了未定义 `exports.isExist` |

**阶段汇总（31 包矩阵）**：
- **23/31** 主流 npm 包 **零修改直编并原生运行 100% 通过**（含 641 模块 `lodash-es@4.18.1`、73 模块 `yaml@2.9.1`、55 模块 `qs@6.17.2`、47 模块 `semver@7.8.6`、`lru-cache@11.6.8`、`cors@2.8.6`、`mime-types@3.0.2`、`cookie@2.0.2`、`ini@7.0.0`、`klona@2.0.6`、`tiny-invariant@1.3.3`、`uuid@14.0.3`、`p-limit@7.3.3` 等），全部 0 泄漏。
- **30/31** 主流 npm 包 **零错误通过前端与 Zig 原生机器码编译**，仅余 `fast-xml-parser` 为上游 ESM 死代码引用未定义 `exports`。
- 配合内置 `compat/` 零配置注册表后共 **31/31（100%）** 包端到端原生运行通过且 0 泄漏（另含 `@koa/router@13.1.1` 100% 零修改原生通过）。

## 二、经典 Web 框架（含 Express 4/5、Koa 2/3 与 Fastify 4/5 多版本）端到端实测

通过 `node scripts/npm-bench-web.ts --fast` 对 7 个真实 Web 框架（含 **Express 4.21.2 / 5.3.0**、**Koa 2.16.4 / 3.3.1** 与 **Fastify 5.12.10** 多框架多版本）及零依赖原生全栈 SQLite API 进行了本地 TCP `http.createServer` + `fetch` 端到端实测（`-O ReleaseFast`，与 Node 24 逐字节比对 stdout，新增 `READY <port> <bootMs>` 内部启动计时，冷启动取 3 次中位数，另测 300 次顺序请求与 10×30 并发吞吐，开启 `--memory-stats` 验证零泄漏）：

| 框架 / 应用 | 版本 | 模式 | 产物体积 | 内部 Boot (Node / Jex) | Node 冷启动 | Jex 冷启动 | 顺序 req/s (Node / Jex) | 并发 req/s (Node / Jex) | 内存/集合统计 | 验证内容 |
| --- | --- | --- | ---: | ---: | ---: | ---: | ---: | ---: | --- | --- |
| **`polka`** | 0.5.2 | **零修改直编**（`--no-builtin-compat`） | 2.69 MB | 81.16 / **1.95 ms** | 213.7 ms | **28.5 ms** (7.5x) | 2535 / **5085** (2.01x) | 4887 / **6060** (1.24x) | 135/135 · `0B` | `trouter` + `@polka/url`、中间件、`GET /users/:id?role=admin`、`404` |
| **`hono`** | 4.13.28 | **零修改直编**（`--no-builtin-compat`） | 5.15 MB | 115.02 / **0.63 ms** | 337.4 ms | **40.4 ms** (8.4x) | 1859 / **2892** (1.56x) | 4169 / **4193** (1.01x) | 761/761 · `0B` | 中间件、`GET /hello/:name?lang=zh`、`POST /echo` JSON、`404` |
| **`fastify` 5** | 5.12.10 | **内置 `compat/` `>=4 <6` 零配置** | 3.54 MB | 227.75 / **2.06 ms** | 385.9 ms | **29.9 ms** (12.9x) | 2981 / **3464** (1.16x) | 5251 / 3894 (0.74x) | 494/494 · `0B` | 插件封装与前缀隔离（`register`）、7 阶段 Hooks、JSON Schema 校验（201/400）、`app.inject()` 与真实 TCP 服务 |
| **`koa` 2** | 2.16.4 | **内置 `compat/` `^2.0.0` 零配置** | 3.35 MB | 112.61 / **0.90 ms** | 358.3 ms | **22.1 ms** (16.2x) | 2483 / **3312** (1.33x) | 4683 / 4278 (0.91x) | 924/924 · `0B` | 异步洋葱中间件、`GET /hello/:name?lang=zh`、`POST /echo`、`ctx.cookies`/`redirect('back')`/`ctx.throw`、`404`（另验证零修改 `@koa/router@13.1.1` 100% 通过） |
| **`koa` 3** | 3.3.1 | **内置 `compat/` `^3.0.0` 零配置** | 3.34 MB | 100.05 / **2.49 ms** | 291.1 ms | **22.5 ms** (12.9x) | 2447 / 2442 (1.00x) | 3966 / **4330** (1.09x) | 925/925 · `0B` | 异步洋葱中间件、`ctx.origin`/`ctx.back()`/严格 `ctx.throw`/`HttpError`、`GET /hello/:name?lang=zh`、`POST /echo`、`404` |
| **`express` 4 全栈** | 4.21.2 | **内置 `compat/` `^4.0.0` 零配置** | 10.37 MB | 166.54 / **10.46 ms** | 306.9 ms | **72.3 ms** (4.24x) | 1862 / **1951** (1.05x) | 3070 / **3558** (1.16x) | 8567/8567 · `0B` | 142 模块真实 `express/lib/router`、`express/lib/application`、`body-parser@1.20`、`raw-body@2.5`、`iconv-lite@0.4`、`destroy@1.2`、`qs`、`express.static()`、`express.Router()`、`finalhandler` |
| **`express` 5 全栈** | 5.3.0 | **内置 `compat/` `^5.0.0` 零配置** | 12.21 MB | 146.09 / **11.91 ms** | 347.3 ms | **74.1 ms** (4.69x) | 2309 / 1825 (0.79x) | 2486 / **4374** (1.76x) | 12707/12707 · `0B` | 145 模块真实 `express/lib/*`、`router`、55 模块 `qs`、`express.json()`、`express.static()`、`express.Router()`、`finalhandler` |
| **原生全栈 SQLite API** | - | 零依赖原生（`examples/fullstack-api-50.ts`） | 3.97 MB | - | 271.0 ms | **37.9 ms** (7.15x) | 2233 / **3547** (1.59x) | 4016 / **6622** (1.65x) | 332/332 · `0B` | `node:http` + `node:sqlite` + `node:crypto` HMAC-SHA256 Bearer 鉴权与完整 CRUD |

> 注：`express@4.21.2` 在默认 `ReleaseSmall` 档位下体积极小（仅 **6.12 MB**），冷启动 **46.4 ms**（5.3x）、并发 **7212 vs Node 6279 req/s（1.15x）**、`0B (9720/9720)`。

## 三、已支持与明确边界分类

### 已支持的第三方包与 Web 框架核心模式
- `node_modules` 解析（含 `package.json` 条件 `exports`、子路径导出、`@scope/pkg` 作用域包）、静态 CommonJS（含 `try { require(...) } catch {}` 可选依赖探测与死分支裁剪）、静态 `.json` 导入以及 **ESM/CJS 实时循环模块导入**。
- **函数对象、原型与历史 Node 生态习语**：函数动态属性、`fn.prototype`、`new Fn()` ES5 构造器、`x instanceof Fn`（含 `Router.prototype = function() {}` 可调用原型）、实时 `\x00proto` 原型链查找、`{ __proto__: expr }`、`Object.defineProperty` getter/setter、`RegExp` 实例扩展属性（如 `re.fast_star`）、`node:buffer` `SlowBuffer`、`node:zlib` 11 个流类构造器、`StringDecoder.call(this, enc)` 与 `StringDecoder.prototype.write/end` ES5 继承、`Ctor.prototype.constructor = Ctor` 确定性弱构造器回链。
- **无环闭包与现代类语义**：`this` 箭头类字段、`this.m = this.m.bind(this)` 及装箱参数闭包 `module.exports = function(obj) { obj.m = () => obj.foo() }` 宿主去环（`owner_slots` 直接槽 + 装箱槽）、自引用闭包（`Frame.self_env`）、互递归闭包与互递归 `function` 共享环境（`bindClosure`）、类计算成员与 Symbol getter/setter、类构造器返回值覆写、计算方法调用 `obj[key](...args)`、`switch` 块级词法变量、稠密数组自动扩容与 `arr.length = n`。

### 明确边界（编译期或运行期主动报错，绝不静默退回 JS）
1. **无追踪式 GC 带来的显式引用环限制**：纯 ARC 模式下任何强引用闭环（如 Express 的 `app <-> app.request` 与 `req <-> res`、`chalk.red <-> builder`、`commander` 命令树父子双向指针、`zod` 的闭包闭环）都会被 ARC 循环检测拒绝，并通过 **成环属性路径 X 光诊断** 直接输出具体闭环链路（如 `cyclic reference: Object.res -> Object.req`、`cyclic reference: Function.back -> self`、`cyclic reference: Array[0] -> Object.configDotenv -> Closure[5]`），便于开发者解环或通过 `jex.compat.json` 多版本规则适配。
2. **动态执行专属能力**：`eval`、`new Function`（`node_modules` 内降级为可捕获 `EvalError` 桩）、动态 JS 执行式 `require(expr)` / `import(expr)` 与 V8 C++ ABI 原生插件（请改用标准 N-API `.node`）。

## 四、包感知依赖链诊断

当不兼容语法出现在 `node_modules` 内的任意直接或传递依赖时，Jex 会自动解析包名、版本号和最短导入链，并给出 `jex.compat.json` 修复提示：

```text
.../node_modules/fast-xml-parser/src/util.js:38:7  unknown binding exports
  package: fast-xml-parser@5.12.2
  chain: app.ts -> fast-xml-parser@5.12.2/src/fxp.js -> fast-xml-parser@5.12.2/src/validator.js -> fast-xml-parser@5.12.2/src/util.js
  hint: add an override for "fast-xml-parser" in jex.compat.json to supply a compatible shim
```

## 五、内置多版本 SemVer `compat/` 注册表与 `jex.compat.json` 社区兼容补丁

Jex 内置多版本社区兼容注册表（位于仓库 `compat/jex.compat.json`），默认作为低优先级回退层自动生效（用户无需任何配置即可直接 `jex build express-app.ts`，无论是 Express 4 还是 Express 5）；使用 `--no-builtin-compat` 可禁用内置注册表，或在项目目录中提供自定义 `jex.compat.json` 覆盖内置规则（用户规则优先级始终高于内置规则）：

- 内置覆盖清单：`express`（多版本有序规则数组：`^5.0.0` → `./express.ts`、`^4.0.0` → `./express-v4.ts`，均设 `exact: true` 保留真实内部子路径与中间件生态）、`koa`（多版本有序规则数组：`^3.0.0` → `./koa-v3.ts`、`^2.0.0` → `./koa-v2.ts`，支持真实 `@koa/router` 零修改直连）、`fastify`（`>=4.0.0 <6.0.0` → `./fastify.ts`，无环插件封装、7 阶段 Hooks、JSON Schema 校验与 `app.inject()`）、`zod`（`>=3.0.0 <5.0.0` → `./zod.ts`，支持 ARC 与 `--no-arc`）、`fast-xml-parser`（`^5.0.0` → `./fast-xml-parser.ts`，支持 ARC 与 `--no-arc`）、`dayjs`（`^1.0.0` → `./dayjs.ts`）、`marked`（`>=12.0.0 <19.0.0` → `./marked.ts`）、`commander`（`>=10.0.0 <16.0.0`）、`safe-buffer` / `safer-buffer`（零代码重定向至 `node:buffer`）、`debug`、`depd`、`proxy-addr`、`dotenv`、`chalk`、`ee-first`、`on-finished`。
- 支持 `exact: true`（仅精确匹配包名而不吞噬子路径导入，如 `express/lib/router`）与 `originDir` 解析（内置补丁内导入的裸包名自动回溯至用户工程的 `node_modules/`）。

在项目目录创建 `jex.compat.json`，支持简洁字符串、单条结构化规则与 **有序多版本规则数组**（按顺序命中首条满足 `versions` 与 `platforms` 的规则；若已安装版本不满足任何规则则安全跳过而不误用其他大版本适配）：

```json
{
  "overrides": {
    "express": [
      {
        "target": "./shims/express-v5.ts",
        "versions": "5.x",
        "exact": true,
        "notes": "Express 5 无环引导器"
      },
      {
        "target": "./shims/express-v4.ts",
        "versions": "4.0.0 - 4.99.99",
        "exact": true,
        "notes": "Express 4 无环引导器"
      }
    ],
    "pathe": {
      "target": "node:path/posix",
      "versions": "^2.0.0",
      "platforms": ["win32", "linux", "darwin"],
      "notes": "零代码重定向至 Jex 原生 node:path/posix"
    },
    "legacy-pkg": "./shims/legacy.ts"
  }
}
```

- `target`（必填）：相对 `jex.compat.json` 的本地 TS/JS 文件路径、绝对路径或原生 `node:*` 内置模块名。
- `versions`（可选）：SemVer 范围表达式，支持 `*`、`x`/`X`、通配符（`4.x`、`4.*`、`4.21.x`、`4`）、连字符范围（`4.0.0 - 4.99.99`）、`^`、`~`、`>=`/`>`/`<=`/`<`/`=`、空格交集与 `||` 并集。
- `platforms`（可选）：目标 `process.platform` 数组（如 `["win32", "linux", "darwin"]`），不匹配当前平台时自动跳过。
- `notes`（可选）：补丁用途与限制说明。
