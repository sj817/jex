# Jex — JavaScript → Executable

**0.1.0-alpha.49 · Windows x64 本地预览**

从一个入口文件出发，把多个本地 TypeScript 或 JavaScript 模块编译成一个独立原生程序。构建时需要 Node.js、Oxc 和 Zig。生成的 exe 可以单独运行。支持的语言子集见下文。

## 跑第一个例子

使用 Node.js 24 和 Zig 0.16.0，确保两个命令都在 PATH 中。在仓库根目录执行以下 PowerShell 命令。首次安装后无需重复运行 npm ci。

```powershell
npm.cmd ci --ignore-scripts
node jex.ts build examples/fib.ts -o dist/fib.exe
.\dist\fib.exe
```

预期输出

```text
fib(10) = 55
sum = 143
```

再用运行时参数试一遍。同一个程序可以接收不同的名字。

```powershell
node jex.ts build examples/hello.js -o dist/hello.exe
.\dist\hello.exe 世界
.\dist\hello.exe Jex
```

## 多文件项目

```powershell
node jex.ts check examples/modules/index.ts
node jex.ts build examples/modules/index.ts -o dist/modules.exe
.\dist\modules.exe
```

示例从 4 个模块生成 1 个程序，期望输出如下。

```text
shop ready
CNY 36 38 2
```

计数器模块被多处引用，但只初始化一次。最后的 2 表示两次调用对导出变量的修改都能被入口读取。

- 支持静态具名、默认、别名和副作用导入，支持具名导出、默认函数或值、重导出及 `export *`。星号重导出不含默认导出。命名空间仅支持直接访问静态成员。
- `import type` 和 `export type` 不引入运行时依赖。普通导入中的内联 type 项会擦除，仍保留该模块的副作用。
- 支持相对路径、tsconfig.json `paths`、`node_modules` 第三方包（含 `package.json` 条件 `exports`、子路径导出、`@scope/pkg` 作用域包）、静态 CommonJS 模块（`.cjs`/CJS `.js`，支持静态 `require(...)`、`module.exports`、`exports.*`、`__dirname`/`__filename`、`var` 兼容，双内存模式可编译）以及静态 `.json` 模块导入（含 `with { type: 'json' }`）。
- 支持社区兼容性补丁配置 `jex.compat.json`（v1 字符串与 v2 结构化规则 `{ target, versions?, platforms?, notes? }`）：可在解析 `node_modules` 前按版本与平台条件将不兼容的第三方 npm 包或子路径静态重定向至本地 TS 替代实现或原生 `node:*` 模块。当 `node_modules` 内发生构建错误时，诊断会自动附带包名、版本号、完整依赖链与 `jex.compat.json` 修复提示。实测 16 个主流 npm 包（11/16 零修改直编通过、15/16 零错误编译为原生 EXE）与三大经典 Web 框架（`hono@4.13.28` / `polka@0.5.2` 零修改真实 HTTP、`express@5.3.0` 经 `jex.compat.json` 跑通真实 HTTP）的基准矩阵见 [npm 生态兼容性文档](docs/npm-compatibility.md)（可用 `node scripts/npm-bench.ts --compat` 复现）。
- 导入按真实文件路径去重，采用 2-Phase 模块图链接与标准后序初始化，原生支持 ESM/CJS 实时循环导入（live bindings 与导出函数互调，ARC 与 `--no-arc` 双模式可用）。通过 import 读到的是实时绑定，不能从导入方给绑定重新赋值。
- 构建会校验全部可达模块，保留顶层初始化，裁剪从初始化代码不可达的顶层函数，并基于 IR 自动收集所需原生运行时特性标志（`feat`），在 Zig 代码生成阶段按需嵌入与编译期门控运行时模块（未使用的 TLS / HTTP / Zlib / WebSocket / 正则 / 异步等子系统不会写入生成源码或编入产物）。未调用的函数仍须符合当前语法子集。

构建输出包括模块数、裁剪函数数、生成器缓存命中情况、产物字节数和耗时。运行 `node jex.ts clean` 仅删除本仓库的 Jex 生成器缓存，保留 dist、依赖和 Zig 全局缓存。如果 .jex/tmp 下存在任务目录，请先确认没有构建正在进行。

## 开发命令

所有维护脚本统一用 Node 直接运行的 TypeScript。详见[目录、语言与临时文件规范](AGENTS.md)。执行 `npm run check` 可一次完成类型检查、目录和格式检查以及运行测试。

```powershell
node jex.ts --version
node jex.ts check examples/fib.ts
node jex.ts emit-zig examples/fib.ts -o dist/fib.zig
npm.cmd run check
```

`check` 只检查当前前端接受的语法和名字绑定，不做完整类型检查，也不保证通过 Zig 编译。`emit-zig` 可用来查看业务函数及运行时。构建和导出会覆盖指定输出文件，请使用独立的输出路径。

## 当前范围

| 可试用 | 限制 |
| --- | --- |
| TS 类型标注、类型别名、接口、any | 擦除类型，不验证类型正确性 |
| number、bigint、symbol、boolean、string、null、undefined | 算术、指数（`**`）、32 位与任意精度 `BigInt`（`123n`、`BigInt()`、`BigInt.asIntN`/`asUintN`、`std.math.big.int.Managed`）位运算与跨类型数值比较、严格相等（`===`/`!==`）与抽象相等（`==`/`!=`）、`in`、`delete`、字符串拼接；原生 `Symbol`（`Symbol()`、`Symbol.for`/`keyFor`、8 个内置 well-known 符号、计算属性键 `{ [sym]: v }`、`Object.getOwnPropertySymbols`、自定义 `[Symbol.iterator]()` 迭代协议与 `[Symbol.dispose]()`）。非显式转换的任意字符串算术运算或 BigInt/number 混算会在运行时报错 |
| let、const、var、using、await using、if、三元表达式、for、for...of、for await...of、for...in、while、do...while、switch | 支持函数/模块作用域 `var` 提升（含块/循环/`switch` 贯穿与重复声明）；支持非箭头函数 `arguments` 对象与箭头函数继承外层 `arguments`；支持无声明 `for (k in obj)` 与 `for (var k in obj)`；支持派生类 `super()` 之前执行不访问 `this` 的初始化语句；支持带标签语句及 `break label` / `continue label`（同步与 `async`/生成器均支持）；支持显式资源管理 `using` / `await using`；支持语句级与表达式级赋值及逗号序列表达式（`SequenceExpression`） |
| typeof、void | 支持基本值、函数、类和对象。直接对未声明标识符使用 typeof 得到字符串 undefined。void 会求值并丢弃结果 |
| 顶层函数、递归、箭头函数、命名/匿名函数表达式、嵌套函数声明提升、生成器与顶层 `await` | 函数可以传参、返回、存入数组和捕获外层变量（支持块级嵌套 `function` 声明提升、拓扑序初始化、命名函数表达式无环自递归以及块内前向闭包捕获）。全局内置函数（`Boolean`/`Number`/`String`/`parseInt` 等）、静态方法（`Array.isArray`/`Object.*`/`JSON.*` 等）、`process` 与模块命名空间均可作为一等值传递；支持 `new Array(n)`/`Array(...)`、内置 `.prototype` 哨兵对象、`hasOwnProperty`、正则 Unicode 属性转义（`\p{ID_Continue}`/`\p{L}`/`\p{N}` 等）及动态可调用对象/实例属性方法分派。`async` 函数、`function*` 同步生成器、`async function*` 异步生成器及 ESM 多模块顶层 `await` 均编译为原生显式状态机（需默认 ARC 模式） |
| console、process、queueMicrotask、定时器与 performance | `console` 支持 `log`、`info`、`debug`、`warn`、`error`、`assert`、`dir`、`dirxml`、`clear`、`trace`、`time`/`timeLog`/`timeEnd`、`count`/`countReset`、`group`/`groupCollapsed`/`groupEnd`、`table`（另支持 `node:console` 的 `new Console(stdout, stderr?)` 自定义流输出）；全局 `process` 支持 `argv`、`argv0`、`execArgv`、`env`（读写、`delete`、`in`）、`exitCode`（读写并作用于进程退出码）、`platform`、`arch`、`pid`、`ppid`、`version`、`versions`、`release`、`features`、`execPath`、`title`、`cwd()`、`chdir()`、`exit()`、`nextTick()`、`uptime()`、`hrtime()`（含 `.bigint()`）、`memoryUsage()`（含 `.rss()`）、`availableMemory()`、`constrainedMemory()`、`cpuUsage()`、`resourceUsage()`、`emitWarning()`、`stdin.isTTY`/`stdout.isTTY`/`stderr.isTTY`、`stdout.write()`、`stderr.write()` 及事件发射器（`on`/`addListener`/`once`/`prependListener`/`prependOnceListener`/`off`/`removeListener`/`removeAllListeners`/`emit`/`listenerCount`/`listeners`/`eventNames` 与 `beforeExit`/`exit`/`warning` 生命周期事件）；支持单线程事件循环（`setTimeout`/`clearTimeout`/`setInterval`/`clearInterval`/`setImmediate`/`clearImmediate`、`timers/promises.scheduler.wait`/`yield`）与 User Timing / 高精计时 `performance.now()`、`performance.timeOrigin`、`mark`、`measure`、`getEntries`、`getEntriesByName`、`getEntriesByType`、`clearMarks`、`clearMeasures` 及 `PerformanceObserver` |

尚不支持动态 `require(expr)`、动态 `import()`、原生 `.node` C++ 插件与动态代码（`eval`/`new Function`）。浮点格式、求值顺序和更多生态包边界见 [docs/npm-compatibility.md](docs/npm-compatibility.md)。

## 控制流与异常

```powershell
node jex.ts build examples/errors.ts --memory-stats
.\dist\errors.exe
```

