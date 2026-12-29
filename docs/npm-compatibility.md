# Jex npm 生态兼容性与实测基准

> 测试环境：Windows x64 · Node.js v24.22.1 · Zig 0.16.0 · Jex `v0.1.0-alpha.46`
>
> 复现命令：`node scripts/npm-bench.ts --compat`（所有测试包均隔离安装于 `.jex/cache/npm-bench/`，不会修改仓库 `package.json` 或 `node_modules/`）

## 一、16 个真实主流 npm 包实测矩阵

以下数据全部来自对 npm 官方注册表未修改真实包的端到端实测（编译为独立 Windows x64 原生可执行文件，与 Node 24 逐字节比对 stdout，并开启 `--memory-stats` 验证 `live_bytes=0` 且 `created === destroyed`）：

| 包名 | 版本 | 模式 | 结果 | 编译耗时 (ms) | 产物体积 (KB) | Node 24 (ms) | 原生 EXE (ms) | 集合分配/销毁 | 说明 |
| --- | --- | --- | --- | ---: | ---: | ---: | ---: | --- | --- |
| `ms` | 2.1.3 | 零修改直编 | **PASS** | 3282 | 611 | 105.7 | 13.5 | 6/6 (peak 4) | 与 Node 24 100% 一致，0 泄漏 |
| `nanoid` | 6.0.2 | 零修改直编 | **PASS** | 3600 | 664 | 95.6 | 9.6 | 25/25 (peak 21) | 原生调用 `node:crypto`，0 泄漏 |
| `picocolors` | 1.1.1 | 零修改直编 | **PASS** | 2956 | 585 | 103.7 | 23.2 | 180/180 (peak 180) | CJS 零修改直编，0 泄漏 |
| `minimist` | 1.2.8 | 零修改直编 | **PASS** | 3764 | 696 | 91.8 | 15.3 | 69/69 (peak 28) | CJS 参数解析器直编，0 泄漏 |
| `kleur` | 4.1.5 | 零修改直编 | **PASS** | 3141 | 604 | 96.8 | 19.7 | 142/142 (peak 131) | 子路径 `kleur/colors` 直编，0 泄漏 |
| `escape-html` | 1.0.3 | 零修改直编 | **PASS** | 2663 | 552 | 87.7 | 8.1 | 2/2 (peak 2) | 冷启动提速 **10.8x**，0 泄漏 |
| `pathe` | 2.0.3 | `jex.compat.json` v2 | **PASS** | 2246 | 512 | 90.4 | 9.9 | 0/0 | 零代码重定向到原生 `node:path/posix` |
| `dotenv` | 18.0.10 | `jex.compat.json` v2 | **PASS** | 3179 | 610 | 106.1 | 13.2 | 4/4 (peak 4) | 无环 ESM 补丁，0 泄漏 |
| `chalk` | 6.0.1 | `jex.compat.json` v2 | **PASS** | 2320 | 523 | 92.9 | 12.8 | 11/11 (peak 11) | 无动态原型链 ESM 补丁，0 泄漏 |
| `dotenv` | 18.0.10 | 零修改直编 | 编译通过 / 运行期受限 | 9405 | 1225 | 89.6 | 15.6 | - | esbuild `__commonJS` 对象-闭包环触发无 GC ARC 环检测 |
| `commander` | 15.1.0 | 零修改直编 | 编译通过 / 运行期受限 | 11268 | 1519 | 96.3 | 15.7 | - | 8 模块全部编译通过；运行期命令树父子双向指针触发环检测 |
| `bytes` | 3.1.2 | 零修改直编 | 编译通过 / 运行期受限 | 3257 | 627 | 89.8 | 10.4 | - | 在函数值上动态挂属性（`bytes.parse = ...`）尚不支持 |
| `clsx` | 2.1.1 | 零修改直编 | 编译期诊断 | 195 | - | 100.3 | - | - | ESM 中使用了 `var`、`arguments` 与无声明 `for-in` |
| `mitt` | 3.0.1 | 零修改直编 | 编译期诊断 | 151 | - | 96.4 | - | - | ESM 打包产物中使用了 `var` 声明 |
| `pathe` | 2.0.3 | 零修改直编 | 编译期诊断 | 155 | - | 91.7 | - | - | 内嵌打包产物含 `var`（推荐直接映射 `node:path/posix`） |
| `fast-xml-parser` | 5.12.2 | 零修改直编 | 编译期诊断 | 228 | - | 109.4 | - | - | 上游 `src/util.js:38` ESM 死代码引用了未定义 `exports.isExist` |
| `semver` | 7.8.6 | 零修改直编 | 编译期诊断 | 207 | - | 109.4 | - | - | 已穿透循环导入，止于 `constructor` 返回替代对象 |
| `chalk` | 6.0.1 | 零修改直编 | 编译期诊断 | 177 | - | 93.1 | - | - | 依赖 `constructor` 返回可调用函数与 `Function.prototype` 链 |
| `zod` | 4.6.7 | 零修改直编 | 编译期诊断 | 280 | - | 133.4 | - | - | 已穿透循环导入，依赖函数构造器 `.prototype` 动态赋值与 `Error` 值对象 |

