# Jex npm 生态兼容性与实测基准

> 测试环境：Windows x64（P-core 独占）· WSL2 Linux x64（静态 `musl` ELF）· Node.js v24.22.1 · Bun 1.5.0 · Zig 0.16.0 · Jex `0.5.0-beta.1`
>
> 复现命令：`node scripts/npm-bench.ts`（31 包原生矩阵，加 `--compat` 运行 `compat/` 对照）、`node scripts/npm-bench-web.ts --fast`（8 组 Web 框架与全栈 API `--fast` 基准）与 `node jex.ts build <file> --target linux-x64 --fast`（跨平台静态 `musl` ELF 交叉编译）

## 一、31 个真实主流 npm 包实测矩阵

以下数据全部来自对 npm 官方注册表未修改真实包的端到端实测（默认 `ReleaseSmall` 编译为独立 Windows x64 原生可执行文件，与 Node 24 逐字节比对 stdout，并开启 `--memory-stats` 验证 `live_bytes=0` 且 `created === destroyed`）：

| 包名 / 版本 | 模式与结果 | 编译 / 产物体积 | Node 24 / 原生 EXE | 集合与说明 |
| --- | --- | --- | --- | --- |
| `ms`@2.1.3 | 零修改直编 · **PASS** | 8333 ms / 777 KB | 153.9 / 17.3 ms | 6/6 (peak 4) · 与 Node 24 100% 一致，0 泄漏 |
| `nanoid`@6.0.2 | 零修改直编 · **PASS** | 6777 ms / 799 KB | 154.9 / 15.6 ms | 25/25 (peak 21) · 原生调用 `node:crypto`，0 泄漏 |
| `picocolors`@1.1.1 | 零修改直编 · **PASS** | 5905 ms / 764 KB | 129.0 / 20.2 ms | 180/180 (peak 180) · CJS 零修改直编，0 泄漏 |
| `minimist`@1.2.8 | 零修改直编 · **PASS** | 12923 ms / 903 KB | 119.2 / 32.3 ms | 71/71 (peak 30) · CJS 参数解析器直编，0 泄漏 |
| `clsx`@2.1.1 | 零修改直编 · **PASS** | 12372 ms / 559 KB | 293.8 / 31.0 ms | 4/4 (peak 4) · ESM `var` / `arguments` / `for-in` 直编，0 泄漏 |
| `kleur`@4.1.5 | 零修改直编 · **PASS** | 17193 ms / 662 KB | 502.9 / 90.8 ms | 142/142 (peak 131) · 子路径 `kleur/colors` 直编，0 泄漏 |
| `escape-html`@1.0.3 | 零修改直编 · **PASS** | 19460 ms / 625 KB | 578.6 / 24.2 ms | 2/2 (peak 2) · 冷启动提速 **23.9x**，0 泄漏 |
| `mitt`@3.0.1 | 零修改直编 · **PASS** | 4422 ms / 583 KB | 215.2 / 14.5 ms | 19/19 (peak 14) · ESM 事件总线零修改直编，0 泄漏 |
| `bytes`@3.1.2 | 零修改直编 · **PASS** | 8127 ms / 685 KB | 171.9 / 24.1 ms | 9/9 (peak 8) · 函数属性 `bytes.parse` 零修改直编，0 泄漏 |
| `pathe`@2.0.3 | 零修改直编 · **PASS** | 11937 ms / 1321 KB | 224.2 / 22.7 ms | 51/51 (peak 34) · 对象字面量 `{ __proto__ }` 零修改直编，0 泄漏 |
| `semver`@7.8.6 | 零修改直编 · **PASS** | 29665 ms / 1404 KB | 131.1 / 77.4 ms | 567/567 (peak 226) · **47 模块**循环依赖 + 构造器返回覆写零修改直编，0 泄漏 |
| `uuid`@14.0.3 | 零修改直编 · **PASS** | 30592 ms / 1956 KB | 166.1 / 20.6 ms | 15/15 (peak 13) · v4/v5/validate/version 全原生直编，0 泄漏 |
| `yaml`@2.9.1 | 零修改直编 · **PASS** | 27899 ms / 3142 KB | 188.3 / 26.9 ms | 1358/1358 (peak 397) · **73 模块** `YAML.parse` + `YAML.stringify` 全零修改直编，0 泄漏 |
| `p-limit`@7.3.3 | 零修改直编 · **PASS** | 6180 ms / 828 KB | 121.1 / 14.8 ms | 128/128 (peak 77) · 异步并发限流器全零修改直编，0 泄漏 |
| `lru-cache`@11.6.8 | 零修改直编 · **PASS** | 11892 ms / 1473 KB | 105.9 / 41.1 ms | 75/75 (peak 55) · 原生 `class extends Array` + 逗号表达式 `super(e)` 零修改直编，0 泄漏 |
| `lodash-es`@4.18.1 | 零修改直编 · **PASS** | 19296 ms / 2419 KB | 480.5 / 23.2 ms | 1922/1922 (peak 1480) · **641 模块** `chunk`/`uniq`/`groupBy`/`cloneDeep` 零修改直编，提速 **20.7x**，0 泄漏 |
| `cookie`@2.0.2 | 零修改直编 · **PASS** | 7559 ms / 878 KB | 148.4 / 10.6 ms | 13/13 (peak 11) · HTTP Cookie 解析与序列化零修改直编，提速 **14.0x**，0 泄漏 |
| `mime-types`@3.0.2 | 零修改直编 · **PASS** | 6253 ms / 971 KB | 120.7 / 22.5 ms | 7486/7486 (peak 3562) · 含完整 `mime-db` JSON 数据库零修改直编，0 泄漏 |
| `qs`@6.17.2 | 零修改直编 · **PASS** | 19866 ms / 2380 KB | 147.8 / 20.1 ms | 1597/1597 (peak 302) · **55 模块**嵌套查询字符串解析器零修改直编，提速 **7.4x**，0 泄漏 |
| `ini`@7.0.0 | 零修改直编 · **PASS** | 6494 ms / 855 KB | 111.5 / 10.9 ms | 56/56 (peak 18) · INI 配置解析与序列化零修改直编，提速 **10.2x**，0 泄漏 |
| `klona`@2.0.6 | 零修改直编 · **PASS** | 6612 ms / 851 KB | 108.6 / 9.4 ms | 27/27 (peak 17) · 深拷贝（含 `Set`/嵌套对象）零修改直编，提速 **11.6x**，0 泄漏 |
| `tiny-invariant`@1.3.3 | 零修改直编 · **PASS** | 4751 ms / 671 KB | 135.0 / 11.3 ms | 2/2 (peak 2) · 断言库零修改直编，提速 **11.9x**，0 泄漏 |
| `cors`@2.8.6 | 零修改直编 · **PASS** | 7203 ms / 910 KB | 118.3 / 12.3 ms | 77/77 (peak 62) · Express/Connect CORS 预检中间件零修改直编，提速 **9.6x**，0 泄漏 |
| `fast-xml-parser`@5.12.2 | 内置 `compat/` · **PASS** | 7977 ms / 1037 KB | 131.4 / 10.9 ms | 90/90 (peak 36) · 内置无环双模式 XMLParser/Builder/Validator（`^5.0.0`，支持 ARC 与 `--no-arc`），提速 **12.1x**，0 泄漏 |
| `jsonwebtoken`@9.0.3 | 内置 `compat/` · **PASS** | 32975 ms / 3438 KB | 144.8 / 30.6 ms | 946/946 (peak 360) · **77 模块**（含 `jws`/`jwa`/`lodash.isplainobject`），仅零代码重定向 `safe-buffer -> node:buffer`，0 泄漏 |
| `zod`@4.6.7 | 内置 `compat/` · **PASS** | 16582 ms / 1369 KB | 267.1 / 15.8 ms | 158/158 (peak 120) · 内置无环 Zod v3/v4 校验引擎（`>=3.0.0 <5.0.0`，支持 ARC 与 `--no-arc`），提速 **16.9x**，0 泄漏 |
| `marked`@18.4.5 | 内置 `compat/` · **PASS** | 9153 ms / 1137 KB | 109.0 / 21.9 ms | 108/108 (peak 78) · 内置无环 CommonMark/GFM 渲染引擎（`>=12.0.0 <19.0.0`），提速 **5.0x**，0 泄漏 |
| `dayjs`@1.11.23 | 内置 `compat/` · **PASS** | 5695 ms / 829 KB | 110.8 / 10.2 ms | 28/28 (peak 20) · 内置无环不可变 Day.js v1（`^1.0.0`），提速 **10.9x**，0 泄漏 |
| `pathe`@2.0.3 | `jex.compat.json` · **PASS** | 2358 ms / 497 KB | 124.9 / 11.8 ms | 0/0 · 零代码重定向到原生 `node:path/posix`（更小更快） |
| `dotenv`@18.0.10 | 内置 `compat/` · **PASS** | 7886 ms / 913 KB | 110.7 / 11.9 ms | 3/3 (peak 2) · 内置无环 ESM 适配，0 泄漏 |
| `commander`@15.1.0 | 内置 `compat/` · **PASS** | 8549 ms / 1068 KB | 111.9 / 12.7 ms | 86/86 (peak 49) · 内置无环 CLI 命令树适配（`>=10.0.0 <16.0.0`），0 泄漏 |
| `chalk`@6.0.1 | 内置 `compat/` · **PASS** | 6078 ms / 745 KB | 214.3 / 13.4 ms | 234/234 (peak 136) · 内置无环链式 ANSI 适配，0 泄漏 |
| `dotenv`@18.0.10 | 零修改直编 · 编译通过 / 运行期受限 | 28983 ms / 1427 KB | 142.2 / 13.8 ms | - · 成环 X 光诊断：`cyclic reference: Array[0] -> Object.configDotenv -> Closure[5]` |
| `commander`@15.1.0 | 零修改直编 · 编译通过 / 运行期受限 | 14130 ms / 1591 KB | 118.2 / 14.0 ms | - · 8 模块全部编译通过，运行期命令树父子双向指针触发环检测 |
| `chalk`@6.0.1 | 零修改直编 · 编译通过 / 运行期受限 | 19482 ms / 1142 KB | 607.6 / 41.9 ms | - · 5 模块全部编译通过，`chalk.red = builder` + `builder[GENERATOR] = chalk` 双向缓存环 |
| `zod`@4.6.7 | 零修改直编 · 编译通过 / 运行期受限 | 69004 ms / 5637 KB | 224.1 / 49.7 ms | - · **96 模块**全部编译通过，成环 X 光诊断：`Array[0] -> Closure[0] -> Closure[0] -> Closure[2]` |
| `marked`@18.4.5 | 零修改直编 · 编译通过 / 运行期受限 | 20704 ms / 2338 KB | 141.1 / 26.1 ms | - · 220 条正则与解析器全部编译通过，成环 X 光诊断：`Instance.options -> Object.tokenizer` |
| `dayjs`@1.11.23 | 零修改直编 · 编译通过 / 运行期受限 | 8052 ms / 1048 KB | 117.4 / 16.5 ms | - · 全部编译通过，成环 X 光诊断：`Array[0] -> Closure.prototype -> Object.parse -> ...` |
| `fast-xml-parser`@5.12.2 | 零修改直编 · 编译期诊断 | 309 ms / - KB | 139.6 / - ms | - · 上游 `src/util.js:38` ESM 死代码引用了未定义 `exports.isExist` |