示例在 price 函数里拒绝负数，调用者捕获异常后继续处理其余价格。四次迭代都会打印 checked，包括抛错和执行 continue 的迭代。

- 支持同步与 `async` 方法中的 throw、try/catch、try/finally 和 try/catch/finally（`await` 可出现在 `try`/`catch`/`finally` 任意位置）。catch 可以省略参数或使用解构。可以抛出普通值，包括 null 和 undefined。
- `Error`、`TypeError`、`RangeError`、`SyntaxError`、`ReferenceError`、`URIError`、`EvalError`、`AggregateError(errors, message?, options?)` 与 `SuppressedError(error, suppressed, message?)` 均支持带或不带 `new` 调用、`Error.isError`（ES2025）、`Error.captureStackTrace`、`Error.stackTraceLimit`、`Error.prototype.stack`（基于编译器轻量调用帧栈与静态元数据表，无追踪式 GC 且对无异常程序零开销，同时支持 `util.getCallSites()`）、`{ cause }` 选项、`name`/`message`/`cause`/`errors`/`error`/`suppressed`/`stack` 属性、用户自定义 `class MyError extends Error`（及继承上述全部内置错误子类与多级继承）以及对应的 `instanceof` 检查（如 `e instanceof MyError`、`e instanceof TypeError`、`e instanceof SuppressedError` 与 `e instanceof Error`）。`JSON.parse` 与 `RegExp` 非法模式/标志会抛出可捕获的 `SyntaxError`，集合、JSON 循环引用、无效比较器、冻结/不可扩展对象写入、只读 getter 写入、跨类私有成员访问、Promise 自解析环/非法执行器/非可迭代组合器入参、非全局正则传入 `matchAll`/`replaceAll`、正则传入 `startsWith`/`endsWith`/`includes` 及 `Object.*`/`Array.from` 的无效入参会抛出或拒绝可捕获的 `TypeError`，`Promise.any` 全员拒绝时返回带 `errors` 数组的 `AggregateError`，越界 `toFixed`/`toString`/`repeat`/`fromCodePoint`/`with` 及无效日期 `toISOString` 会抛出可捕获的 `RangeError`。
- finally 在返回、抛错或跳出当前作用域时执行。如果 finally 自身返回、抛错或跳转，则覆盖此前的操作。
- switch 按严格相等匹配，支持 default 和贯穿执行。请用花括号包住 case 中的 let 或 const 声明。支持带标签语句的 `break label` 与循环 `continue label`。
- 未捕获的显式异常以及微任务排空后仍未处理的 Promise rejection 均会在 stderr 输出 Uncaught，清理所有资源后以状态码 1 退出。Jex 不支持的运行时操作仍以状态码 2 退出，无法用 catch 捕获。开启内存统计后，分配与释放不平衡会以状态码 3 退出。

## 类与继承

```powershell
node jex.ts build examples/classes.ts
.\dist\classes.exe
```

示例从 10 开始计数。子类把步长 3 加倍，调用父类的 add，最后输出 `16 true 1`。第二项表示实例也属于父类，第三项是静态字段记录的创建次数。

- 支持模块顶层与函数/块级作用域的具名 class 声明、具名导出、具名类的默认导出以及匿名与具名类表达式（`const C = class { ... }` / `const C = class Name extends Base { ... }`），同时支持 ES5 原型构造器函数（`function Foo(){}`、`Foo.prototype`、`new Foo()`、`x instanceof Foo`，含 `Router.prototype = function(){}` 可调用原型与 `inherits` 弱构造器回链）。每个实例单独初始化自己的字段。
- 支持 constructor（含返回值对象/函数覆写）、公开/私有（`#x` / `static #x`）与计算名/Symbol 成员（`get [SYM]()`、`[key]()`）、同步与 `async` 实例/静态/私有方法、存取器（`get`/`set`）、`#x in obj` 品牌检查、`static { ... }` 静态块、宿主绑定箭头字段（`fetch = () => this.#run()`）与 `this.m = this.m.bind(this)` 去环，以及动态计算调用 `obj[key](...args)` 与 `obj.method.bind/call/apply`。
- 支持单继承（含 `extends Error`/`TypeError`/`RangeError`/`SyntaxError`/`ReferenceError`/`URIError`/`EvalError`/`AggregateError`/`EventEmitter`）、覆写、super.method() 和静态方法继承。派生类省略构造器时自动转发参数。显式派生构造器可在 `super(...)` 前执行不访问 `this` 的初始化语句。父类初始化完成后执行子类字段初始化，再执行剩余构造语句。
- 默认 ARC 模式支持实例别名、共享修改与实时原型链（`{ __proto__ }`、`Object.create`/`Object.setPrototypeOf`）。显式强引用闭环会被拒绝。使用 `--no-arc` 时支持公开/私有字段与计算成员初始化、构造器内直接写 `this.name = value` / `this.#x = value`、`#x in obj`、`static {}`、只读 getter 和只读方法。初始化后不能修改属性，读取实例可能需要深拷贝。
- 暂不支持装饰器与 TypeScript 参数属性。

## 解构、展开与短路求值

```powershell
node jex.ts build examples/modern.ts
.\dist\modern.exe
```

示例按用户遍历成绩。Ada 有城市信息，Lin 缺少 profile，程序分别输出 `Ada · 上海 · 15` 和 `Lin · 未知 · 9`。

- 数组和普通对象支持嵌套解构、重命名、默认值和剩余项，数组解构也可消费 `Set`、`Map` 与集合迭代器。可用于声明、参数、for...of 和给已有变量赋值。对象键限静态字符串或标识符，解构赋值的目标限可写变量。
- 默认值只在缺参或值为 undefined 时执行。后面的参数默认值可以引用前面的参数。剩余参数收集为数组。
- 数组字面量和调用参数可以展开稠密数组、字符串、`Map`、`Set` 与集合迭代器。普通对象可展开其他普通对象，后面的字段覆盖前面的同名字段，展开 null 和 undefined 会跳过。
- `for (const x of xs)` 和 `for (let x of xs)` 支持数组、字符串、`Map`、`Set`、自定义 `[Symbol.iterator]()` 以及 `keys()`、`values()`、`entries()` 返回的迭代器。字符串按 Unicode 码点迭代，常规索引仍按 UTF-16 码元读取。
- `?.` 支持属性、索引和函数值调用。遇到 null 或 undefined 时跳过同一链上剩余的访问和参数求值。`??` 仅为空值提供后备值，`&&` 和 `||` 按真值短路并返回选中的操作数。
- 普通模板字符串与标签模板字面量（含 `String.raw\`...\``、用户自定义 tag 函数、对象方法 tag、冻结 `strings`/`strings.raw` 及异步插值）均已支持；支持 ESM `import.meta.url`、`import.meta.dirname`、`import.meta.filename`；不支持对象的隐式字符串转换。

## 闭包和回调

```powershell
node jex.ts build examples/callbacks.ts
.\dist\callbacks.exe
```

示例用闭包保存倍率，依次调用 map、filter 和 reduce，输出 `4, 6, 8 18`。回调支持表达式体和块体；支持普通函数的动态 `this`（含 `Function.prototype.call`/`apply`/`bind`）、`arguments` 对象、无环自引用闭包（`Frame.self_env`）、同级互递归闭包与互递归 `function` 声明共享环境，以及同步/异步生成器。

默认 ARC 模式允许多个闭包共享同一局部变量，支持 `() => n++` 和 `() => ++n`。for 循环头的 let 绑定按轮捕获。闭包环境参与循环引用检查，内存统计的 JEX_COLLECTIONS 包含闭包环境和共享变量容器。使用 `--no-arc` 时可以捕获只读局部值，捕获后需要共享写入的局部变量会在编译期被拒绝。

## 常用标准库

```powershell
node jex.ts build examples/standard.ts
.\dist\standard.exe "tea,coffee,juice"
node jex.ts build examples/text-stats.ts
.\dist\text-stats.exe
node jex.ts build examples/schedule.ts
.\dist\schedule.exe
node jex.ts build examples/regex.ts
.\dist\regex.exe
node jex.ts build examples/async.ts
.\dist\async.exe
node jex.ts build examples/binary-timers.ts
.\dist\binary-timers.exe
node jex.ts build examples/fs-tool.ts
.\dist\fs-tool.exe
node jex.ts build examples/url-crypto.ts
.\dist\url-crypto.exe
node jex.ts build examples/http-demo.ts
.\dist\http-demo.exe
node jex.ts build examples/events-util.ts
.\dist\events-util.exe
node jex.ts build examples/zlib-process.ts
.\dist\zlib-process.exe
node jex.ts build examples/net-stream.ts
.\dist\net-stream.exe
node jex.ts build examples/web-streams.ts
.\dist\web-streams.exe Native
node jex.ts build examples/crypto-cli.ts
.\dist\crypto-cli.exe Native
node jex.ts build examples/webcrypto-als.ts
.\dist\webcrypto-als.exe Native
node jex.ts build examples/tls-test-channel.ts
.\dist\tls-test-channel.exe Native
node jex.ts build examples/native-api-extra.ts
.\dist\native-api-extra.exe Native
node jex.ts build examples/core-fs-extra.ts
.\dist\core-fs-extra.exe
node jex.ts build examples/bigint-symbol-v8.ts
.\dist\bigint-symbol-v8.exe
node jex.ts build examples/async-fs-crypto-zstd.ts
.\dist\async-fs-crypto-zstd.exe
node jex.ts build examples/web-net-stream-mock.ts
.\dist\web-net-stream-mock.exe
node jex.ts build examples/lang-modern-31.ts
.\dist\lang-modern-31.exe
node jex.ts build examples/generators-tla-32.ts
.\dist\generators-tla-32.exe
node jex.ts build examples/es2025-control-33.ts
.\dist\es2025-control-33.exe
node jex.ts build examples/iter-reflect-web-34.ts
.\dist\iter-reflect-web-34.exe
node jex.ts build examples/node-deep-35.ts
.\dist\node-deep-35.exe
node jex.ts build examples/es2025-globals-36.ts
.\dist\es2025-globals-36.exe
node jex.ts build examples/node-complete-37.ts
.\dist\node-complete-37.exe
node jex.ts build examples/tier1-part1-38.ts
.\dist\tier1-part1-38.exe
node jex.ts build examples/tier1-part2-39.ts
.\dist\tier1-part2-39.exe
node jex.ts build examples/sys-intl-dns-40.ts
.\dist\sys-intl-dns-40.exe
node jex.ts build examples/sqlite-brotli-41.ts
.\dist\sqlite-brotli-41.exe
node jex.ts build examples/rsa-tls-http2-42.ts
.\dist\rsa-tls-http2-42.exe
```