**核心观察**：
- **冷启动延迟**：已通过的 6 个零修改原生程序冷启动为 **8.1 ms ~ 23.2 ms**，对比 Node.js 24 的 **87.7 ms ~ 105.7 ms** 提速 **4.5x ~ 10.8x**。
- **产物体积**：独立原生 Windows x64 EXE 为 **512 KB ~ 696 KB**，零 V8 / Node.js 依赖，无 `node_modules`。
- **内存安全性**：所有 `PASS` 项均在 `--memory-stats` 校验下达到 `live_bytes=0`、`allocated === freed` 与 `created === destroyed`。

## 二、已支持与明确边界分类

### 已支持的第三方包模式
- `node_modules` 解析（含 `package.json` 条件 `exports`、子路径导出、`@scope/pkg` 作用域包）。
- 静态 CommonJS（`.cjs` / CJS `.js`、静态 `require()`、`module.exports`、`exports.*`、`__dirname` / `__filename`、`var` 兼容）与静态 `.json` 导入。
- **实时循环模块导入（ESM / CJS）**：采用 2-Phase 模块图链接与标准后序初始化，支持双向/多模块循环导入、live bindings 与导出函数互调（ARC 与 `--no-arc` 双模式均支持）。
- 高频真实 JS/TS 惯用法：表达式级赋值与解构赋值、逗号序列、命名函数表达式无环自递归、块级嵌套函数声明提升与拓扑序初始化、块内前向闭包捕获、一等全局函数与静态方法、一等 `process` 与模块命名空间、`new Array(n)`、内置 `.prototype` 哨兵、`hasOwnProperty`、正则 Unicode 属性转义（`\p{...}` / `\P{...}`）与 TS 可选参数。

### 明确边界（编译期或运行期主动报错，绝不静默退回 JS）
1. **无追踪式 GC 带来的引用环限制**：任何运行时形成强引用闭环的对象/闭包图（如父子双向指针、`obj.fn` 闭包反向强持有 `obj`）都会被 ARC 循环检测拒绝，以防止不可回收内存泄漏。
2. **动态原型链与可调用函数对象**：`constructor` 返回自定义对象/函数替代 `this`、向普通函数实例动态挂载属性（如 `fn.parse = ...`）、修改 `Function.prototype` 或函数构造器 `.prototype` 链。
3. **动态执行与传统非严格语法**：`eval`、`new Function`、动态 `require(expr)` / 动态 `import(expr)`、原生 `.node` C++ 插件、ESM 模块中的 `var` 与 `arguments` 对象。

## 三、包感知依赖链诊断

当不兼容语法出现在 `node_modules` 内的任意直接或传递依赖时，Jex 会自动解析包名、版本号和最短导入链，并给出 `jex.compat.json` 修复提示：

```text
.../node_modules/zod/v4/core/util.js:214:58  unknown binding Error
  package: zod@4.6.7
  chain: app.ts -> zod@4.6.7/index.js -> zod@4.6.7/v4/classic/external.js -> zod@4.6.7/v4/core/index.js -> zod@4.6.7/v4/core/core.js -> zod@4.6.7/v4/core/util.js
  hint: add an override for "zod" in jex.compat.json to supply a compatible shim
```

## 四、使用 `jex.compat.json` v2 社区兼容补丁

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