**阶段汇总（31 包矩阵）**：
- **23/31** 主流 npm 包 **零修改直编并原生运行 100% 通过**（含 641 模块 `lodash-es@4.18.1`、73 模块 `yaml@2.9.1`、55 模块 `qs@6.17.2`、47 模块 `semver@7.8.6`、`lru-cache@11.6.8`、`cors@2.8.6`、`mime-types@3.0.2`、`cookie@2.0.2`、`ini@7.0.0`、`klona@2.0.6`、`tiny-invariant@1.3.3`、`uuid@14.0.3`、`p-limit@7.3.3` 等），全部 0 泄漏
- **30/31** 主流 npm 包 **零错误通过前端与 Zig 原生机器码编译**，仅余 `fast-xml-parser` 为上游 ESM 死代码引用未定义 `exports`
- 配合内置 `compat/` 零配置注册表后共 **31/31（100%）** 包端到端原生运行通过且 0 泄漏（另含 `@koa/router@13.1.1` 100% 零修改原生通过）

## 二、经典 Web 框架（含 Express 4/5、Koa 2/3 与 Fastify 4/5 多版本）端到端实测

通过 `node scripts/npm-bench-web.ts --fast` 对 7 个真实 Web 框架（含 **Express 4.21.2 / 5.3.0**、**Koa 2.16.4 / 3.3.1** 与 **Fastify 5.12.10** 多框架多版本）及零依赖原生全栈 SQLite API 进行了本地 TCP `http.createServer` + `fetch` 端到端实测（`-O ReleaseFast`，与 Node 24 逐字节比对 stdout，新增 `READY <port> <bootMs>` 内部启动计时，冷启动取 3 次中位数，另测 300 次顺序请求与 10×30 并发吞吐，开启 `--memory-stats` 验证零泄漏）：

