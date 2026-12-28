# Contributing to Jex

Read the [repository conventions](AGENTS.md) before adding files. Write all maintenance and test scripts in directly executable TypeScript ESM with explicit `.ts` imports. Keep JavaScript examples as compiler inputs only.

Start with a small program that Node.js can run. Report the source, Node and Zig versions, OS and architecture, command, expected stdout and actual output or diagnostic. Remove secrets and private paths from reports.

## Reproduce

Use Node 24 and Zig 0.16.0. Run `npm ci --ignore-scripts` and `npm run check` from the repository root. Only run source and tests you trust. The test runner runs both Node programs and generated native programs.

## Where to start

- Add a tiny case to `tests/run.ts`. A good first case covers shadowed variables, signed zero, unicode text or nested conditions. Test the same program with different command-line arguments.
- Improve unsupported syntax messages in `src/frontend.ts`. Include line and column. Reject unsupported semantics explicitly.
- Extend the Zig code generator and runtime together. For short-circuit expressions, include a side effect in the skipped branch and check that the left operand runs once.

## Review checklist

1. Compare native output and exit status with Node on the same source. Include at least one failing input.
2. Use `node jex.ts emit-zig examples/fib.ts -o dist/fib.zig` to inspect the result. Keep user identifiers and string content separate from generated code.
3. Run `npm run check`. Keep binaries, dependency folders and caches out of commits.
4. Describe any new build dependency, its license, disk impact and whether it reaches the final executable.

## Current boundaries

Use `tests/fixtures/control.ts` and `tests/fixtures/exceptions.ts` for control flow. Each native function tracks its pending return or loop jump. Only explicit throws propagate through the synchronous call chain. A finalizer saves the previous completion and either restores it or releases the superseded value. Check that partial argument lists, callback results and temporaries are released on every exit, including uncaught throws in both memory modes.

Class declarations use module slots as stable identities. The Zig method table stores native code pointers and parent slot numbers. The caller owns the receiver while a method runs. A closure that captures this acquires its own reference or copy. Check field initialization order, overrides, static dispatch and cycles with `tests/fixtures/classes.ts` and `tests/fixtures/class-write.ts`. In no-ARC mode only initializers and direct constructor field initialization may write to the new instance.

Use `tests/fixtures/modern.ts` for destructuring, iteration, spread, templates and short-circuit regressions. The linker and frontend share binding discovery. Reserve all names before lowering defaults, then initialize them left to right. Fixed parameters consume their argument once. Rest parameters acquire their own values before the frame releases extra arguments. A spread builder transfers its elements to the consumer and frees its temporary buffer.

For a new built-in, check lexical shadowing in `src/lower-expr.ts` / `src/lower-builtin.ts` (or `src/node-builtins.ts` / `src/node-builtins-extra.ts` for `node:*` built-in modules) and implement the operation in a focused Zig module under `src/` (`builtins.zig`, `container-ops.zig`, `iter-pack.zig`, `number.zig`, `string-extra.zig`, `array-extra.zig`, `collections.zig`, `objects.zig`, `date.zig`, `date-parse.zig`, `regex-parse.zig`, `regex-vm.zig`, `regex.zig`, `promise.zig`, `promise-comb.zig`, `timers.zig`, `buffer.zig`, `buffer-ops.zig`, `process.zig`, `node-os.zig`, `node-path.zig`, `node-fs.zig`, `url-params.zig`, `url.zig`, `text-codec.zig`, `node-crypto.zig`, `http-headers.zig`, `http-fetch.zig`, `node-http-server.zig`, `node-http-client.zig`, `node-events.zig`, `abort-signal.zig`, `node-util-assert.zig`, `web-globals.zig`, `typed-arrays.zig`, `blob-decoder.zig`, `node-zlib.zig`, `node-child-process.zig`, `node-timers-perf.zig`, `node-stream.zig`, `node-stream-ops.zig`, `node-stream-io.zig`, `node-readline.zig`, `web-streams.zig`, `web-streams-ops.zig`, `form-data.zig`, `node-https-mod.zig`, `node-crypto-cipher.zig`, `web-compression.zig`, `node-util-parseargs.zig`, `node-tty-console-puny.zig`, `node-crypto-key.zig`, `node-crypto-ec.zig`, `web-crypto-subtle.zig`, `node-consumers-diag-als.zig`, `node-constants.zig`, `message-channel.zig`, `node-tls.zig`, `node-test.zig`, `web-socket.zig`, `node-net.zig`, `node-dgram.zig`, `node-dns.zig`, `node-dispatch-extra.zig`, `node-dispatch.zig`, `json.zig`, or a new domain file). Keep every source file under 600 lines and every function under 120 lines (enforced by `scripts/layout.ts`). The generator embeds runtime modules alongside `src/runtime.zig`, and `jex.ts` hashes every `src/**/*.zig` file for cache invalidation. Method calls consume the receiver and arguments, so acquire or transfer any return value that must outlive them. Extend the Node comparison fixtures under `tests/fixtures/` (and thematic drivers like `tests/stdlib.ts` / `tests/node-stdlib.ts`) and exercise both memory modes for read-only operations.

Use `tests/modules.ts` for module regressions. `src/modules.ts` resolves local modules, rejects cycles and links imports to their original binding. `src/frontend.ts` lowers module initializers in dependency order and keeps functions reachable through calls and function values. Module slots live through the entry function and are released at its exit. Preserve top-level side effects and test both memory modes when changing this path.

Collections are dense arrays or plain objects. In ARC mode each slot owns its contents and a write must reject back edges. In no-ARC mode deep copies preserve identity and all member writes are rejected. A direct read from a local borrows the parent. Always acquire the child before dropping a temporary parent. Retain a snapshot before evaluating computed keys that could rebind the parent. Closure environments own their captures. Shared mutable bindings use cells in ARC builds. Include both environments and cells in cycle checks.

Expressions yield one owned value. Reading a dynamic string retains it in ARC builds or copies it in no-ARC builds. Calls consume arguments and transfer their result to the caller. Slots release the previous value on replacement and the current value at scope exit. Keep these rules intact for early returns, branch conditions and discarded expressions. Run the memory tests in both modes before adding a new value type.

`jex.ts` drives the local CLI. `src/frontend.ts` uses the prebuilt Oxc parser and lowers a checked subset to JSON. Each function has an arity, a local slot count and a statement list. The first function is the entry point. `src/codegen.zig` emits Zig functions and embeds `src/runtime.zig`. The private IR is for trusted compiler output only. Its format is not stable.

The initial migration priority is to move name binding and lowering into Zig while keeping the same differential tests.
