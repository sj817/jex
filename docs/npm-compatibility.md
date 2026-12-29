# Jex npm 生态兼容性与实测基准

> 测试环境：Windows x64 · Node.js v24.22.1 · Zig 0.16.0 · Jex `v0.1.0-alpha.49`
>
> 复现命令：`node scripts/npm-bench.ts --compat`（所有测试包均隔离安装于 `.jex/cache/npm-bench/`，不会修改仓库 `package.json` 或 `node_modules/`）

## 一、16 个真实主流 npm 包实测矩阵

以下数据全部来自对 npm 官方注册表未修改真实包的端到端实测（编译为独立 Windows x64 原生可执行文件，与 Node 24 逐字节比对 stdout，并开启 `--memory-stats` 验证 `live_bytes=0` 且 `created === destroyed`）：

| 包名 | 版本 | 模式 | 结果 | 编译耗时 (ms) | 产物体积 (KB) | Node 24 (ms) | 原生 EXE (ms) | 集合分配/销毁 | 说明 |
| --- | --- | --- | --- | ---: | ---: | ---: | ---: | --- | --- |
| `ms` | 2.1.3 | 零修改直编 | **PASS** | 3754 | 622 | 112.9 | 14.5 | 6/6 (peak 4) | 与 Node 24 100% 一致，0 泄漏 |
| `nanoid` | 6.0.2 | 零修改直编 | **PASS** | 6577 | 681 | 119.4 | 15.7 | 25/25 (peak 21) | 原生调用 `node:crypto`，0 泄漏 |
| `picocolors` | 1.1.1 | 零修改直编 | **PASS** | 3794 | 593 | 148.4 | 21.4 | 180/180 (peak 180) | CJS 零修改直编，0 泄漏 |
| `minimist` | 1.2.8 | 零修改直编 | **PASS** | 5784 | 808 | 114.1 | 17.0 | 69/69 (peak 29) | CJS 参数解析器直编，0 泄漏 |
| `clsx` | 2.1.1 | 零修改直编 | **PASS** | 3428 | 569 | 151.2 | 27.8 | 4/4 (peak 4) | ESM `var` / `arguments` / `for-in` 直编，0 泄漏 |
| `kleur` | 4.1.5 | 零修改直编 | **PASS** | 3679 | 611 | 171.7 | 24.9 | 142/142 (peak 131) | 子路径 `kleur/colors` 直编，0 泄漏 |
| `escape-html` | 1.0.3 | 零修改直编 | **PASS** | 3120 | 586 | 109.6 | 11.0 | 2/2 (peak 2) | 冷启动提速 **10.0x**，0 泄漏 |
| `mitt` | 3.0.1 | 零修改直编 | **PASS** | 2959 | 577 | 104.1 | 10.9 | 19/19 (peak 14) | ESM 事件总线零修改直编，0 泄漏 |
| `bytes` | 3.1.2 | 零修改直编 | **PASS** | 3668 | 637 | 109.2 | 11.4 | 9/9 (peak 8) | 函数属性 `bytes.parse` 零修改直编，0 泄漏 |
| `pathe` | 2.0.3 | 零修改直编 | **PASS** | 7776 | 1187 | 116.4 | 27.5 | 51/51 (peak 34) | 对象字面量 `{ __proto__ }` 零修改直编，0 泄漏 |
| `semver` | 7.8.6 | 零修改直编 | **PASS** | 25190 | 1306 | 361.3 | 63.9 | 566/566 (peak 225) | **47 模块**循环依赖 + 构造器返回覆写零修改直编，0 泄漏 |
| `pathe` | 2.0.3 | `jex.compat.json` v2 | **PASS** | 2536 | 512 | 119.9 | 10.9 | 0/0 | 零代码重定向到原生 `node:path/posix`（更小更快） |
| `dotenv` | 18.0.10 | `jex.compat.json` v2 | **PASS** | 3539 | 616 | 113.8 | 12.3 | 4/4 (peak 4) | 无环 ESM 补丁，0 泄漏 |
| `chalk` | 6.0.1 | `jex.compat.json` v2 | **PASS** | 5483 | 554 | 248.2 | 27.7 | 11/11 (peak 11) | 无环 ESM 补丁，0 泄漏 |
| `dotenv` | 18.0.10 | 零修改直编 | 编译通过 / 运行期受限 | 10671 | 1255 | 103.3 | 13.2 | - | esbuild IIFE `var A = { configDotenv: M }` 对象-闭包环触发无 GC ARC 环检测 |
| `commander` | 15.1.0 | 零修改直编 | 编译通过 / 运行期受限 | 20602 | 1639 | 118.4 | 41.8 | - | 8 模块全部编译通过；运行期命令树父子双向指针触发环检测 |
| `chalk` | 6.0.1 | 零修改直编 | 编译通过 / 运行期受限 | 15391 | 918 | 351.1 | 66.4 | - | 5 模块全部编译通过；`chalk.red = builder` + `builder[GENERATOR] = chalk` 双向缓存环 |
| `zod` | 4.6.7 | 零修改直编 | 编译通过 / 运行期受限 | 104910 | 5855 | 418.5 | 40.9 | - | **96 模块**全部编译通过；`_.init = init` 与 `init -> _.prototype` 双向引用环 |
| `fast-xml-parser` | 5.12.2 | 零修改直编 | 编译期诊断 | 649 | - | 319.8 | - | - | 上游 `src/util.js:38` ESM 死代码引用了未定义 `exports.isExist` |