| 框架 / 应用 | 模式与体积 | 内部 Boot / 冷启动 (Node / Jex) | 顺序 / 并发 req/s (Node / Jex) | 集合与验证要点 |
| --- | --- | --- | --- | --- |
| **`polka`**@0.5.2 | **零修改直编**（`--no-builtin-compat`） · 2.68 MB | 59.22 / **0.48 ms** · 198.3 ms / **26.8 ms** (7.4x) | 2687 / **2869** (1.07x) · 3618 / **4363** (1.21x) | 135/135 · `0B` · `trouter` + `@polka/url`、中间件、`GET /users/:id?role=admin`、`404` |
| **`hono`**@4.13.28 | **零修改直编**（`--no-builtin-compat`） · 5.07 MB | 89.76 / **1.13 ms** · 213.5 ms / **31.3 ms** (6.8x) | 2279 / **3047** (1.34x) · 4546 / **6445** (1.42x) | 761/761 · `0B` · 中间件、`GET /hello/:name?lang=zh`、`POST /echo` JSON、`404` |
| **`fastify` 5**@5.12.10 | **内置 `compat/` `>=4 <6` 零配置** · 3.49 MB | 321.61 / **2.02 ms** · 417.4 ms / **56.7 ms** (7.4x) | 2052 / 2028 (0.99x) · 1870 / 1667 (0.89x) | 494/494 · `0B` · 插件封装与前缀隔离（`register`）、7 阶段 Hooks、JSON Schema 校验（201/400）、`app.inject()` 与真实 TCP 服务 |
| **`koa` 2**@2.16.4 | **内置 `compat/` `^2.0.0` 零配置** · 3.31 MB | 128.94 / **0.92 ms** · 361.2 ms / **20.2 ms** (17.9x) | 3076 / **4311** (1.40x) · 7898 / **9278** (1.17x) | 924/924 · `0B` · 异步洋葱中间件、`GET /hello/:name?lang=zh`、`POST /echo`、`ctx.cookies`/`redirect('back')`/`ctx.throw`、`404`（另验证零修改 `@koa/router@13.1.1` 100% 通过） |
| **`koa` 3**@3.3.1 | **内置 `compat/` `^3.0.0` 零配置** · 3.31 MB | 114.47 / **1.85 ms** · 235.5 ms / **34.9 ms** (6.7x) | 2257 / **2994** (1.33x) · 3677 / **4294** (1.17x) | 925/925 · `0B` · 异步洋葱中间件、`ctx.origin`/`ctx.back()`/严格 `ctx.throw`/`HttpError`、`GET /hello/:name?lang=zh`、`POST /echo`、`404` |
| **`express` 4 全栈**@4.21.2 | **内置 `compat/` `^4.0.0` 零配置** · 10.02 MB | 129.61 / **8.57 ms** · 295.9 ms / **53.0 ms** (5.58x) | 2928 / 2923 (1.00x) · 6140 / **6795** (1.11x) | 8567/8567 · `0B` · 142 模块真实 `express/lib/router`、`express/lib/application`、`body-parser@1.20`、`raw-body@2.5`、`iconv-lite@0.4`、`destroy@1.2`、`qs`、`express.static()`、`express.Router()`、`finalhandler` |
| **`express` 5 全栈**@5.3.0 | **内置 `compat/` `^5.0.0` 零配置** · 11.80 MB | 125.53 / **10.98 ms** · 306.2 ms / **58.9 ms** (5.20x) | 2734 / **3508** (1.28x) · 6632 / 5948 (0.90x) | 12707/12707 · `0B` · 145 模块真实 `express/lib/*`、`router`、55 模块 `qs`、`express.json()`、`express.static()`、`express.Router()`、`finalhandler` |
| **原生全栈 SQLite API** | 零依赖原生（`examples/fullstack-api-50.ts`） · 3.95 MB | - · 517.5 ms / **38.2 ms** (13.5x) | 2575 / **3507** (1.36x) · 3825 / **5741** (1.50x) | 332/332 · `0B` · `node:http` + `node:sqlite` + `node:crypto` HMAC-SHA256 Bearer 鉴权与完整 CRUD |

