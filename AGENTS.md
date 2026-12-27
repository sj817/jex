# Jex 仓库开发规范

适用于维护者、贡献者和自动化助手。目标平台的业务代码、编译器源码和开发工具分别遵守以下约定。

## 文件放在哪里

| 路径 | 用途 |
| --- | --- |
| `jex.ts` | 唯一的根目录 CLI 入口 |
| `src/*.zig` | 原生代码生成、运行时和内存管理，新增核心能力优先用 Zig |
| `src/*.ts` | Oxc 适配、语法检查、IR 转换等构建期代码 |
| `scripts/*.ts` | 仓库维护、检查、基准和发布辅助脚本 |
| `tests/*.ts` | Node 执行的测试驱动 |
| `tests/fixtures/` | 用例输入、预期输出和刻意无效的源码，按需创建 |
| `examples/` | 用户可编译的短小 TS 或 JS 示例，禁止放维护脚本 |
| `docs/` | 新的设计与兼容性专题文档，按需创建 |
| `dist/` | 供用户运行的程序和显式导出的 Zig 源码 |
| `.jex/tmp/` | 单次构建和测试产生的临时 IR、源码、日志、二进制 |
| `.jex/cache/` | 可以重建、可跨运行复用的生成器缓存 |

根目录仅放入口、项目配置与项目级说明。文件名使用小写和连字符。新增源码目录时同步更新布局检查、tsconfig 和 Biome 的覆盖范围。

## 语言与工具

- 辅助脚本统一使用纯 TypeScript ESM，直接运行 `node scripts/name.ts`。本地导入显式写 `.ts`，类型导入用 `import type`。使用 Node 可直接擦除的类型语法。禁用需要额外转换的 enum、参数属性、运行时 namespace、装饰器和 TSX。
- 支持 Node.js 22.18+，开发与回归推荐 Node.js 24。无需 tsx、ts-node、打包器或预编译。npm scripts 只串联现成命令，跨平台逻辑与文件操作写入 TS。禁用 JS、Python、Shell 和 PowerShell 辅助脚本。
- TypeScript 开启 strict 和 noEmit。使用明确的输入输出、联合类型和 unknown 收窄。禁止用显式 any 或跳过检查来掩盖工具代码错误。示例和编译器测试输入可以包含 any 或不合法代码。
- Zig 使用 0.16.0 和 zig fmt。每项返回、读取、覆盖与释放操作都要明确所有权。不得引入追踪式 GC 或静默回退到 JS。涉及内存的改动分别验证默认与 --no-arc 模式。
- 文本统一 UTF-8、LF 和末尾换行。TS 用两空格、单引号、按需分号和 100 列。Zig 用四空格。版本依赖精确锁定，依赖变更同时提交 package.json 和 package-lock.json。

## 临时文件与缓存

- 在 `.jex/tmp/` 下用 mkdtemp 创建专属子目录，在 finally 中只清理本次创建的目录，包括编译失败和断言失败路径。禁止把临时实验写入根目录、src 或 tests。
- 不在常规测试中清空其他任务的临时目录、全局 Zig 缓存或整个 dist。清缓存前确认路径在本仓库且没有并发任务。
- 不提交临时文件、编译产物、调试符号、缓存、node_modules、凭据和本机绝对路径。仓库只保留可重建产物的输入和配置。

## 验证与提交

从仓库根目录运行。Windows PowerShell 可将 npm 换为 npm.cmd。

| 命令 | 职责 |
| --- | --- |
| `npm ci --ignore-scripts` | 按锁文件安装环境 |
| `npm run format` | 执行 Biome 安全修复和 Zig 格式化，会写文件 |
| `npm run typecheck` | tsc 只检查工具类型，无 JS 输出 |
| `npm run lint` | 检查目录和脚本语言、Biome lint 和格式、Zig 格式 |
| `npm test` | 编译样例，与 Node 对照输出，验证不支持输入和内存计数 |
| `npm run check` | 依次执行类型检查、lint 和回归测试 |

提交前运行 `npm run check` 和 `git diff --cached --check`。新增语义应有成功用例及边界或拒绝用例。修复缺陷要保留复现测试。分开提交功能与工程规范，提交说明使用 feat、fix、test、docs、chore 等前缀。只暂存本次相关文件。