**阶段汇总（16 包矩阵）**：
- **11/16** 主流 npm 包 **零修改直编并原生运行 100% 通过**（从 alpha.46 的 6/16 提升至 11/16），冷启动提速 **4.2x ~ 10.0x**，全部 0 泄漏。
- **15/16** 主流 npm 包 **零错误通过前端与 Zig 原生机器码编译**（包括 96 模块的 `zod@4.6.7`、47 模块的 `semver@7.8.6`、8 模块的 `commander@15.1.0`），仅余 1 个为上游包自身 ESM 死代码笔误。
- 配合 `jex.compat.json` v2 补丁后共 **13/16** 包端到端原生运行通过且 0 泄漏。

## 二、经典 Web 框架端到端真实 HTTP 实测

除上述 16 个通用库外，我们在隔离工作区 `.jex/cache/npm-web/` 对三个经典 Node.js / Web 框架构建了包含**中间件、路径参数、Query 解析、JSON / 文本响应、404 处理与真实本地 TCP `http.createServer` + `fetch` 请求**的完整应用，并与 Node 24 逐字节比对：

| 框架 | 版本 | 模式 | 模块数 | 产物体积 | Node 24 (ms) | 原生 EXE (ms) | 提速 | 内存/集合统计 | 验证内容 |
| --- | --- | --- | ---: | ---: | ---: | ---: | ---: | --- | --- |
| **`hono`** | 4.13.28 | **零修改直编** | 27 | 3.05 MB | 179.7 | **56.7** | **3.2x** | 237/237 allocs · 793/793 cols · `live_bytes=0` | 中间件、`GET /hello/:name?lang=zh`、`POST /echo` JSON、`404`、真实 TCP HTTP 服务 |
| **`polka`** | 0.5.2 | **零修改直编** | 6 | 1.35 MB | 185.4 | **63.5** | **2.9x** | 59/59 allocs · 136/136 cols · `live_bytes=0` | `trouter` + `@polka/url`、中间件、`GET /users/:id?role=admin`、`404`、真实 TCP HTTP 服务 |
| **`express`** | 5.3.0 | `jex.compat.json` ARC 适配（保留 58 个真实核心模块） | 58 | 3.90 MB | 375.0 | **153.7** | **2.4x** | 8214/8214 allocs · 9236/9236 cols · `live_bytes=0` | 真实 `express/lib/{application,request,response,utils}`、`router`、`path-to-regexp`、`finalhandler`、`send`、`http-errors`、`etag`、`fresh`、`accepts`、`type-is`、`cookie`、`mime-types`、`statuses`、`once`；中间件、`GET /hello/:name` `res.json`、`GET /text` `res.status(201).send`、真实 404 |
| `express` | 5.3.0 | 零修改直编 | 150 | 8.6 MB | 375.0 | - | - | - | 全部 150 模块零错误编译为原生 EXE；运行期因 Express 显式双向环（`app <-> app.request/response`、`req.res <-> res.req`）、`debug.debug = debug`、`ipaddr.js` 原型自含实例环及 `depd` V8 专属 `Error.prepareStackTrace` 触发保护退出 |

## 三、已支持与明确边界分类