> 注：`express@4.21.2` 在默认 `ReleaseSmall` 档位下体积极小（仅 **6.12 MB**），冷启动 **46.4 ms**（5.3x）、并发 **7212 vs Node 6279 req/s（1.15x）**、`0B (9720/9720)`

## 三、已支持与明确边界分类

### 已支持的第三方包与 Web 框架核心模式
- `node_modules` 解析（含 `package.json` 条件 `exports`、子路径导出、`@scope/pkg` 作用域包）、静态 CommonJS（含 `try { require(...) } catch {}` 可选依赖探测与死分支裁剪）、静态 `.json` 导入以及 **ESM/CJS 实时循环模块导入**
- **函数对象、原型与历史 Node 生态习语**：函数动态属性、`fn.prototype`、`new Fn()` ES5 构造器、`x instanceof Fn`（含 `Router.prototype = function() {}` 可调用原型）、实时 `\x00proto` 原型链查找、`{ __proto__: expr }`、`Object.defineProperty` getter/setter、`RegExp` 实例扩展属性（如 `re.fast_star`）、`node:buffer` `SlowBuffer`、`node:zlib` 11 个流类构造器、`StringDecoder.call(this, enc)` 与 `StringDecoder.prototype.write/end` ES5 继承、`Ctor.prototype.constructor = Ctor` 确定性弱构造器回链
- **无环闭包与现代类语义**：`this` 箭头类字段、`this.m = this.m.bind(this)` 及装箱参数闭包 `module.exports = function(obj) { obj.m = () => obj.foo() }` 宿主去环（`owner_slots` 直接槽 + 装箱槽）、自引用闭包（`Frame.self_env`）、互递归闭包与互递归 `function` 共享环境（`bindClosure`）、类计算成员与 Symbol getter/setter、类构造器返回值覆写、计算方法调用 `obj[key](...args)`、`switch` 块级词法变量、稠密数组自动扩容与 `arr.length = n`

