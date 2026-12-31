// Embedded runtime networking, stream, worker, TLS, HTTP/2, and test module tables.
const rt_embed = @import("rt_embed");
const std = @import("std");
const rt = @import("codegen-rt.zig");
const Features = rt.Features;
const WriteError = std.Io.Writer.Error;

fn emitFragment(out: *std.Io.Writer, raw: []const u8) WriteError!void {
    const begin = std.mem.indexOf(u8, raw, "// @jex-zls:begin") orelse return out.writeAll(raw);
    const end_marker = std.mem.indexOfPos(u8, raw, begin, "// @jex-zls:end") orelse return out.writeAll(raw);
    var after = end_marker + "// @jex-zls:end".len;
    if (after < raw.len and raw[after] == 10) after += 1;
    try out.writeAll(raw[0..begin]);
    try out.writeAll(raw[after..]);
}

pub fn emitNetStreamModules(out: *std.Io.Writer, f: Features) WriteError!void {
    if (f.events) {
        try emitFragment(out, rt_embed.read("node/node-events.zig"));
        try emitFragment(out, rt_embed.read("node/node-events-web.zig"));
        try emitFragment(out, rt_embed.read("node/node-events-self.zig"));
        try emitFragment(out, rt_embed.read("web/abort-signal.zig"));
        try emitFragment(out, rt_embed.read("node/node-events-extra.zig"));
        try emitFragment(out, rt_embed.read("node/node-events-extra-on.zig"));
        try emitFragment(out, rt_embed.read("builtins/process-events.zig"));
    } else try out.writeAll(
        "const EventEmitterObj = opaque {}; const EventObj = opaque {}; const EventTargetObj = opaque {}; " ++
            "const AbortSignalObj = opaque {}; const AbortControllerObj = opaque {}; " ++
            "const NodeEvents = struct {}; const NodeEventsExtra = struct {}; const WebEventsBuiltin = struct {}; const AbortBuiltin = struct {}; const ProcessEvents = struct {};\n",
    );
    if (f.http_web) {
        try emitFragment(out, rt_embed.read("web/http-headers.zig"));
        try emitFragment(out, rt_embed.read("web/form-data.zig"));
        try emitFragment(out, rt_embed.read("web/http-fetch.zig"));
        try emitFragment(out, rt_embed.read("web/http-request.zig"));
        try emitFragment(out, rt_embed.read("web/http-response.zig"));
    } else try out.writeAll(
        "const HeadersObject = opaque {}; const RequestObject = opaque {}; const ResponseObject = opaque {}; const FormDataObj = opaque {}; " ++
            "const HeadersBuiltin = struct {}; const RequestBuiltin = struct {}; const ResponseBuiltin = struct {}; " ++
            "const FormDataBuiltin = struct {}; const FetchBuiltin = struct {}; const FetchRuntime = struct {};\n",
    );
    if (f.http_node) {
        try emitFragment(out, rt_embed.read("node/node-http-io.zig"));
        try emitFragment(out, rt_embed.read("node/node-http-io-proto.zig"));
        try emitFragment(out, rt_embed.read("node/node-http-server.zig"));
        try emitFragment(out, rt_embed.read("node/node-http-server-api.zig"));
        try emitFragment(out, rt_embed.read("node/node-http-pool.zig"));
        try emitFragment(out, rt_embed.read("node/node-http-client.zig"));
        try emitFragment(out, rt_embed.read("node/node-http-client-api.zig"));
        try emitFragment(out, rt_embed.read("node/node-http-wire-client.zig"));
        try emitFragment(out, rt_embed.read("node/node-http-objs.zig"));
        try emitFragment(out, rt_embed.read("node/node-http-objs-pool.zig"));
        try emitFragment(out, rt_embed.read("node/node-http-agent.zig"));
        try emitFragment(out, rt_embed.read("node/node-http-agent-dispatch.zig"));
    } else try out.writeAll(
        "const HttpServer = opaque {}; const HttpIncoming = opaque {}; const HttpServerRes = opaque {}; const HttpClientReq = opaque {}; " ++
            "const NodeHttpServer = struct {}; const HttpServerRuntime = struct {}; const NodeHttpClient = struct {}; const HttpClientRuntime = struct {}; const NodeHttpAgent = struct { fn isHttpClassInstance(_: []const u8, _: V) bool { return false; } fn cleanup() void {} };\n",
    );
    if (f.http_node or f.mod_builtin) try emitFragment(out, rt_embed.read("node/node-https-mod.zig")) else try emitFragment(out, "const NodeHttpsMod = struct {}; ");
    if (f.mod_builtin) {
        try emitFragment(out, rt_embed.read("node/node-module-extra.zig"));
        try emitFragment(out, rt_embed.read("node/node-module-extra-ts.zig"));
        try emitFragment(out, rt_embed.read("node/node-sourcemap.zig"));
        try emitFragment(out, rt_embed.read("node/node-module-hooks.zig"));
        try emitFragment(out, rt_embed.read("node/node-module-hooks-load.zig"));
    } else try out.writeAll("const NodeModuleExtra = struct {}; const NodeSourceMap = struct {}; const NodeModuleHooks = struct { fn cleanup() void {} }; ");
    if (f.zlib) {
        try emitFragment(out, rt_embed.read("node/node-zlib.zig"));
        try emitFragment(out, rt_embed.read("node/node-zlib-extra.zig"));
    } else try out.writeAll("const NodeZlib = struct {}; const NodeZlibExtra = struct {}; ");
    if (f.brotli) {
        try emitFragment(out, rt_embed.read("node/node-zlib-brotli.zig"));
    } else try out.writeAll("const NodeZlibBrotli = struct { fn cleanup() void {} }; ");
    if (f.sqlite) {
        try emitFragment(out, rt_embed.read("node/node-sqlite.zig"));
        try emitFragment(out, rt_embed.read("node/node-sqlite-stmt.zig"));
        try emitFragment(out, rt_embed.read("node/node-sqlite-extra.zig"));
        try emitFragment(out, rt_embed.read("node/node-sqlite-extra-ops.zig"));
        try emitFragment(out, rt_embed.read("node/node-sqlite-backup.zig"));
    } else try out.writeAll("const NodeSqlite = struct { fn cleanup() void {} }; const NodeSqliteExtra = struct {}; ");
    if (f.zlib and f.streams) try emitFragment(out, rt_embed.read("web/web-compression.zig")) else try emitFragment(out, "const WebCompression = struct {}; ");
    if (f.child_proc) {
        try emitFragment(out, rt_embed.read("node/node-child-process.zig"));
        try emitFragment(out, rt_embed.read("node/node-child-process-api.zig"));
        try emitFragment(out, rt_embed.read("node/node-cp-spawn-extra.zig"));
        try emitFragment(out, rt_embed.read("node/node-cp-spawn-io.zig"));
        try emitFragment(out, rt_embed.read("node/node-cp-async.zig"));
    } else try out.writeAll("const ChildProcessObj = opaque {}; const ChildStreamObj = opaque {}; const NodeChildProcess = struct {}; const ChildProcessRuntime = struct {}; const NodeCpAsync = struct {}; ");
    if (f.cp_ipc) {
        try emitFragment(out, rt_embed.read("node/node-cp-ipc.zig"));
        try emitFragment(out, rt_embed.read("node/node-cp-ipc-ops.zig"));
        try emitFragment(out, rt_embed.read("node/node-cp-handle.zig"));
        try emitFragment(out, rt_embed.read("node/node-cp-handle-adopt.zig"));
    } else try out.writeAll("const NodeCpIpc = struct { fn ensureChildIpc() void {} fn processHasChannel() bool { return false; } fn pump() bool { return false; } fn hasPending() bool { return false; } fn cleanup() void {} }; ");
    if (f.net) {
        try emitFragment(out, rt_embed.read("node/node-net.zig"));
        try emitFragment(out, rt_embed.read("node/node-net-blocklist.zig"));
        try emitFragment(out, rt_embed.read("node/node-net-socket.zig"));
        try emitFragment(out, rt_embed.read("node/node-dgram.zig"));
        try emitFragment(out, rt_embed.read("node/node-dgram-api.zig"));
        try emitFragment(out, rt_embed.read("node/node-dns.zig"));
        try emitFragment(out, rt_embed.read("node/node-net-extra.zig"));
        try emitFragment(out, rt_embed.read("node/node-dns-extra.zig"));
        try emitFragment(out, rt_embed.read("node/dns-wire.zig"));
        try emitFragment(out, rt_embed.read("node/dns-wire-sys.zig"));
        try emitFragment(out, rt_embed.read("node/node-dns-records.zig"));
    } else try out.writeAll(
        "const NetServerObj = opaque {}; const NetSocketObj = opaque {}; const DgramSocketObj = opaque {}; " ++
            "const NetSocketAddrObj = opaque {}; const NetBlockListObj = opaque {}; " ++
            "const NodeNet = struct {}; const NetRuntime = struct {}; const NetUnix = struct {}; fn netWakeLoop() void {} fn wakeLoopbackAddr(_: std.Io.net.IpAddress) std.Io.net.IpAddress { unreachable; } const NodeDgram = struct {}; " ++
            "const DgramRuntime = struct {}; const NodeDns = struct {}; const DnsRuntime = struct {}; const NodeDnsExtra = struct {}; const DnsWire = struct {}; const DnsRecordRuntime = struct {}; const NodeDnsRecords = struct {}; ",
    );
    if (f.net or f.mc) {
        try emitFragment(out, rt_embed.read("node/node-net-wt-39.zig"));
        try emitFragment(out, rt_embed.read("node/node-net-wt-39-args.zig"));
    } else try emitFragment(out, "const NodeNetWt39 = struct { fn isMarkedAsUncloneable(_: V) bool { return false; } fn cleanup() void {} }; ");
    if (f.streams) {
        try emitFragment(out, rt_embed.read("web/stream-backpressure.zig"));
        try emitFragment(out, rt_embed.read("web/stream-backpressure-web.zig"));
        try emitFragment(out, rt_embed.read("node/node-stream.zig"));
        try emitFragment(out, rt_embed.read("node/node-stream-obj.zig"));
        try emitFragment(out, rt_embed.read("node/node-stream-ops.zig"));
        try emitFragment(out, rt_embed.read("node/node-stream-pipeline.zig"));
        try emitFragment(out, rt_embed.read("node/node-stream-io.zig"));
        try emitFragment(out, rt_embed.read("node/node-stream-io-pipe.zig"));
        try emitFragment(out, rt_embed.read("node/node-readline.zig"));
        try emitFragment(out, rt_embed.read("node/node-readline-obj.zig"));
        try emitFragment(out, rt_embed.read("node/node-stream-extra.zig"));
        try emitFragment(out, rt_embed.read("node/node-stream-pair-rl.zig"));
        try emitFragment(out, rt_embed.read("web/web-streams.zig"));
        try emitFragment(out, rt_embed.read("web/web-stream-obj.zig"));
        try emitFragment(out, rt_embed.read("web/web-streams-reader.zig"));
        try emitFragment(out, rt_embed.read("web/web-streams-writer.zig"));
        try emitFragment(out, rt_embed.read("web/web-streams-ops.zig"));
        try emitFragment(out, rt_embed.read("web/stream-web-interop.zig"));
        try emitFragment(out, rt_embed.read("web/stream-from-web.zig"));
    } else try out.writeAll(
        "const NodeStreamObj = struct { const Role = enum { readable, writable, duplex, transform, passthrough }; }; " ++
            "const ReadlineObj = opaque {}; " ++
            "const WebStreamObj = struct { const Kind = enum { readable, writable, transform, compression, decompression }; }; " ++
            "const NodeStream = struct {}; const NodeStreamOps = struct {}; const StreamBp = struct {}; const StreamPipeline = struct {}; const StreamRuntime = struct {}; " ++
            "const NodeStreamIo = struct {}; const NodeReadline = struct {}; const ReadlineRuntime = struct {}; " ++
            "const NodeStreamExtra = struct {}; const NodeReadlineExtra = struct {}; " ++
            "const WebStreams = struct {}; const WebStreamOps = struct {}; const WebStreamRuntime = struct {}; const StreamWebInterop = struct {}; ",
    );
    try emitExtraModules(out, f);
}