| 范围 | 已接入的成员 |
| --- | --- |
| 字符串 | `String(...)`、`String.fromCharCode`、`String.fromCodePoint`、`String.raw`（含普通与标签模板字面量）、length、数字索引、at、charAt、charCodeAt、codePointAt、slice、substring、substr、isWellFormed、toWellFormed、normalize（`NFC`/`NFD`/`NFKC`/`NFKD`）、localeCompare、trim、trimStart/trimEnd（及 trimLeft/trimRight）、padStart、padEnd、repeat、concat、split（字符串/正则）、includes、indexOf、lastIndexOf、startsWith、endsWith、search、match、matchAll、replace/replaceAll（字符串/正则）、toUpperCase、toLowerCase、toString |
| 稠密数组 | `Array.isArray`、`Array.from`、`Array.fromAsync`、`Array.of`、length、数字索引、at、slice、concat、flat、flatMap、join、includes、indexOf、lastIndexOf、push、pop、shift、unshift、splice、toSpliced、reverse、toReversed、sort、toSorted、fill、copyWithin、with、keys、values、entries、map、filter、reduce、reduceRight、forEach、some、every、find、findIndex、findLast、findLastIndex |
| Number 与全局转换 | `Number(...)`、`Boolean(...)`、`isNaN`、`isFinite`、`parseInt`、`parseFloat`、`Number.isNaN`、`Number.isFinite`、`Number.isInteger`、`Number.isSafeInteger`、`Number.parseInt`、`Number.parseFloat`、`Number` 数值常量（`MAX_SAFE_INTEGER`、`MIN_SAFE_INTEGER`、`MAX_VALUE`、`MIN_VALUE`、`EPSILON`、`POSITIVE_INFINITY`、`NEGATIVE_INFINITY`、`NaN`）、`toFixed`、`toExponential`、`toPrecision`、`toString(radix?)` |
| Date | `new Date(...)`、直接调用 `Date()`、`Date.now`、`Date.UTC`、`Date.parse`（ISO-8601 与 RFC 2822）、`getTime`/`setTime`/`valueOf`、`toISOString`、`toUTCString`、`toString`/`toDateString`/`toTimeString`、`toJSON`、`getTimezoneOffset`、全部 UTC 与本地分量 getter/setter、`instanceof Date`、数值比较/差值运算与 `JSON.stringify` 集成 |
| RegExp | 正则字面量 `/pat/flags`、`new RegExp(pat?, flags?)`、`RegExp(pat?, flags?)`、`RegExp.escape`（ES2025）、`test`、`exec`、`toString`、`String(re)`、`source`、`flags`、`global`、`ignoreCase`、`multiline`、`dotAll`、`unicode`、`sticky`、`lastIndex`、`instanceof RegExp`；支持 `gimsuy` 标志、捕获与非捕获组、命名捕获组 `(?<name>...)` 与 `.groups`/`\k<name>`/`$<name>`、反向引用、正负前瞻与正负后行断言（`(?<=...)`/`(?<!...)`）、贪婪/惰性量词与字符类 |
| Promise 与异步 | `new Promise(executor)`、`then`、`catch`、`finally`、`Promise.resolve`、`Promise.reject`、`Promise.try`、`Promise.withResolvers`、`Promise.all`、`Promise.allSettled`、`Promise.race`、`Promise.any`、`queueMicrotask`、`instanceof Promise`、`async` 函数/箭头函数/类方法与 `await` |
| 事件循环与定时器 | `setTimeout`、`clearTimeout`、`setInterval`、`clearInterval`、`setImmediate`、`clearImmediate`、`performance.now`、`performance.timeOrigin`、`performance.mark`、`performance.measure`、`performance.getEntries`/`getEntriesByName`/`getEntriesByType`、`performance.clearMarks`/`clearMeasures`（及 `node:timers`、`node:timers/promises` 与 `node:perf_hooks`，每条宏任务回调后自动排空微任务队列） |
| 二进制视图与 Buffer | `ArrayBuffer`（`new ArrayBuffer(len, { maxByteLength })`、`byteLength`/`slice`/`resize`/`transfer`/`transferToFixedLength`/`detached`/`resizable`/`maxByteLength`/`ArrayBuffer.isView`）、`DataView`（`getInt8`..`getFloat64`/`setInt8`..`setFloat64` + `getFloat16`/`setFloat16` + `getBigInt64`/`getBigUint64`/`setBigInt64`/`setBigUint64`）、全部 11 种 `TypedArray`（`Uint8Array`/`Int8Array`/`Uint8ClampedArray`/`Int16Array`/`Uint16Array`/`Int32Array`/`Uint32Array`/`Float16Array`/`Float32Array`/`Float64Array`/`BigInt64Array`/`BigUint64Array`，含 `BYTES_PER_ELEMENT`/`buffer`/`from`/`of`/`subarray`/`slice`/`set`/`fill`/`copyWithin`/迭代与高阶方法）以及 `Buffer`（`alloc`/`allocUnsafe`/`allocUnsafeSlow`/`from`/`of`/`concat`/`isBuffer`/`isEncoding`/`poolSize`/`byteLength`/`compare`/`copyBytesFrom`、`node:buffer` `isAscii`/`isUtf8`/`resolveObjectURL`/`transcode`/`kMaxLength`/`kStringMaxLength`/`constants`、`utf8`/`ascii`/`latin1`/`hex`/`base64`/`base64url`/`utf16le`/`ucs2` 编解码与 `*Slice`/`*Write` 快捷方法、`swap16`/`swap32`/`swap64`、`indexOf`/`lastIndexOf`/`includes` 与全套 BE/LE 有符号/无符号（含小写 `readUint*`/`writeUint*` 与 1..6 字节变长 `readUIntLE`/`BE`/`readIntLE`/`BE`/`writeUIntLE`/`BE`/`writeIntLE`/`BE`）/浮点/64 位 BigInt 读写） |
| Node.js 内置模块 | 静态导入 `node:path`/`path`（含 `posix`/`win32`、独立 `node:path/posix`/`node:path/win32`、`toNamespacedPath` 与 `matchesGlob`）、`node:os`/`os`（含 `os.constants`、`devNull`/`totalmem`/`freemem`/`uptime`/`release`/`version`/`machine`/`loadavg`/`userInfo`/`networkInterfaces`/`getPriority`/`setPriority`）、`node:fs`/`fs`（含 `fs.constants`、全套同步、回调式异步与低层文件描述符 `open`/`close`/`read`/`write`/`fstat`/`fsync`/`ftruncate`/`futimes`、`opendir`、`cp`/`globSync`/`link`/`statfs`、`lstat`/`mkdtemp`/`symlink`/`readlink`/`truncate`/`chmod`/`utimes`、`createReadStream`/`createWriteStream`）与 `node:fs/promises`/`fs/promises`（含 `open` `FileHandle`、`opendir`、`cp`/`glob`/`link`/`statfs`、`lstat`/`mkdtemp`/`symlink`/`readlink`/`truncate`/`chmod`/`utimes`/`constants`）、`node:process`/`process`（含 `exitCode`/`cpuUsage`/`resourceUsage`/`stdin.isTTY`/`stdout.isTTY`/`stderr.isTTY`）、`node:url`/`url`（含 `domainToASCII`/`domainToUnicode`/`format`）、`node:crypto`/`crypto`（含 `crypto.constants`、哈希/HMAC、AES-128/192/256 & ChaCha20 对称加解密、非对称 Ed25519 / ECDSA P-256 & P-384 / X25519、`createECDH`/`ECDH.convertKey`、`createDiffieHellman`/`getDiffieHellman`、`generatePrimeSync`/`checkPrimeSync`、`X509Certificate`、`KeyObject.from`/`.equals`、回调式异步 `pbkdf2`/`scrypt`/`hkdf`/`randomBytes`/`randomFill`/`generateKey`/`generateKeyPair`/`generatePrime`/`checkPrime`、`createSign`/`createVerify`/`getCurves`/`diffieHellman` 与 `webcrypto`）、`node:http`/`http`、`node:https`/`https`（`createServer`/`Server`/`request`/`get`/`Agent`/`globalAgent`）、`node:http2`/`http2`（`createServer`/`createSecureServer`/`connect`/`constants`/`getDefaultSettings`、`Http2Session`/`Http2Stream`）、`node:tls`/`tls`（`createServer`/`Server`/`connect`/`TLSSocket`/`rootCertificates`/`DEFAULT_MIN_VERSION`/`DEFAULT_MAX_VERSION`）、`node:events`/`events`（`EventEmitter`、`once`、`getEventListeners`、`setMaxListeners`、`addAbortListener`）、`node:assert`/`assert` 与 `node:assert/strict`/`assert/strict`、`node:util`/`util`（含 `parseArgs`/`styleText`/`deprecate`/`getSystemErrorName`/`getSystemErrorMessage`/`getSystemErrorMap`/`formatWithOptions`/`toUSVString`/`parseEnv`/`MIMEType`/`MIMEParams` 及独立 `node:util/types`）、`node:querystring`/`querystring`、`node:zlib`/`zlib`（含 `zlib.constants`（含 30 项 `BROTLI_*` 常量）、同步与回调式异步 `gzip`/`gunzip`/`deflate`/`inflate`/`deflateRaw`/`inflateRaw`/`unzip`/`zstdCompress`/`zstdDecompress`/`brotliCompress`/`brotliDecompress` 与流式 `createGzip`..`createUnzip`/`createZstd*`/`createBrotliCompress`/`createBrotliDecompress`）、`node:sqlite`（仅 `node:` 前缀导入，`DatabaseSync`/`StatementSync`/`constants`）、`node:buffer`/`buffer`、`node:string_decoder`/`string_decoder`、`node:child_process`/`child_process`（同步 `execFileSync`/`spawnSync`/`execSync` 与异步 `spawn`/`exec`/`execFile`/`fork` IPC）、`node:timers`/`timers`、`node:timers/promises`/`timers/promises`、`node:perf_hooks`/`perf_hooks`、`node:stream`/`stream`、`node:stream/promises`/`stream/promises`、`node:stream/consumers`/`stream/consumers` 与 `node:stream/web`/`stream/web`、`node:readline`/`readline` 与 `node:readline/promises`/`readline/promises`、`node:net`/`net`、`node:dgram`/`dgram`、`node:dns`/`dns` 与 `node:dns/promises`/`dns/promises`、`node:module`/`module`（`Module`、`builtinModules`、`isBuiltin`、`findPackageJSON`、`createRequire` 静态改写）、`node:tty`/`tty`、`node:console`/`console`、`node:punycode`/`punycode`、`node:diagnostics_channel`/`diagnostics_channel`、`node:async_hooks`/`async_hooks`（`AsyncLocalStorage`）、`node:constants`/`constants`、`node:worker_threads`/`worker_threads`（`isMainThread`/`threadId`/`MessageChannel`/`MessagePort`/`BroadcastChannel`）、`node:v8`/`v8`（`serialize`/`deserialize`/`getHeapStatistics`/`getHeapSpaceStatistics`/`cachedDataVersionTag`）以及 `node:test`（`test`/`it`/`describe`/`suite` 含 `.only`/`.expectFailure`、`before`/`after`/`beforeEach`/`afterEach`、`t.assert`/`t.plan`/`t.assert.snapshot`、`snapshot` 与 `mock` / `t.mock`）及 `node:test/reporters`（`tap`/`dot`/`spec`） |
| Web / Node 全局 API | `globalThis`/`global`、`navigator`、`Intl`（基于动态加载系统 `icu.dll` 零膨胀原生实现 `NumberFormat`、`DateTimeFormat`、`Collator`、`PluralRules`、`Segmenter`、`getCanonicalLocales`、`supportedValuesOf`，含 `Number.prototype.toLocaleString`、`Date.prototype.toLocale*String` 与 `String.prototype.normalize`/`localeCompare`，ARC 与 `--no-arc` 双模式均支持）、`Proxy`（`new Proxy(target, handler)` 与 `Proxy.revocable(target, handler)`，支持 `get`/`set`/`has`/`deleteProperty`/`ownKeys`/`apply`/`construct`/`getPrototypeOf`/`setPrototypeOf` 全部常用 trap 及 `util.types.isProxy`）、`Reflect`（`get`/`set`/`has`/`deleteProperty`/`ownKeys`/`apply`/`construct`/`defineProperty`/`getOwnPropertyDescriptor`/`isExtensible`/`preventExtensions`/`getPrototypeOf`/`setPrototypeOf`）、`Iterator.from` 与 ES2025 迭代器辅助方法（`map`/`filter`/`take`/`drop`/`flatMap`/`reduce`/`toArray`/`forEach`/`some`/`every`/`find`）、`DisposableStack`/`AsyncDisposableStack`、`Function.prototype.call`/`apply`/`bind`、`Object.prototype.toString.call`（含 `[Symbol.toStringTag]`）/`hasOwnProperty.call`、`Blob`/`File`（含 `.stream()`）、`FormData`、`ReadableStream`/`WritableStream`/`TransformStream`/`CompressionStream`/`DecompressionStream`/`TextEncoderStream`/`TextDecoderStream`、`ByteLengthQueuingStrategy`/`CountQueuingStrategy`、`URL`（含构造期自动 IDNA/Punycode 编码）/`URLSearchParams`、`TextEncoder`/`TextDecoder`（含 `{ stream: true }` 流式分块解码）、`Headers`/`Request`/`Response`/`fetch`（含 `{ signal }` 取消、`.body`、`arrayBuffer()`/`blob()`/`formData()`）、`WebSocket`（`ws://` 与 `wss://`）、`Event`/`CustomEvent`/`MessageEvent`/`CloseEvent`/`EventTarget`、`AbortController`/`AbortSignal`（含 `abort`/`timeout`/`any`）、`DOMException`、`MessageChannel`/`MessagePort`、`BroadcastChannel`、`encodeURI`/`decodeURI`/`encodeURIComponent`/`decodeURIComponent`/`escape`/`unescape`、`atob`/`btoa`、`structuredClone` 与全局 `crypto`（`randomUUID`/`getRandomValues`/`subtle`、`CryptoKey`） |
| Map、Set 与 Weak 集合 | `new Map(entries?)`、`Map.groupBy`、`new Set(iterable?)`、ES2025 Set 集合代数（`union`/`intersection`/`difference`/`symmetricDifference`/`isSubsetOf`/`isSupersetOf`/`isDisjointFrom`）、`new WeakMap(entries?)`、`new WeakSet(iterable?)`（确定性零 GC，ARC 析构即时清理）、size、set、get、add、has、delete、clear、keys、values、entries、forEach、`for...of`、`instanceof Map/Set/WeakMap/WeakSet` |
| Object | `Object.keys`、`Object.values`、`Object.entries`、`Object.fromEntries`、`Object.assign`、`Object.hasOwn`、`Object.is`、`Object.create`、`Object.getPrototypeOf`/`setPrototypeOf`、`Object.defineProperty`、`Object.defineProperties`、`Object.getOwnPropertyNames`、`Object.getOwnPropertyDescriptor`、`Object.getOwnPropertyDescriptors`、`Object.getOwnPropertySymbols`、`Object.freeze`/`isFrozen`、`Object.seal`/`isSealed`、`Object.preventExtensions`/`isExtensible`、`Object.groupBy` |
| JSON | `JSON.parse`（含 `reviver` 递归转换函数）、`JSON.stringify`（含嵌套对象/数组、转义、Unicode、格式化缩进、`replacer`、`toJSON`、可捕获 `SyntaxError`/`TypeError` 与循环引用检测）、`JSON.rawJSON` 与 `JSON.isRawJSON` |
| Math | abs、ceil、floor、trunc、round、sqrt、cbrt、pow、hypot、min、max、sign、sin、cos、tan、asin、acos、atan、atan2、sinh、cosh、tanh、asinh、acosh、atanh、exp、expm1、log、log1p、log2、log10、clz32、imul、fround、f16round、random |
| 数值常量 | NaN、Infinity 和 Math 的 E、PI、LN2、LN10、LOG2E、LOG10E、SQRT2、SQRT1_2 |