### 明确边界（编译期或运行期主动报错，绝不静默退回 JS）
1. **无追踪式 GC 带来的显式引用环限制**：纯 ARC 模式下任何强引用闭环（如 Express 的 `app <-> app.request` 与 `req <-> res`、`chalk.red <-> builder`、`commander` 命令树父子双向指针、`zod` 的闭包闭环）都会被 ARC 循环检测拒绝，并通过 **成环属性路径 X 光诊断** 直接输出具体闭环链路（如 `cyclic reference: Object.res -> Object.req`、`cyclic reference: Function.back -> self`、`cyclic reference: Array[0] -> Object.configDotenv -> Closure[5]`），便于开发者解环或通过 `jex.compat.json` 多版本规则适配
2. **动态执行专属能力**：`eval`、`new Function`（`node_modules` 内降级为可捕获 `EvalError` 桩）、动态 JS 执行式 `require(expr)` / `import(expr)` 与 V8 C++ ABI 原生插件（请改用标准 N-API `.node`）

## 四、包感知依赖链诊断

当不兼容语法出现在 `node_modules` 内的任意直接或传递依赖时，Jex 会自动解析包名、版本号和最短导入链，并给出 `jex.compat.json` 修复提示：

```text
.../node_modules/fast-xml-parser/src/util.js:38:7  unknown binding exports
  package: fast-xml-parser@5.12.2
  chain: app.ts -> fast-xml-parser@5.12.2/src/fxp.js -> fast-xml-parser@5.12.2/src/validator.js -> fast-xml-parser@5.12.2/src/util.js
  hint: add an override for "fast-xml-parser" in jex.compat.json to supply a compatible shim
```