fn emitExtraModules(out: *std.Io.Writer, f: Features) WriteError!void {
    if (f.streams or f.events) try emitFragment(out, rt_embed.read("web/web-extras.zig")) else try emitFragment(out, "const WebExtras = struct {}; ");
    if (f.http_node or f.util_web or f.als_diag or f.perf_extra) {
        try emitFragment(out, rt_embed.read("node/node-extra-35.zig"));
        try emitFragment(out, rt_embed.read("node/node-perf-observer.zig"));
    } else try emitFragment(out, "const HttpValidation = struct {}; const UtilAborted = struct {}; const TracingChannelOps = struct {}; const PerfObserverOps = struct { fn notify(_: V) void {} fn cleanup() void {} }; ");
    if (f.als_diag) {
        try emitFragment(out, rt_embed.read("node/node-consumers-diag-als.zig"));
        try emitFragment(out, rt_embed.read("node/node-als-hooks.zig"));
        try emitFragment(out, rt_embed.read("node/node-async-hooks.zig"));
        try emitFragment(out, rt_embed.read("node/node-async-resource.zig"));
    } else try out.writeAll(
        "const DiagChannelObj = opaque {}; const AsyncLocalObj = opaque {}; const AsyncCtxSnapshot = opaque {}; " ++
            "const NodeStreamConsumers = struct {}; const NodeDiagChannel = struct {}; const DiagChannelRuntime = struct {}; " ++
            "const NodeAsyncHooks = struct {}; const AsyncLocalRuntime = struct {}; " ++
            "const AsyncHooksRuntime = struct { fn cleanup() void {} }; const AsyncResourceOps = struct {}; ",
    );
    if (f.util_web) {
        try emitFragment(out, rt_embed.read("node/node-util-assert.zig"));
        try emitFragment(out, rt_embed.read("node/node-util-assert-ops.zig"));
        try emitFragment(out, rt_embed.read("node/node-assert-extra.zig"));
        try emitFragment(out, rt_embed.read("node/node-util-parseargs.zig"));
        try emitFragment(out, rt_embed.read("node/node-util-parseargs-run.zig"));
        try emitFragment(out, rt_embed.read("web/web-globals.zig"));
        try emitFragment(out, rt_embed.read("web/web-querystring.zig"));
        try emitFragment(out, rt_embed.read("builtins/console-extra.zig"));
        try emitFragment(out, rt_embed.read("node/node-tty-console-puny.zig"));
        try emitFragment(out, rt_embed.read("node/node-tty-punycode.zig"));
        try emitFragment(out, rt_embed.read("node/node-tty-streams.zig"));
        try emitFragment(out, rt_embed.read("node/node-tty-streams-ops.zig"));
        try emitFragment(out, rt_embed.read("node/node-util-extra.zig"));
        try emitFragment(out, rt_embed.read("node/node-util-more.zig"));
        try emitFragment(out, rt_embed.read("node/node-util-mime.zig"));
        try emitFragment(out, rt_embed.read("node/node-util-39.zig"));
    } else try out.writeAll(
        "const ConsoleObj = opaque {}; const MimeTypeObj = opaque {}; const MimeParamsObj = opaque {}; " ++
            "const NodeUtil = struct {}; const NodeUtilExtra = struct {}; const NodeUtilTypesExtra = struct {}; const NodeUtilMore = struct {}; const NodeUtil39 = struct {}; const NodeAssert = struct {}; const NodeAssertExtra = struct {}; const NodeParseArgs = struct {}; " ++
            "const NodeQuerystring = struct {}; const WebGlobals = struct {}; const ConsoleExtra = struct { const group_depth: usize = 0; fn cleanup() void {} }; const NodeTty = struct {}; const NodeTtyStreams = struct { fn cleanup() void {} }; const NodeConsole = struct {}; const NodePunycode = struct {}; ",
    );
    if (f.constants) {
        try emitFragment(out, rt_embed.read("node/node-constants.zig"));
        try emitFragment(out, rt_embed.read("node/node-dom-exception.zig"));
    } else try emitFragment(out, "const NodeConstants = struct {}; const DomExceptionBuiltin = struct {}; ");
    if (f.mc or f.util_web) {
        try emitFragment(out, rt_embed.read("node/node-worker-wire.zig"));
        try emitFragment(out, rt_embed.read("node/node-worker-wire-dec.zig"));
    } else try emitFragment(out, "const NodeWorkerWire = struct {}; ");
    if (f.mc) {
        try emitFragment(out, rt_embed.read("web/message-channel.zig"));
        try emitFragment(out, rt_embed.read("web/worker-port-bridge.zig"));
        try emitFragment(out, rt_embed.read("node/node-worker.zig"));
        try emitFragment(out, rt_embed.read("node/node-worker-runtime.zig"));
        try emitFragment(out, rt_embed.read("web/broadcast-channel.zig"));
    } else try out.writeAll(
        "const MessageChannelObj = opaque {}; const MessagePortObj = opaque {}; const BroadcastChannelObj = opaque {}; " ++
            "const MessageChannelBuiltin = struct {}; const MessageChannelRuntime = struct {}; const WorkerPortBridge = struct {}; " ++
            "const WorkerBuiltin = struct { fn initWorkerSide() void {} fn isMainThread() bool { return true; } fn onUncaughtError(_: V) void {} fn poll() bool { return false; } fn hasActive() bool { return false; } fn cleanup() void {} fn isWorker(_: V) bool { return false; } }; " ++
            "const BroadcastRuntime = struct {}; const BroadcastChannelBuiltin = struct {}; ",
    );
    if (f.process_binding) {
        try emitFragment(out, rt_embed.read("node/node-process-binding.zig"));
        try emitFragment(out, rt_embed.read("node/node-process-binding-wraps.zig"));
    } else try emitFragment(out, "const NodeProcessBinding = struct { fn cleanup() void {} }; ");
    if (f.napi) {
        try emitFragment(out, rt_embed.read("node/node-napi.zig"));
        try emitFragment(out, rt_embed.read("node/node-napi-exports.zig"));
    } else try emitFragment(out, "const NodeNapi = struct { fn cleanup() void {} }; ");
    if (f.tls) {
        try emitFragment(out, rt_embed.read("node/node-tls.zig"));
        try emitFragment(out, rt_embed.read("node/node-tls-runtime.zig"));
    } else try emitFragment(out, "const TlsStream = opaque {}; const TlsSocketObj = opaque {}; const NodeTls = struct {}; const TlsRuntime = struct {}; ");
    if (f.tls and f.mbedtls) {
        try emitFragment(out, rt_embed.read("node/node-tls-server.zig"));
        try emitFragment(out, rt_embed.read("node/node-tls-server-api.zig"));
    } else try emitFragment(out, "const NodeTlsServer = struct { fn pump() bool { return false; } fn hasPending() bool { return false; } fn cleanup() void {} }; ");

    if (f.http_node and f.tls and f.mbedtls) try emitFragment(out, rt_embed.read("node/node-https-server.zig")) else try emitFragment(out, "const NodeHttpsServer = struct { fn pump() bool { return false; } fn hasPending() bool { return false; } fn cleanup() void {} }; ");

    if (f.http2) {
        try emitFragment(out, rt_embed.read("node/node-http2-constants.zig"));

        try emitFragment(out, rt_embed.read("node/node-http2-io.zig"));

        try emitFragment(out, rt_embed.read("node/node-http2-io-cbs.zig"));

        try emitFragment(out, rt_embed.read("node/node-http2.zig"));

        try emitFragment(out, rt_embed.read("node/node-http2-helpers.zig"));

        try emitFragment(out, rt_embed.read("node/node-http2-loop.zig"));
    } else try out.writeAll("const NodeHttp2Constants = struct {}; const NodeHttp2 = struct { fn pump() bool { return false; } fn hasPending() bool { return false; } fn cleanup() void {} }; ");

    if (f.ws) {
        try emitFragment(out, rt_embed.read("web/web-socket.zig"));

        try emitFragment(out, rt_embed.read("web/web-socket-runtime.zig"));
    } else try emitFragment(out, "const WebSocketObj = opaque {}; const WebSocketBuiltin = struct {}; const WebSocketRuntime = struct {}; ");

    if (f.test_rt) {
        try emitFragment(out, rt_embed.read("node/node-test.zig"));

        try emitFragment(out, rt_embed.read("node/node-test-api.zig"));

        try emitFragment(out, rt_embed.read("node/node-test-mock.zig"));

        try emitFragment(out, rt_embed.read("node/node-test-pro.zig"));

        try emitFragment(out, rt_embed.read("node/node-test-pro-reporter.zig"));
    } else try out.writeAll("const TestCtxObj = opaque {}; const TestMockObj = opaque {}; const NodeTest = struct {}; const TestRuntime = struct {}; const NodeTestMock = struct {}; const NodeTestPro = struct {};\n");
}