方法使用点号直接调用。字符串位置按 UTF-16 码元计数，支持中文和完整的代理对；生成孤立代理项时会报错。大小写转换与正则 `i` 标志大小写折叠仅支持 ASCII；`split`、`search`、`match`、`matchAll`、`replace` 与 `replaceAll` 均已支持原生 `RegExp`（`replace`/`replaceAll` 支持 `$$`/`$&`/`` $` ``/`$'`/`$1..$99` 模板与多参数/剩余参数回调函数）。`Number(...)`、`parseInt`、`parseFloat` 支持 ECMAScript 空白与进制规则；`toFixed` 基于精确 IEEE-754 二进制尾数舍入。浮点超越函数的末位可能因平台不同而有差异。

数组的 includes 能找到 NaN，`indexOf` / `lastIndexOf` 遵循严格相等规则。`sort` 与 `toSorted` 实现 ECMA-262 稳定排序并将 `undefined` 置于末尾。`push`、`pop`、`shift`、`unshift`、`splice`、`reverse`、`sort`、`fill` 为原地变更方法，需要 ARC 并参与循环引用检查；`toReversed`、`toSorted`、`toSpliced`、`with`、`concat`、`flat`、`flatMap` 返回新数组，两种内存模式均支持。暂不支持嵌套容器的自动字符串转换。

遍历以开始时的长度为上限，回调可读取元素、索引和原数组。reduce 的首个参数是累加器，空数组必须提供初始值。若回调缩短数组导致 map 需要产生空洞，程序会报错。

## Map、Set、Object 与 JSON

```powershell
node jex.ts build examples/data.ts --memory-stats
.\dist\data.exe
```

示例解析 JSON 数组，使用 `Map` 和 `Set` 汇总计数与去重标签，再通过 `Object.assign`、`Object.fromEntries`、`Array.from` 与 `JSON.stringify` 输出 `{"unique":2,"tags":["zig","ts"],"counts":{"Ada":2,"Lin":1}}`。