## 五、内置多版本 SemVer `compat/` 注册表与 `jex.compat.json` 社区兼容补丁

Jex 内置多版本社区兼容注册表（位于仓库 `compat/jex.compat.json`），默认作为低优先级回退层自动生效（用户无需任何配置即可直接 `jex build express-app.ts`，无论是 Express 4 还是 Express 5），使用 `--no-builtin-compat` 可禁用内置注册表，或在项目目录中提供自定义 `jex.compat.json` 覆盖内置规则（用户规则优先级始终高于内置规则）：

- 内置覆盖清单：`express`（多版本有序规则数组：`^5.0.0` → `./express.ts`、`^4.0.0` → `./express-v4.ts`，均设 `exact: true` 保留真实内部子路径与中间件生态）、`koa`（多版本有序规则数组：`^3.0.0` → `./koa-v3.ts`、`^2.0.0` → `./koa-v2.ts`，支持真实 `@koa/router` 零修改直连）、`fastify`（`>=4.0.0 <6.0.0` → `./fastify.ts`，无环插件封装、7 阶段 Hooks、JSON Schema 校验与 `app.inject()`）、`zod`（`>=3.0.0 <5.0.0` → `./zod.ts`，支持 ARC 与 `--no-arc`）、`fast-xml-parser`（`^5.0.0` → `./fast-xml-parser.ts`，支持 ARC 与 `--no-arc`）、`dayjs`（`^1.0.0` → `./dayjs.ts`）、`marked`（`>=12.0.0 <19.0.0` → `./marked.ts`）、`commander`（`>=10.0.0 <16.0.0`）、`safe-buffer` / `safer-buffer`（零代码重定向至 `node:buffer`）、`debug`、`depd`、`proxy-addr`、`dotenv`、`chalk`、`ee-first`、`on-finished`
- 支持 `exact: true`（仅精确匹配包名而不吞噬子路径导入，如 `express/lib/router`）与 `originDir` 解析（内置补丁内导入的裸包名自动回溯至用户工程的 `node_modules/`）

在项目目录创建 `jex.compat.json`，支持简洁字符串、单条结构化规则与 **有序多版本规则数组**（按顺序命中首条满足 `versions` 与 `platforms` 的规则，若已安装版本不满足任何规则则安全跳过而不误用其他大版本适配）：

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