### 已支持的第三方包与 Web 框架核心模式
- `node_modules` 解析（含 `package.json` 条件 `exports`、子路径导出、`@scope/pkg` 作用域包）、静态 CommonJS（含 `try { require(...) } catch {}` 可选依赖探测与死分支裁剪）、静态 `.json` 导入以及 **ESM/CJS 实时循环模块导入**。
- **函数对象与原型继承**：函数动态属性、`fn.prototype`、`new Fn()` ES5 构造器、`x instanceof Fn`（含 `Router.prototype = function() {}` 可调用原型）、实时 `\x00proto` 原型链查找、`{ __proto__: expr }` 字面量、`Object.defineProperty` getter/setter、`Object/Array/String/Number/Function.prototype` 可调用内置原型方法、`inherits` / `Ctor.prototype.constructor = Ctor` 确定性弱构造器回链（零 GC、drop 时同步清理）。
- **无环闭包与现代类语义**：`this` 箭头类字段与 `this.m = this.m.bind(this)` 宿主去环（`owner_slots`）、自引用闭包（`Frame.self_env`）、同级互递归闭包与互递归 `function` 声明共享环境（`bindClosure`）、类计算成员与 Symbol getter/setter、类构造器返回值覆写、计算方法调用 `obj[key](...args)`、成员提取 `obj.m.bind/call/apply`、`switch` 块级词法变量、稠密数组按索引自动扩容与 `arr.length = n`、`Response(ReadableStream, Response)` 流式透传。

### 明确边界（编译期或运行期主动报错，绝不静默退回 JS）
1. **无追踪式 GC 带来的显式引用环限制**：任何运行时形成强引用闭环的对象/闭包图（如 Express 的 `app <-> app.request` 与 `req <-> res`、`chalk.red <-> builder`、`zod` 的 `_.init <-> _`、`ipaddr.js` 的 `IPv4.prototype.SpecialRanges` 存自身实例）都会被 ARC 循环检测拒绝，可通过 `jex.compat.json` 局部解环补丁运行。
2. **V8 / 动态执行专属能力**：`eval`、`new Function`（`node_modules` 内降级为可捕获 `EvalError` 桩）、动态 `require(expr)` / 动态 `import(expr)`、原生 `.node` C++ 插件与 V8 内部 `Error.prepareStackTrace` `CallSite` 对象 API。

## 四、包感知依赖链诊断

当不兼容语法出现在 `node_modules` 内的任意直接或传递依赖时，Jex 会自动解析包名、版本号和最短导入链，并给出 `jex.compat.json` 修复提示：

```text
.../node_modules/fast-xml-parser/src/util.js:38:7  unknown binding exports
  package: fast-xml-parser@5.12.2
  chain: app.ts -> fast-xml-parser@5.12.2/src/fxp.js -> fast-xml-parser@5.12.2/src/validator.js -> fast-xml-parser@5.12.2/src/util.js
  hint: add an override for "fast-xml-parser" in jex.compat.json to supply a compatible shim
```

## 五、使用 `jex.compat.json` v2 社区兼容补丁

在项目目录（编译器自入口目录向上查找）创建 `jex.compat.json`，同时支持 v1 简洁字符串映射与 v2 结构化规则（版本范围、平台过滤、说明）：

```json
{
  "overrides": {
    "pathe": {
      "target": "node:path/posix",
      "versions": "^2.0.0",
      "platforms": ["win32", "linux", "darwin"],
      "notes": "零代码重定向至 Jex 原生 node:path/posix"
    },
    "dotenv": {
      "target": "./shims/dotenv.ts",
      "versions": ">=16.0.0 <19.0.0",
      "notes": "无环 ESM 实现，替换 esbuild __commonJS 闭包环"
    },
    "legacy-pkg": "./shims/legacy.ts"
  }
}
```

- `target`（必填）：相对 `jex.compat.json` 的本地 TS/JS 文件路径、绝对路径或原生 `node:*` 内置模块名。
- `versions`（可选）：semver 范围表达式（支持 `*`、精确版本、`^`、`~`、`>=`/`>`/`<=`/`<`、空格与 `||` 组合）；当检测到 `node_modules` 已安装版本不满足约束时自动跳过并在诊断中附带 `compat:` 说明。
- `platforms`（可选）：目标 `process.platform` 数组（如 `["win32", "linux", "darwin"]`），不匹配当前平台时自动跳过。
- `notes`（可选）：补丁用途与限制说明。
