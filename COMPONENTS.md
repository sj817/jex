# 现成组件选型

## 已接入首版

| 组件 | 用途 | 最终应用是否依赖它 |
| --- | --- | --- |
| [oxc-parser](https://oxc.rs/docs/guide/usage/parser) 0.164.0 | 解析 TS / JS、提供 AST 与诊断。使用 npm 平台预编译包 | 否 |
| [Node.js](https://nodejs.org/) | 加载 Oxc、构建命令、执行差分测试 | 否 |
| [Zig 0.16.0](https://ziglang.org/download/0.16.0/release-notes.html) | 构建生成器和目标程序 | 用户不需要安装 Zig，应用包含编译过的运行时代码 |

## 后续候选，尚未接入

| 需求 | 现成项目 | 采用前要验证的事 |
| --- | --- | --- |
| TS / JS 作用域和引用 | [Oxc Semantic](https://docs.rs/oxc_semantic/latest/oxc_semantic/struct.Semantic.html) | Rust 接口和 npm AST 接口功能不同。先验证能否用预编译接口保留符号信息 |
| 多文件和 npm 路径 | [Oxc Resolver](https://github.com/oxc-project/oxc-resolver) | 对照 Node 检查条件导出、扩展名、包边界。模块初始化和循环引用另行验收 |
| 项目类型检查 | [tsc](https://github.com/microsoft/TypeScript) | 独立运行类型检查，不把类型标注当成原生优化的充分依据 |
| ECMAScript 行为测试 | [Test262](https://github.com/tc39/test262) | 先选择当前语法可运行的用例，单独统计跳过项和测试框架依赖 |
| 事件循环 | [libuv](https://github.com/libuv/libuv)、[libxev](https://github.com/mitchellh/libxev) | 前者优先比较 Node 行为，后者评估 Zig 版本与 Windows 支持。微任务顺序另测 |
| 纯 Zig 前端 | [Yuku](https://github.com/yuku-toolchain/yuku) | 在相同语法集上比较 AST、错误位置、维护成本和兼容性 |
| 独立编译器对照 | [Perry](https://github.com/PerryTS/perry)、[ts2c](https://github.com/andrei-markeev/ts2c) | 用于比较输出与语言边界。首版不委托它们生成机器码 |

引入新组件前要核对其许可证、预编译来源和目标平台。优先保持编译器构建与用户应用的依赖分离。