- `target`（必填）：相对 `jex.compat.json` 的本地 TS/JS 文件路径、绝对路径或原生 `node:*` 内置模块名
- `versions`（可选）：SemVer 范围表达式，支持 `*`、`x`/`X`、通配符（`4.x`、`4.*`、`4.21.x`、`4`）、连字符范围（`4.0.0 - 4.99.99`）、`^`、`~`、`>=`/`>`/`<=`/`<`/`=`、空格交集与 `||` 并集
- `platforms`（可选）：目标 `process.platform` 数组（如 `["win32", "linux", "darwin"]`），不匹配当前平台时自动跳过
- `notes`（可选）：补丁用途与限制说明

## 六、11 个零修改开源大包 P-core 三方实测（`--no-builtin-compat`）

以下数据来自同机 Windows x64 P-core 空载独占实测（Jex `--fast` vs Node.js v24.22.1 vs Bun 1.5.0），全部 **100% 校验和对齐**，且 `--memory-stats` 验证 **`live_bytes = 0`、`created == destroyed`**：

| 包名 / 版本 | 产物体积 | Jex `--fast`（吞吐 / 耗时） | Node.js v24.22.1 · Bun 1.5.0 | Peak RSS（Jex / Node / Bun）· 哈希 |
| --- | ---: | --- | --- | --- |
| `@trpc/server@11.37.2` | 5.12 MB | 4,599 req/s / 86.97 ms | Node 155.38 ms (2,574 req/s) · Bun 106.58 ms (3,753 req/s) | 9.65 / 86.49 / 49.71 MB (`0xd77d1487`) |
| `serve-handler@6.1.8` | 4.93 MB | 2,844 req/s / 175.79 ms | Node 228.13 ms (2,192 req/s) · Bun 200.35 ms (2,496 req/s) | 12.36 / 85.06 / 51.14 MB (`0xdb4a9769`) |
| `graphql@17.2.0` | 10.97 MB | 546 ops/s / 915.38 ms（单次冷查询 `2.97 ms` / `10.80 MB`） | Node 126.55 ms (3,951 ops/s) · Bun 120.91 ms (4,135 ops/s) | 13.67 / 92.71 / 66.31 MB (`0x9df936c9`) |
| `date-fns@4.4.0` | 2.28 MB | 57,101 ops/s / 87.56 ms | Node 62.19 ms (80,395 ops/s) · Bun 17.95 ms (278,612 ops/s) | 6.50 / 464.97 / 44.18 MB (`0x58452570`) |
| `valibot@1.6.0` | 1.79 MB | 272,941 ops/s / 18.32 ms | Node 5.93 ms (842,829 ops/s) · Bun 10.23 ms (488,849 ops/s) | 5.04 / 65.71 / 28.72 MB (`0xdae9ee01`) |
| `superjson@2.2.7` | 2.81 MB | 19,195 ops/s / 104.19 ms | Node 29.02 ms (68,922 ops/s) · Bun 35.91 ms (55,690 ops/s) | 6.26 / 66.07 / 48.42 MB (`0xe5b88c55`) |
| `highlight.js@11.13.0` | 10.85 MB | 2,422 ops/s / 165.14 ms | Node 43.85 ms (9,122 ops/s) · Bun 54.72 ms (7,310 ops/s) | 28.83 / 89.90 / 56.83 MB (`0x4df8df7d`) |
| `sucrase@3.35.1` | 5.97 MB | 1,049 ops/s / 190.66 ms | Node 30.38 ms (6,582 ops/s) · Bun 41.60 ms (4,808 ops/s) | 11.68 / 74.15 / 57.72 MB (`0x4d8363e5`) |
| `terser@5.51.4` | 11.80 MB | 155 ops/s / 323.23 ms | Node 80.23 ms (623 ops/s) · Bun 94.57 ms (529 ops/s) | 15.05 / 89.72 / 86.42 MB (`0x6ae97e3d`) |
| `acorn@8.19.2` | 4.73 MB | 239 ops/s / 837.56 ms | Node 91.97 ms (2,175 ops/s) · Bun 83.66 ms (2,391 ops/s) | 14.32 / 72.79 / 73.42 MB (`0xc0cf4e65`) |
| `markdown-it@15.3.0` | 4.74 MB | 43.2 ops/s / 4,626.81 ms | Node 315.49 ms (634 ops/s) · Bun 343.07 ms (583 ops/s) | 37.73 / 99.26 / 82.48 MB (`0x9bf77a05`) |