- `Map`、`Set` 与 `WeakMap`、`WeakSet`：`Map` 与 `Set` 遵循 SameValueZero 键语义与插入顺序，支持 `Map.groupBy` 与 ES2025 全部 7 个 Set 集合代数方法（兼容 Set-like 对象）；`WeakMap` / `WeakSet` 采用确定性零 GC 架构（仅按对象稳定 ID 索引不增加引用计数，键对象引用计数归零析构时由 `WeakRuntime` 立即清理对应槽位并释放关联值，未启用时编译期裁剪，需默认 ARC 模式）。`--no-arc` 模式支持 `Map`/`Set` 构造、只读查询、直接迭代、ES2025 集合代数与 `Map.groupBy`/`Object.groupBy`，拒绝 `WeakMap`/`WeakSet`、`set`/`add`/`delete`/`clear` 与迭代器变量。
- `Object.*` 扩展：`Object.create(proto, props?)` 支持 `null` 原型（空对象）与普通对象浅拷贝属性，`Object.defineProperty` 按数据属性赋值语义写入（单属性只读描述符请以 `Object.freeze` 替代），`Object.freeze`/`seal`/`preventExtensions` 在运行期拦截冻结对象修改与不可扩展对象新增属性并抛出可捕获的 `TypeError`，普通可扩展对象允许动态新增字符串属性（数组越界索引写入仍保持拒绝）。
- `node:fs` 现已覆盖全套同步 API（含 `fchmodSync`/`fdatasyncSync`/`chownSync`/`fchownSync`/`lchownSync`/`lutimesSync`）、42 项回调式异步 API（含 `fchmod`/`fdatasync`/`chown`/`fchown`/`lchown`/`lutimes`/`readv`/`writev`/`glob`/`exists`）、类导出（`Stats`/`Dirent`/`Dir`/`ReadStream`/`WriteStream` 支持 `instanceof`）、低层文件描述符与向量 I/O（`openSync`/`closeSync`/`readSync`/`writeSync`/`readvSync`/`writevSync`/`fstatSync`/`fsyncSync`/`fdatasyncSync`/`fchmodSync`/`fchownSync`/`ftruncateSync`/`futimesSync`、`fsp.open` `FileHandle` 含 `chmod`/`chown`/`datasync`）、目录流（`opendirSync`/`fsp.opendir`）、文件监听（`fs.watch`/`fsp.watch`/`fs.watchFile`/`fs.unwatchFile`）、显式可释放临时目录（`fs.mkdtempDisposableSync`/`fsp.mkdtempDisposable`）、`fs.openAsBlob` 及高阶文件操作（`cpSync`/`fsp.cp`、`globSync`/`fsp.glob`、`linkSync`/`fsp.link`、`statfsSync`/`fsp.statfs`、`fsp.chown`/`lchown`/`lutimes`）；`node:os` 补充 `networkInterfaces`、`getPriority`/`setPriority`；`node:util` 补充 `inherits`/`isArray`/`convertProcessSignalToExitCode`/`diff`/`debounce`/`throttle`/`markPromiseAsHandled`、`debuglog`/`debug`、`aborted`/`transferableAbortSignal`/`transferableAbortController`、`getSystemErrorMessage`/`getSystemErrorMap`/`formatWithOptions`/`toUSVString`/`parseEnv` 与 `MIMEType`/`MIMEParams`；`node:assert` 支持 `AssertionError` 构造与 `instanceof AssertionError`、`partialDeepStrictEqual`；`process` 支持完整 EventEmitter 监听器与 `beforeExit`/`exit`/`warning` 生命周期事件、`argv0`/`execArgv`/`ppid`/`release`/`features`/`availableMemory`/`constrainedMemory`/`memoryUsage.rss`/`emitWarning`/`loadEnvFile`/`kill`/`umask`/`abort`/`getBuiltinModule`（静态模块名）/`getActiveResourcesInfo`/`setUncaughtExceptionCaptureCallback`/`hasUncaughtExceptionCaptureCallback`/`allowedNodeEnvironmentFlags` 及 `delete process.env.K` / `'K' in process.env`。
- `keys()`、`values()`、`entries()` 返回单次可消费迭代器，默认 ARC 模式下支持 `.next()` 与跨循环续读；`--no-arc` 模式支持 `new Map(entries)`、`new Set(iterable)`、只读查询、直接迭代（`for...of`、展开、`Array.from`、`Object.fromEntries`）与面向新建对象字面量的 `Object.assign({}, ...)`，拒绝 `set`/`add`/`delete`/`clear`、迭代器变量绑定/`.next()` 与就地 `Object.assign(existing, ...)`。
- `Object.keys`、`Object.values`、`Object.entries` 与 `JSON.stringify` 遵循数组索引键升序在前、其余字符串键按插入顺序在后的属性遍历序。`Object.fromEntries` 支持数组、`Map` 与各类 entries 迭代器；`Object.assign` 可向普通对象和类实例新增或覆盖自有属性并检查循环引用。
- `JSON.parse` 复用 Zig `std.json` 解析并按 JS 语义转换数字、重复键、代理对与 `reviver` 后序递归回调（双内存模式均支持），非法 JSON 抛出可捕获的 `SyntaxError`；暂不支持 JSON 字符串中的孤立 UTF-16 代理项。`JSON.stringify` 支持 `space`、`replacer`（数组或函数）和 `toJSON`，遇到动态循环引用时抛出可捕获的 `TypeError`；`Array.from` 暂不支持第 3 个 `thisArg` 参数，`forEach` 暂不支持 `thisArg`。
- `Date` 严格遵循 ECMA-262 `±8.64e15 ms` 时间范围裁剪与外推格里高利历；Windows 平台通过系统时区 API 还原本地时区与夏令时偏移；支持无 `new` 直接调用 `Date()` 与 `toString()`/`toDateString()`/`toTimeString()`；无效日期调用 `toISOString()` 抛出可捕获 `RangeError`，`toJSON()` 返回 `null`。`--no-arc` 模式支持 `Date()`、`new Date()` 构造、只读查询与格式化，拒绝原地 `set*` / `setUTC*` 写入；暂不支持 locale 格式化方法（`toLocaleString` 等）。
- `RegExp` 采用 Zig 原生回溯 NFA 虚拟机实现（UTF-16 码元语义，带零宽循环防护与步数预算），支持命名捕获组 `(?<name>...)`、`\k<name>`、替换模板 `$<name>` 及正负后行断言 `(?<=...)`/`(?<!...)`，匹配数组同时暴露 `.index`、`.input` 与 `.groups` 并融入 `Object.keys`/`Object.hasOwn`/`JSON.stringify`。`--no-arc` 模式支持无状态 `test`/`exec` 以及 `search`、`match`、`matchAll`、`replace`、`replaceAll`、`split`，拒绝写入 `lastIndex` 以及带 `g`/`y` 标志的有状态 `exec`/`test`。暂不支持 `d`/`v` 标志及 Unicode 属性转义（`\p{...}`），遇到时会明确报告不支持。
- `Promise`、生成器、`for await...of` 与顶层 `await` 基于 Zig 原生状态机（`AsyncFrame`）与 FIFO 微任务队列实现，无追踪式 GC：`async` 函数、`function*`、`async function*` 及多模块 ESM 顶层 `await` 在编译器降级为显式基本块状态机（支持表达式任意位置 `await`/`yield`/`yield*`、`&&`/`||`/`??`/`?:`/`?.` 短路、`for`/`while`/`do...while`/`for...of`/`for await...of`/`for...in`/`switch` 与嵌套 `try/catch/finally`），`for await...of` 原生桥接异步生成器、`Readable`、`ReadableStream`、`readline.Interface`、`fs.Dir`、自定义 `[Symbol.asyncIterator]()` 与同步可迭代对象，模块全局变量延后至事件循环排空后统一释放，孤儿挂起帧在退出前确定性清理。由于挂起帧与待决 Promise 依赖共享可变状态，`--no-arc` 模式会在编译期与运行期明确拒绝 `Promise`、`queueMicrotask`、`async`、生成器与顶层 `await`。暂不支持自定义 thenable 对象（非原生 `Promise`）与异步成员逻辑赋值（`obj.x ??= await ...`）。
- 定时器事件循环基于 Zig `std.Io.Clock.awake` 单调时钟与阻塞等待实现，支持 `setTimeout`、`setInterval`、`setImmediate` 及其 `clear*` 取消接口，每次宏任务回调执行后自动排空微任务队列，未捕获异常时自动清理所有剩余定时器与微任务并零泄漏退出；定时器返回数字句柄（暂不支持 Node.js Timer 对象上的 `.ref()` / `.unref()` 方法），`--no-arc` 模式支持 `performance.now()`，拒绝定时器调度。
- 原生 `BigInt`、`Symbol` 与 `node:v8`：`BigInt` 基于 Zig `std.math.big.int.Managed` 实现任意精度大整数算术、位运算、跨类型数值比较、`asIntN`/`asUintN`、`process.hrtime.bigint()`、`BigInt64Array`/`BigUint64Array`、`DataView` 与 `Buffer` 64 位读写，并支持 `Map`/`Set` 键哈希、`util.isDeepStrictEqual`、`structuredClone`、`util.types.isBigInt64Array`/`isBigUint64Array` 与 `JSON.stringify` 抛出 `TypeError`；`Symbol` 支持唯一符号、`Symbol.for`/`keyFor`、8 个 well-known 符号、对象计算属性键 `{ [sym]: v }`、`Object.getOwnPropertySymbols`、自定义 `[Symbol.iterator]()` 迭代协议（适用于 `for...of`、展开、`Array.from`）以及 `events.addAbortListener` 返回对象上的真实 `[Symbol.dispose]()` 解绑；`node:v8` 提供无损二进制 `serialize`/`deserialize`（支持原始值、`BigInt`、`Date`、`RegExp`、`Array`/`Object`/`Map`/`Set`/`ArrayBuffer`/`Buffer`/`TypedArray`/`DataView`/`Error`）与 `getHeapStatistics`/`getHeapSpaceStatistics`/`cachedDataVersionTag`。三者均按需编译期裁剪，同时支持 ARC 与 `--no-arc`（只读路径）。暂不支持 `SharedArrayBuffer` 及 V8 内部二进制线格式跨引擎互通。
- `Blob` / `File`、`FormData` 与 `node:string_decoder`（`StringDecoder`）：`Blob`/`File` 支持字符串、`ArrayBuffer`/`TypedArray`/`DataView`/嵌套 `Blob` 拼接、MIME 小写规范化、`endings`（`transparent`/`native`）、`slice()`、`.stream()` 及异步 `text()`/`bytes()`/`arrayBuffer()`；全局 `FormData` 支持 `append`/`set`/`get`/`getAll`/`has`/`delete`/`keys`/`values`/`entries`/`forEach`/`for...of`、`File` 附件以及与 `Request`/`Response`/`fetch` 的 `multipart/form-data` 和 `application/x-www-form-urlencoded` 双向序列化与 `.formData()` 解析；`--no-arc` 支持 `Blob`/`File` 只读构造、`slice()`、`structuredClone` 与只读 `FormData` 查询/迭代，拒绝 `FormData` 变更、异步消费方法与有状态 `StringDecoder`。`StringDecoder` 原生缓冲跨分片的不完整多字节 UTF-8 与 base64/base64url 字节序列并在 `.end()` 时补全或输出 `U+FFFD`。
- `node:zlib` 基于 Zig 0.16.0 `std.compress.flate`、`std.compress.zstd`、`std.hash.Crc32` 以及按需预编译静态链接的官方 Google Brotli 1.1.0（`.jex/cache/deps/`，锁版本与 SHA-256 校验，未使用时不拉取不链接）实现同步（`gzipSync`/`gunzipSync`/`deflateSync`/`inflateSync`/`deflateRawSync`/`inflateRawSync`/`unzipSync`/`zstdCompressSync`/`zstdDecompressSync`/`brotliCompressSync`/`brotliDecompressSync`、`crc32`）、回调式异步与流式 `Transform`（`createGzip`..`createUnzip`/`createZstdCompress`/`createZstdDecompress`/`createBrotliCompress`/`createBrotliDecompress`，可与 `fs.createReadStream`/`createWriteStream` 及 `stream.pipeline` 串联）API，校验 gzip CRC32/ISIZE、zlib Adler32 尾部与 Brotli 解码状态并在数据损坏时抛出带 `Z_DATA_ERROR` 的可捕获 `Error`；全部同步 API 同时支持 ARC 与 `--no-arc`，回调与流式 API 需默认 ARC 模式。
- `node:sqlite` 基于按需预编译静态链接的官方 SQLite 3.49.1 amalgamation（`.jex/cache/deps/`，启用 FTS5、JSON1 与列元数据，锁版本与 SHA-256 校验，支持 `JEX_NATIVE_DEPS_DIR` 离线目录覆盖，未使用时不拉取不链接）原生实现 `DatabaseSync`（`exec`/`prepare`/`open`/`close`/`isOpen`/`location`/`setReadOnly`/`[Symbol.dispose]`）、`StatementSync`（`run`/`get`/`all`/`iterate`/`columns`/`sourceSQL`/`expandedSQL`/`setReadBigInts`/`setAllowBareNamedParameters`/`setAllowUnknownNamedParameters`/`setReturnArrays`，支持匿名 `?`/`?NNN`、命名 `:k`/`@k`/`$k`/裸名参数、BigInt 与 `Uint8Array` BLOB）、`sqlite.constants` 与 `ERR_SQLITE_ERROR`（含 `errcode`/`errstr`）；仅支持 `node:sqlite` 前缀导入（与 Node 24 一致），同时支持 ARC 与 `--no-arc` 且程序退出时自动确定性清理所有未关闭句柄。暂不支持 `createSession`/`applyChangeset`/`loadExtension`/`backup` 与自定义 JS 聚合/标量函数。
- `node:child_process` 基于 Zig 0.16.0 `std.process.spawn` 原生实现同步 `execFileSync`/`spawnSync`/`execSync`（双内存模式均支持，独立读写线程避免管道缓冲区死锁，支持 `cwd`/`env`/`encoding`/`input`/`shell` 及 `ENOENT` 错误码映射）与异步 `spawn`/`exec`/`execFile`/`fork`（需 ARC，`spawn` 提供 `pid`/`exitCode`/`killed`/`stdin`/`stdout`/`stderr`、`data`/`end`/`exit`/`close`/`error` 事件与 `kill()` 终止；`exec`/`execFile` 缓冲子进程输出并通过回调返回 `(err, stdout, stderr)`；`fork` 基于跨平台原生匿名管道与 4 字节小端长度前缀 JSON 帧实现双向父子进程 IPC，支持 `child.send`/`child.disconnect`/`child.connected`、`message`/`disconnect`/`exit`/`close`/`error` 事件、`silent`/`execArgv`/`cwd`/`env` 选项以及子进程侧 `process.send`/`process.disconnect`/`process.connected` 与 `process.on('message'|'disconnect')`）。暂不支持 `detached` 后台守护、句柄传递与自定义多文件描述符 `stdio` 数组。
- `node:timers`、`node:timers/promises` 与 `node:perf_hooks` 接入原生事件循环与系统实时时钟：`timers/promises` 的 `setTimeout`/`setImmediate`/`scheduler.wait`/`scheduler.yield` 与 `setInterval` 异步迭代器均支持 `{ signal }` 取消并自动清理监听器避免循环引用；`performance`（全局与 `node:perf_hooks`）支持 `now`、`timeOrigin`、`mark`、`measure`、`getEntries`、`getEntriesByName`、`getEntriesByType`、`clearMarks`、`clearMeasures`、`PerformanceObserver`（`observe`/`disconnect`/`takeRecords`/`supportedEntryTypes` 含 `'function'`），以及 `eventLoopUtilization`、`createHistogram`、`monitorEventLoopDelay` 与 `timerify`（退出前确定性释放所有记录与监听器，零泄漏）。
- `node:stream`、`node:stream/promises`、`node:stream/web`、全局 Web Streams 与 `node:readline`/`node:readline/promises`：Node 流实现 `Readable`（含 `Readable.from`（支持同步与异步可迭代）、`Readable.toWeb`/`fromWeb`）、`Writable`（含 `Writable.toWeb`/`fromWeb`）、`Duplex`（含 `Duplex.from`/`toWeb`/`fromWeb`）、`Transform`、`PassThrough`、`.pipe()`/`.unpipe()`、`pipeline`、`finished`、`compose`、`addAbortSignal` 以及 `isErrored`/`isReadable`/`isWritable`/`isDestroyed`/`isDisturbed` 状态判定，并与 `fs.createReadStream`/`createWriteStream`、`zlib.create*` 及 `readline`（`createInterface` 支持 `line`/`close` 事件、`\n`/`\r\n`/`\r` 断行、回调与 Promise 版 `question()` 及 `{ signal }` 中止；另支持 `clearLine`/`clearScreenDown`/`cursorTo`/`moveCursor`/`emitKeypressEvents` 终端光标与清屏辅助）无缝协作；Web Streams 实现 `ReadableStream`（`getReader`/`pipeThrough`/`pipeTo`/`tee`/`cancel`/`locked`）、`WritableStream`（`getWriter`/`close`/`abort`/`locked`）、`TransformStream`（`readable`/`writable`、自定义 `start`/`transform`/`flush`）、`TextEncoderStream`/`TextDecoderStream`、`ByteLengthQueuingStrategy`/`CountQueuingStrategy` 以及 `CompressionStream` / `DecompressionStream`（`gzip`/`deflate`/`deflate-raw`），并与 `Blob.prototype.stream()`、`Request`/`Response` `.body` 及 `for await...of` 互通；流与行读取器对象依赖共享可变状态，仅支持默认 ARC 模式（`is*` 状态判定支持双模式）。暂不支持背压 `highWaterMark` 精细阈值、`cork`/`uncork` 与 BYOB 读取器。
- `node:net`、`node:dgram`、`node:dns`（及 `node:dns/promises`）、`node:https`、`node:tls` 与 `node:module`：`net`/`dgram`/`dns` 直接基于 Zig 0.16.0 `std.Io.net` 原生实现，延续“后台 I/O 线程（`smp_allocator`）+ 主线程事件循环回调”零死锁架构；`node:net` 额外提供 `BlockList`（含 `BlockList.isBlockList`/`addAddress`/`addRange`/`addSubnet`/`check`/`rules`，兼容 IPv4/IPv6 与 IPv4-mapped IPv6）、`SocketAddress`（含 `SocketAddress.parse`，只读构造/查询支持双内存模式）与 `AutoSelectFamily` 默认配置；`node:dns` 与 `node:dns/promises` 内置 RFC 1035 UDP 编解码器与 Windows `dnsapi.dll` 查询支持，完整实现 `lookup`/`lookupService`/`resolve`/`resolve4`/`resolve6`/`resolveTxt`/`resolveMx`/`resolveSrv`/`resolveCname`/`resolveNs`/`resolvePtr`/`resolveSoa`/`resolveCaa`/`resolveAny`/`reverse`、`Resolver` 类、`getServers`/`setServers`、`getDefaultResultOrder`/`setDefaultResultOrder`、`ADDRCONFIG`/`V4MAPPED`/`ALL` 及全部 24 项 DNS 错误码常量；`node:https` 基于按需预编译静态链接的官方 Mbed-TLS 3.6.3 原生实现 `https.createServer` / `https.Server`（与 `HttpIncoming`/`HttpServerRes` 复用），并支持 `https.request`/`https.get` 的自定义 `ca`/`rejectUnauthorized`/`servername` 与默认 `https:` 协议、`Agent`/`globalAgent`；`node:tls` 基于 Zig `std.crypto.tls.Client` 与 Mbed-TLS 3.6.3 原生实现 `tls.createServer`/`tls.Server`（双向加密流、ALPN 协商）、`tls.connect`/`TLSSocket`、`tls.rootCertificates`（双模式支持）及 `DEFAULT_MIN_VERSION`/`DEFAULT_MAX_VERSION`；`node:http2` 基于按需预编译静态链接的官方 nghttp2 1.65.0 + Mbed-TLS 3.6.3 ALPN `"h2"` 原生实现明文 h2c `http2.createServer`、安全 `http2.createSecureServer`、`http2.connect`、`Http2Session`/`Http2Stream`（`request`/`respond`/`write`/`end`/`close`/`goaway`）、`http2.constants` 与 `http2.getDefaultSettings`（常量与默认设置支持双模式）；`node:module` 提供 `Module` 类（`new Module(id, parent)` 与 `instanceof Module`）、`builtinModules`、`isBuiltin()`（含 `node:test`/`node:sqlite` 前缀规则）、`findPackageJSON(specifier, base?)`（支持相对/绝对路径、`file://` URL、`URL` 对象、裸包名与 `@scope/pkg`）以及基于编译期静态改写的 `createRequire(import.meta.url)`（同时支持 ARC 与 `--no-arc`），并配套支持 `node_modules` 模块解析、静态 CommonJS / JSON 编译与 `jex.compat.json` 社区兼容补丁重定向。暂不支持 Unix Domain Socket、`Module._extensions`/动态 `require(expr)` 与 UDP 组播/广播选项。
- Node.js 内置模块支持带或不带 `node:` 前缀的静态默认导入、具名导入、命名空间导入、重导出及一等函数值传递（如 `paths.map(posix.dirname)`）；不支持的 `node:*` 模块或未知导出会在编译期明确报错。`node:os` 提供 `EOL`/`devNull`/`platform`/`arch`/`type`/`endianness`/`tmpdir`/`homedir`/`hostname`/`availableParallelism`/`cpus`/`totalmem`/`freemem`/`uptime`/`release`/`version`/`machine`/`loadavg`/`userInfo`；`node:path`（含 `posix`/`win32`）补充 `toNamespacedPath` 与 `matchesGlob`（支持 `*`/`**`/`?`/`[...]`/`{a,b}`）；`node:fs` 同步 API 抛出带有与 Node.js 对齐的 `code`（如 `ENOENT`、`EEXIST`、`EISDIR`/`ERR_FS_EISDIR`、`ERR_INVALID_ARG_TYPE`）的可捕获错误，`statSync`/`lstatSync` 与 `readdirSync(..., { withFileTypes: true })` 返回带 `isFile()` / `isDirectory()` / `isSymbolicLink()` 的原生对象，另支持 `mkdtempSync`/`symlinkSync`/`readlinkSync`/`truncateSync`/`chmodSync`/`utimesSync` 及 `fs.createReadStream`/`fs.createWriteStream`；`node:fs/promises` 与 `fs.promises` 覆盖对应全部异步接口并基于原生 Promise 包装。`--no-arc` 模式支持全部同步 `node:path`、`node:os`、`node:fs`（含 `writevSync`/`mkdtempDisposableSync`）、`node:zlib`、`node:child_process` 同步接口、`net.isIP*`、`node:module` 与只读 `process` 能力，拒绝 `process.env` 写入/删除、`node:fs/promises` / `fs.promises` 及流与异步网络 I/O。
- `URL` 与 `URLSearchParams` 按 WHATWG URL 规范在 Zig 原生实现，支持构造期自动 IDNA/Punycode Unicode 主机名编码（如 `new URL('https://mañana.example')`）、相对解析、默认端口规范化、百分号编解码、UTF-16 码元序稳定 `sort()`、`JSON.stringify` / `String(...)` 集成与 `node:url` 的 `fileURLToPath` / `pathToFileURL` / `domainToASCII` / `domainToUnicode` / `format` / `urlToHttpOptions`（含 `URLPattern`、`URL.createObjectURL`/`revokeObjectURL` 与 `node:buffer` `resolveObjectURL`）；默认 ARC 模式下 `url.searchParams` 与 `url.search` 双向实时同步，且 `URLSearchParams` 脱离父 `URL` 存活时通过弱回指清零避免循环引用与悬空指针；`--no-arc` 模式支持构造、只读查询、直接迭代与转换，拒绝 `URL` 属性写入及 `append`/`set`/`delete`/`sort`。
- `TextEncoder` 与 `TextDecoder` 原生支持 UTF-8（含 BOM 剥离、`fatal` 严格校验、`{ stream: true }` 跨分片多字节缓冲流式解码与 WHATWG maximal-subpart `U+FFFD` 替换）及 `windows-1252`/`latin1`/`ascii` 解码；`TextEncoder.encodeInto` 与 `{ stream: true }` 状态缓冲仅在默认 ARC 模式可用；暂不支持 CJK 等其他传统编码标签。
- `node:crypto` 与全局 WebCrypto `crypto.subtle` 直接复用 Zig `std.crypto` 与系统安全随机源 `std.Io.randomSecure`：同步/流式/异步回调接口支持 `md5`/`sha1`/`sha224`/`sha256`/`sha384`/`sha512`/`sha3-*`/`blake2*` 哈希与 HMAC、`createCipheriv`/`createDecipheriv`（`aes-128/192/256-gcm`、`aes-128/192/256-cbc/ecb/ctr`、`chacha20-poly1305`）、`pbkdf2`/`pbkdf2Sync`、`scrypt`/`scryptSync`、`hkdf`/`hkdfSync`、`argon2`/`argon2Sync`（`argon2d`/`argon2i`/`argon2id`）、`timingSafeEqual`/`randomBytes(size, cb?)`/`randomFill`/`randomFillSync`/`randomInt`/`randomUUID`/`randomUUIDv7`/`getHashes`/`getCiphers`/`getCipherInfo`/`getCurves`/`getFips`/`setFips`/`secureHeapUsed`、`crypto.constants`、`createSecretKey`/`generateKey`/`generateKeySync('hmac'|'aes')`、`createSign`/`createVerify`（流式 `update` + `sign`/`verify`）、`createECDH`/`ECDH.convertKey`（P-256 / P-384）、`createDiffieHellman`/`getDiffieHellman`/`createDiffieHellmanGroup`（`modp1`/`modp2`/`modp5`/`modp14`）、`generatePrime`/`generatePrimeSync`/`checkPrime`/`checkPrimeSync`、`KeyObject.from`/`.equals`、`new crypto.X509Certificate(pemOrDer)`（ASN.1 解析、`subject`/`issuer`/`serialNumber`/`validFrom`/`validTo`/`ca`/`raw`/`fingerprint*`/`publicKey`/`verify`/`checkIssued`/`toString`/`toJSON`），以及 Ed25519、ECDSA（P-256 / P-384）、X25519、基于 Mbed-TLS 3.6.3 的完整 **RSA / RSA-PSS**（`generateKeyPair`/`generateKeyPairSync`、`createPublicKey`/`createPrivateKey`、`KeyObject.export` 支持 `spki`/`pkcs8`/`pkcs1` PEM/DER、`sign`/`verify`/`createSign`/`createVerify` 支持 PKCS#1 v1.5 与 PSS、`publicEncrypt`/`privateDecrypt`/`privateEncrypt`/`publicDecrypt` 支持 OAEP 与 PKCS#1、`X509Certificate` RSA 验签）与后量子 **ML-KEM（`ml-kem-512`/`ml-kem-768`/`ml-kem-1024`）** 非对称密钥、签名、密钥协商与 KEM 封装（`generateKeyPair`/`generateKeyPairSync`、`encapsulate`/`decapsulate`、`createPublicKey`/`createPrivateKey`、`KeyObject.prototype.export`、`crypto.sign`/`crypto.verify`、`crypto.diffieHellman`）；全局 `crypto.subtle`（及 `node:crypto` 的 `webcrypto.subtle`）原生实现 `digest`、`generateKey`、`importKey`/`exportKey`（`raw`/`spki`/`pkcs8`/`jwk`）、`sign`/`verify`（HMAC / Ed25519 / ECDSA P-256 & P-384）、`encrypt`/`decrypt`（AES-128/192/256 GCM/CBC/CTR）、`wrapKey`/`unwrapKey` 与 `deriveBits`/`deriveKey`（HKDF / PBKDF2 / X25519 / ECDH P-256 & P-384）及 `CryptoKey`。无状态同步 `node:crypto` 接口（含 RSA/RSA-PSS、ML-KEM、`randomUUIDv7`/`getCipherInfo`/`getFips`/`secureHeapUsed`、`generatePrimeSync`/`checkPrimeSync`、`KeyObject.equals`、`ECDH.convertKey`、`X509Certificate`、`createSecretKey`/`generateKeySync`/`getCurves`、Ed25519 / ECDSA / X25519 同步接口与 `crypto.constants`）同时支持 ARC 与 `--no-arc`；流式哈希/签名/加解密、`ECDH`/`DiffieHellman` 实例、异步回调 API、`randomFillSync` 与 `crypto.subtle` 需要默认 ARC 模式。暂不支持 WebCrypto RSA 算法与 `parsePKCS12`。
- `node:stream/consumers`、`node:diagnostics_channel`、`node:async_hooks`（`AsyncLocalStorage`）、`node:constants`、`node:worker_threads`、`node:test`、独立子路径（`node:path/posix`、`node:path/win32`、`node:util/types`）与全局 `DOMException` / `MessageChannel` / `MessagePort` / `WebSocket` 客户端：`stream/consumers` 的 `text`/`json`/`buffer`/`arrayBuffer`/`blob` 统一消费 Node `Readable` 与 Web `ReadableStream`；`diagnostics_channel` 提供全局命名通道缓存、发布订阅与 `tracingChannel`；`AsyncLocalStorage` 通过引用计数不可变上下文快照自动跨 `Promise`/`async/await`/`queueMicrotask`/`process.nextTick`/`setTimeout`/`setImmediate` 传播（并支持 `AsyncLocalStorage.snapshot()` 与 `AsyncLocalStorage.bind()`），未启用时零开销；全局 `DOMException`（含完整 WHATWG 遗留错误码表、`instanceof DOMException`/`instanceof Error` 及 `structuredClone` 保留，双模式支持）与 `node:constants` / `fs.constants` / `os.constants` / `zlib.constants` / `crypto.constants` 均同时支持 ARC 与 `--no-arc`；全局与 `node:worker_threads` 的 `MessageChannel`/`MessagePort` 基于弱对端指针零环实现异步 `structuredClone` 消息通道（支持 `postMessage`/`start`/`close`/`onmessage`/`addEventListener` 与 Node 风格 `on('message')`），并新增全局与 `node:worker_threads` 同进程 `BroadcastChannel`（基于 `EventTarget` 与微任务 `structuredClone` 广播，支持 `postMessage`/`close`/`onmessage`/`addEventListener`/`ref`/`unref`），同时暴露主线程 `isMainThread: true`、`threadId: 0`；`node:test` 提供原生串行测试运行器（`test`/`it`/`describe`/`suite` 含 `.skip`/`.todo`/`.only`/`.expectFailure` 与 `{ only, expectFailure }` 选项、`before`/`after`/`beforeEach`/`afterEach`、异步测试与嵌套 `t.test()` 子测试、`t.plan(count)`、`t.assert.*` 与 `t.assert.snapshot()`（含 `snapshot.setDefaultSnapshotSerializers`/`setResolveSnapshotPath` 及 `--test-update-snapshots`）、`t.skip()`/`t.todo()`/`t.diagnostic()` 以及完整 `mock` / `t.mock` API：`mock.fn`/`mock.method`/`mock.reset`/`mock.restoreAll` 与 `fn.mock.calls`/`callCount`/`mockImplementation`/`mockImplementationOnce`/`resetCalls`/`restore`，失败时返回退出码 1 且保持零内存泄漏），配套 `node:test/reporters` 提供 `tap`/`dot` 异步生成器报告器与支持函数调用和 `new spec()` Transform 流的 `spec` 报告器；全局 `WebSocket` 客户端在后台 I/O 线程原生实现 RFC 6455 `ws://` 与基于 `TlsStream` 的 `wss://` 握手、客户端掩码帧、分片重组、Ping/Pong 心跳与主线程事件回调（`onopen`/`onmessage`/`onerror`/`onclose` 及 `addEventListener`、`binaryType` 支持 `'blob'`/`'arraybuffer'`）。异步/网络/通道/测试运行器需默认 ARC 模式。暂不支持 `worker_threads.Worker` 多线程 JS 隔离执行、`MessagePort` `transferList`、`WebSocket` `permessage-deflate` 压缩扩展、`AsyncResource` 底层钩子以及 `node:test` 并发模式。
- `Headers`、`Request`、`Response`、`fetch` 与 `node:http` / `node:https` / `node:http2` 基于 Zig 0.16.0 `std.http`、`std.Io.net` 与按需静态链接的 Mbed-TLS 3.6.3 / nghttp2 1.65.0 原生实现，采用“后台网络 I/O 线程 + 主线程事件循环回调”的零死锁架构：所有 JS 对象分配、ARC 引用计数、回调与 Promise 结算严格在主线程完成，后台线程仅使用 `smp_allocator` 搬运纯字节，支持同进程 `http.createServer` / `https.createServer` / `http2.createServer` / `http2.createSecureServer` 与并发 `fetch` / `http.request` / `http.get` / `https.request` / `https.get` / `http2.connect` 互调、HTTP/HTTPS/HTTP2（含原生 TLS/ALPN 与 gzip/deflate/zstd 自动解压）、`FormData` 请求体与 `.formData()` 解析、`.body` `ReadableStream` 读取、`follow`/`manual`/`error` 重定向策略以及 `fetch(url, { signal })` 取消。`--no-arc` 模式支持 `Headers`/`Request`/`Response` 只读构造、查询、迭代、`clone()`、`http.STATUS_CODES`/`http.METHODS` 以及 `http2.constants`/`http2.getDefaultSettings()`，拒绝 `fetch`、`node:http`/`node:https`/`node:http2` 网络 I/O、`Headers` 变更与基于 Promise 的 `text()`/`json()`/`bytes()`/`arrayBuffer()`/`blob()`/`formData()` 及 `.body`。暂不支持持久连接池复用、HTTP/2 服务器推送与真正的逐帧网络分块流式上传。
- `node:events`（`EventEmitter`、`class X extends EventEmitter`、`EventEmitter.defaultMaxListeners`、`events.once`/`on`、`getEventListeners`、`getMaxListeners`/`setMaxListeners`、`listenerCount`、`errorMonitor`、`captureRejectionSymbol`/`captureRejections`、`addAbortListener`）、`Event`/`CustomEvent`/`EventTarget` 与 `AbortController`/`AbortSignal`（含 `AbortSignal.abort`/`timeout`/`any`）原生实现于 Zig 运行时：所有监听器注册均参与 ARC 循环引用检测，`events.once` 通过配对编号清理避免闭包环，`AbortSignal` 触发时两阶段标记并通知依赖信号；`--no-arc` 支持只读 `Event`/`CustomEvent` 构造与 `AbortSignal.abort()`，拒绝 `EventEmitter`/`EventTarget`/`AbortController`/`addAbortListener` 与事件变更。暂不支持 `Symbol` 事件名、`EventEmitter` 的 `newListener`/`removeListener` 元事件及 `EventTarget` 捕获阶段。
- `node:assert`（及 `node:assert/strict`）、`node:util`（含完整 `util.parseArgs`、`util.styleText` 48 种 ANSI 样式与 TTY 检测、`util.deprecate`、`util.getSystemErrorName`）、`node:querystring`、`node:tty`（`isatty`）、`node:console`（`new Console(stdout, stderr?)` 自定义流输出）、`node:punycode`（RFC 3492 `encode`/`decode`/`toASCII`/`toUnicode`/`ucs2`）、`process.nextTick`/`uptime`/`hrtime`/`memoryUsage` 与全局 `encodeURI`/`decodeURI`/`encodeURIComponent`/`decodeURIComponent`、`atob`/`btoa`、`structuredClone`、`crypto.getRandomValues`/`randomUUID` 及扩展 `console.*` 均按 Node.js 24 语义实现（含 `AssertionError`/`ERR_ASSERTION`、`URIError`、`InvalidCharacterError`、`DataCloneError`、`QuotaExceededError`）；除异步/可变接口（`util.promisify`/`callbackify`/`deprecate`、`assert.rejects`/`doesNotReject`、`crypto.getRandomValues`、`process.nextTick`、`new Console`）需 ARC 外，其余均同时支持 ARC 与 `--no-arc`。暂不支持 `structuredClone` 的 `transfer` 转移列表、自定义类实例原型克隆与 `tty.ReadStream`/`WriteStream`。