## 七、跨平台构建与 Linux 静态 `musl` ELF 实测

Jex 支持 `--target windows-x64 | linux-x64 | linux-arm64 | macos-arm64`（亦支持任意原生 Zig Target Triple），Linux 默认产出零依赖静态 `musl` ELF：

| `--target` 参数 | Zig Target Triple | 产出格式 | `fib` `--fast` 体积 |
| --- | --- | --- | ---: |
| `windows-x64` | `x86_64-windows-gnu` | Windows PE (`.exe`) | 656.5 KB |
| `linux-x64` | `x86_64-linux-musl` | 零依赖静态 `musl` ELF | 401.7 KB |
| `linux-arm64` | `aarch64-linux-musl` | 零依赖静态 `musl` ELF | 369.7 KB |
| `macos-arm64` | `aarch64-macos` | macOS ARM64 Mach-O | 281.0 KB |

WSL2 Linux x64 静态 `musl` ELF 实测：

| 实测项 | 产物体积 | 峰值 RSS | 实测结果 | 校验 |
| --- | ---: | ---: | --- | --- |
| `@trpc/server@11.37.2` | 4.71 MB | 4.97 MB | **6,183 req/s**（`64.69 ms`） | `hash=0xd77d1487` |
| `serve-handler@6.1.8` | 4.48 MB | 6.08 MB | **8,007 req/s**（`62.44 ms`） | `hash=0xdb4a9769` |
| C 原生依赖静态交叉归档 | 3.09 MB | 3.75 MB | `sqlite + crypto + brotli` 全部通过 | `SQLITE_OK` / `SHA256` / `HMAC256` / `BROTLI_OK` |
| `posix-full-probe` | 1.22 MB | 1.11 MB | POSIX 系统调用全探测通过 | `POSIX_PROBE_OK linux x64` |

## 八、新增 7 个零修改直编生态包（`--no-builtin-compat`）

以下 7 个包在 `--memory-stats`（`live_bytes=0, created == destroyed`）与 `--fast` 双模式下与 Node.js / Bun 哈希 100% 一致：

| 包名 / 版本 | 领域说明 | 模式 | 校验哈希 | 泄漏 |
| --- | --- | --- | --- | --- |
| `picomatch@4.0.7` | Glob 匹配引擎 | 零修改直编 | `0xcf12ad50` | `0B` |
| `entities@8.1.0` | HTML/XML 实体编解码 | 零修改直编 | `0x2c2a7d24` | `0B` |
| `ipaddr.js@1.9.1` | IPv4/IPv6 CIDR 解析 | 零修改直编 | `0x337bedb8` | `0B` |
| `content-type@1.0.5` | RFC 7231 媒体类型解析 | 零修改直编 | `0xd1c574aa` | `0B` |
| `etag@1.8.1` | HTTP ETag 生成 | 零修改直编 | `0x2b01a222` | `0B` |
| `negotiator@0.6.5` | HTTP 内容协商 | 零修改直编 | `0x5b66a17f` | `0B` |
| `range-parser@1.2.1` | HTTP Range 头解析 | 零修改直编 | `0x526aeb55` | `0B` |

> 汇总：截至目前全仓已通过 `jex build` 端到端验证的唯一 npm 包共 **55 个唯一包 / 57 个已验证版本组合**（其中 **45 个零修改原生直编 `--no-builtin-compat`**）