## 数组和普通对象

```powershell
node jex.ts build examples/collections.ts --memory-stats
.\dist\collections.exe Ada
```

购物车示例输出 `coffee-Ada 2 48`。支持稠密数组、length、索引、普通对象字面量（含属性简写、方法简写 `{ foo(x) {} }`、`get`/`set` 存取器与 `this` 绑定）、点访问、动态键、嵌套读取、`delete obj.prop`、`prop in obj` 与 `for...in`。缺失的普通字段或越界索引返回 undefined。可把数组和对象传入函数、返回给调用方，或通过严格/抽象相等比较引用身份。

默认模式允许用独立的 `=` 语句修改已有字段和已有索引，并支持函数作为对象附加属性/方法（`fn.prop = ...`、`fn.prototype`）、ES5 原型构造函数（`new Foo()`、`x instanceof Foo`）、`Object.create`/`Object.setPrototypeOf` 动态原型链查找与 `Object.defineProperty` getter/setter 存取器描述符。所有别名可见修改。产生环或直接写入越界数组索引会在运行时报告错误并以状态码 2 退出。可用 push 追加元素。暂不支持稀疏数组、直接打印整个容器或对象的隐式类型转换。

`--no-arc` 允许读取和重新绑定变量，类实例初始化之外禁止属性写入。复制容器时保留原始身份编号。对局部变量的直接索引或属性访问会借用容器。跨变量、跨函数和嵌套读取仍可能产生深拷贝。共享子树多的结构可能显著放大内存开销。

## 无追踪式 GC

两种模式均不做全堆追踪回收。字符串字面量和命令行参数借用整个进程有效的存储。临时值在消费后释放，变量被覆盖或离开作用域时释放原值。默认模式在写入容器引用时检查待写入的子图，拒绝循环引用。

- 默认使用单线程 ARC。读取动态字符串时共享其内容，最后一个持有者放弃引用时释放。
- `--no-arc` 禁用引用计数。读取持有动态字符串的变量时复制内容，函数调用和返回转移所有权。多次读取长字符串会增加复制成本。

```powershell
node jex.ts build examples/memory.ts --memory-stats -o dist/arc.exe
node jex.ts build examples/memory.ts --no-arc --memory-stats -o dist/noarc.exe
.\dist\arc.exe long
.\dist\noarc.exe long
```

`long` 运行十万轮，省略时运行一千轮。`--memory-stats` 让生成的程序在正常结束前向 stderr 输出动态字符串创建数、释放数、存活字节数和峰值字节数。若数量不匹配或仍有存活字节则退出码为 3。统计只计算字符串内容，不包括引用计数、分配器开销、栈或进程常驻内存。

使用容器时还会打印 `JEX_COLLECTIONS`，分别记录创建数、销毁数和同时存活的容器数峰值。正常结束时若创建和销毁数不同也会返回 3。

## 参与开发

从 [贡献指南](CONTRIBUTING.md) 里的小用例开始。查看 [社区组件选型](COMPONENTS.md) 和 [长期目标](ROADMAP.md) 时，请以本页列出的范围为当前版本能力。
