// Embedded runtime networking, stream, worker, TLS, HTTP/2, and test module tables.
const rt_embed = @import("rt_embed");
const std = @import("std");
const rt = @import("codegen-rt.zig");
const rt_stubs = @import("codegen-rt-stubs.zig");
const Features = rt.Features;
const WriteError = std.Io.Writer.Error;

const emitFragment = rt.emitFragment;

pub fn emitNetStreamModules(out: *std.Io.Writer, f: Features) WriteError!void {
    if (f.events) {
        try emitFragment(out, rt_embed.read("node/node-events.zig"));
        try emitFragment(out, rt_embed.read("node/node-events-emit.zig"));
        try emitFragment(out, rt_embed.read("node/node-events-web.zig"));
        try emitFragment(out, rt_embed.read("node/node-events-self.zig"));
        try emitFragment(out, rt_embed.read("web/abort-signal.zig"));
        try emitFragment(out, rt_embed.read("node/node-events-extra.zig"));
        try emitFragment(out, rt_embed.read("node/node-events-extra-on.zig"));
        try emitFragment(out, rt_embed.read("builtins/process-events.zig"));
    } else {
        try out.writeAll(rt_stubs.events_stub);
    }

    if (f.http_web) {
        try emitFragment(out, rt_embed.read("web/http-headers.zig"));
        try emitFragment(out, rt_embed.read("web/form-data.zig"));
        try emitFragment(out, rt_embed.read("web/form-data-codec.zig"));
        try emitFragment(out, rt_embed.read("web/http-fetch.zig"));
        try emitFragment(out, rt_embed.read("web/http-fetch-job.zig"));
        try emitFragment(out, rt_embed.read("web/http-request.zig"));
        try emitFragment(out, rt_embed.read("web/http-response.zig"));
    } else {
        try out.writeAll(rt_stubs.http_web_stub);
    }

    if (f.http_node) {
        try emitFragment(out, rt_embed.read("node/node-http-sys.zig"));
        try emitFragment(out, rt_embed.read("node/node-http-io.zig"));
        try emitFragment(out, rt_embed.read("node/node-http-io-proto.zig"));
        try emitFragment(out, rt_embed.read("node/node-http-server.zig"));
        try emitFragment(out, rt_embed.read("node/node-http-server-rt.zig"));
        try emitFragment(out, rt_embed.read("node/node-http-server-api.zig"));
        try emitFragment(out, rt_embed.read("node/node-http-server-ws.zig"));
        try emitFragment(out, rt_embed.read("node/node-http-pool.zig"));
        try emitFragment(out, rt_embed.read("node/node-http-client.zig"));
        try emitFragment(out, rt_embed.read("node/node-http-client-api.zig"));
        try emitFragment(out, rt_embed.read("node/node-http-client-api-req.zig"));
        try emitFragment(out, rt_embed.read("node/node-http-wire-client.zig"));
        try emitFragment(out, rt_embed.read("node/node-http-wire-client-res.zig"));
        try emitFragment(out, rt_embed.read("node/node-http-objs.zig"));
        try emitFragment(out, rt_embed.read("node/node-http-objs-pool.zig"));
        try emitFragment(out, rt_embed.read("node/node-http-agent.zig"));
        try emitFragment(out, rt_embed.read("node/node-http-agent-ops.zig"));
        try emitFragment(out, rt_embed.read("node/node-http-agent-dispatch.zig"));
    } else {
        try out.writeAll(rt_stubs.http_node_stub);
    }
    if (f.http_node or f.mod_builtin) {
        try emitFragment(out, rt_embed.read("node/node-https-mod.zig"));
    } else {
        try emitFragment(out, "const NodeHttpsMod = struct {}; ");
    }
    if (f.mod_builtin) {
        try emitFragment(out, rt_embed.read("node/node-module-extra.zig"));
        try emitFragment(out, rt_embed.read("node/node-module-extra-ts.zig"));
        try emitFragment(out, rt_embed.read("node/node-sourcemap.zig"));
        try emitFragment(out, rt_embed.read("node/node-module-hooks.zig"));
        try emitFragment(out, rt_embed.read("node/node-module-hooks-load.zig"));
        try emitFragment(out, rt_embed.read("node/node-module-hooks-req.zig"));
    } else {
        try out.writeAll(rt_stubs.mod_builtin_stub);
    }
    if (f.zlib) {
        try emitFragment(out, rt_embed.read("node/node-zlib.zig"));
        try emitFragment(out, rt_embed.read("node/node-zlib-extra.zig"));
    } else try out.writeAll("const NodeZlib = struct {}; const NodeZlibExtra = struct {}; ");
    if (f.brotli) {
        try emitFragment(out, rt_embed.read("node/node-zlib-brotli.zig"));
    } else try out.writeAll("const NodeZlibBrotli = struct { fn cleanup() void {} }; ");
    if (f.sqlite) {
        try emitFragment(out, rt_embed.read("node/node-sqlite.zig"));
        try emitFragment(out, rt_embed.read("node/node-sqlite-db.zig"));
        try emitFragment(out, rt_embed.read("node/node-sqlite-stmt.zig"));
        try emitFragment(out, rt_embed.read("node/node-sqlite-extra.zig"));
        try emitFragment(out, rt_embed.read("node/node-sqlite-extra-ops.zig"));
        try emitFragment(out, rt_embed.read("node/node-sqlite-backup.zig"));
    } else {
        try out.writeAll("const NodeSqlite = struct { fn cleanup() void {} }; ");
        try out.writeAll("const NodeSqliteExtra = struct {}; ");
    }
    if (f.zlib and f.streams) {
        try emitFragment(out, rt_embed.read("web/web-compression.zig"));
    } else {
        try emitFragment(out, "const WebCompression = struct {}; ");
    }
    if (f.child_proc) {
        try emitFragment(out, rt_embed.read("node/node-child-process.zig"));
        try emitFragment(out, rt_embed.read("node/node-child-process-api.zig"));
        try emitFragment(out, rt_embed.read("node/node-child-process-api-ops.zig"));
        try emitFragment(out, rt_embed.read("node/node-cp-spawn-extra.zig"));
        try emitFragment(out, rt_embed.read("node/node-cp-spawn-posix.zig"));
        try emitFragment(out, rt_embed.read("node/node-cp-spawn-io.zig"));
        try emitFragment(out, rt_embed.read("node/node-cp-async.zig"));
    } else {
        try out.writeAll(rt_stubs.child_proc_stub);
    }
    if (f.cp_ipc) {
        try emitFragment(out, rt_embed.read("node/node-cp-ipc.zig"));
        try emitFragment(out, rt_embed.read("node/node-cp-ipc-ops.zig"));
        try emitFragment(out, rt_embed.read("node/node-cp-ipc-ops-pump.zig"));
        try emitFragment(out, rt_embed.read("node/node-cp-handle.zig"));
        try emitFragment(out, rt_embed.read("node/node-cp-handle-prep.zig"));
        try emitFragment(out, rt_embed.read("node/node-cp-handle-adopt.zig"));
    } else {
        try out.writeAll(rt_stubs.cp_ipc_stub);
    }
    if (f.net) {
        try emitFragment(out, rt_embed.read("node/node-net.zig"));
        try emitFragment(out, rt_embed.read("node/node-net-blocklist.zig"));
        try emitFragment(out, rt_embed.read("node/node-net-socket.zig"));
        try emitFragment(out, rt_embed.read("node/node-dgram.zig"));
        try emitFragment(out, rt_embed.read("node/node-dgram-api.zig"));
        try emitFragment(out, rt_embed.read("node/node-dgram-api-opts.zig"));
        try emitFragment(out, rt_embed.read("node/node-dns.zig"));
        try emitFragment(out, rt_embed.read("node/node-dns-api.zig"));
        try emitFragment(out, rt_embed.read("node/node-net-extra.zig"));
        try emitFragment(out, rt_embed.read("node/node-dns-extra.zig"));
        try emitFragment(out, rt_embed.read("node/dns-wire.zig"));
        try emitFragment(out, rt_embed.read("node/dns-wire-parse.zig"));
        try emitFragment(out, rt_embed.read("node/dns-wire-sys.zig"));
        try emitFragment(out, rt_embed.read("node/node-dns-records.zig"));
        try emitFragment(out, rt_embed.read("node/node-dns-records-api.zig"));
    } else {
        try out.writeAll(rt_stubs.net_stub);
    }
    if (f.net or f.mc) {
        try emitFragment(out, rt_embed.read("node/node-net-wt-39.zig"));
        try emitFragment(out, rt_embed.read("node/node-net-wt-39-args.zig"));
    } else {
        try emitFragment(out, "const NodeNetWt39 = struct { ");
        try emitFragment(out, "fn isMarkedAsUncloneable(_: V) bool { return false; } ");
        try emitFragment(out, "fn cleanup() void {} }; ");
    }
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
        try emitFragment(out, rt_embed.read("web/web-streams-readable.zig"));
        try emitFragment(out, rt_embed.read("web/web-stream-obj.zig"));
        try emitFragment(out, rt_embed.read("web/web-streams-reader.zig"));
        try emitFragment(out, rt_embed.read("web/web-streams-writer.zig"));
        try emitFragment(out, rt_embed.read("web/web-streams-ops.zig"));
        try emitFragment(out, rt_embed.read("web/stream-web-interop.zig"));
        try emitFragment(out, rt_embed.read("web/stream-from-web.zig"));
    } else {
        try out.writeAll(rt_stubs.streams_stub);
    }
    try emitExtraModules(out, f);
}

fn emitExtraModules(out: *std.Io.Writer, f: Features) WriteError!void {
    if (f.streams or f.events) {
        try emitFragment(out, rt_embed.read("web/web-extras.zig"));
    } else {
        try emitFragment(out, "const WebExtras = struct {}; ");
    }
    if (f.http_node or f.util_web or f.als_diag or f.perf_extra) {
        try emitFragment(out, rt_embed.read("node/node-extra-35.zig"));
        try emitFragment(out, rt_embed.read("node/node-perf-observer.zig"));
    } else {
        try emitFragment(out, rt_stubs.extra35_stub);
    }
    if (f.als_diag) {
        try emitFragment(out, rt_embed.read("node/node-consumers-diag-als.zig"));
        try emitFragment(out, rt_embed.read("node/node-als-hooks.zig"));
        try emitFragment(out, rt_embed.read("node/node-async-hooks.zig"));
        try emitFragment(out, rt_embed.read("node/node-async-resource.zig"));
    } else {
        try out.writeAll(rt_stubs.als_diag_stub);
    }
    if (f.util_web) {
        try emitFragment(out, rt_embed.read("node/node-util-assert.zig"));
        try emitFragment(out, rt_embed.read("node/node-util-assert-ops.zig"));
        try emitFragment(out, rt_embed.read("node/node-util-ops.zig"));
        try emitFragment(out, rt_embed.read("node/node-assert-extra.zig"));
        try emitFragment(out, rt_embed.read("node/node-util-parseargs.zig"));
        try emitFragment(out, rt_embed.read("node/node-util-parseargs-run.zig"));
        try emitFragment(out, rt_embed.read("web/web-globals.zig"));
        try emitFragment(out, rt_embed.read("web/web-querystring.zig"));
        try emitFragment(out, rt_embed.read("builtins/console-extra.zig"));
        try emitFragment(out, rt_embed.read("builtins/console-extra-table.zig"));
        try emitFragment(out, rt_embed.read("node/node-tty-console-puny.zig"));
        try emitFragment(out, rt_embed.read("node/node-tty-punycode.zig"));
        try emitFragment(out, rt_embed.read("node/node-tty-streams.zig"));
        try emitFragment(out, rt_embed.read("node/node-tty-streams-ops.zig"));
        try emitFragment(out, rt_embed.read("node/node-util-extra.zig"));
        try emitFragment(out, rt_embed.read("node/node-util-more.zig"));
        try emitFragment(out, rt_embed.read("node/node-util-mime.zig"));
        try emitFragment(out, rt_embed.read("node/node-util-39.zig"));
        try emitFragment(out, rt_embed.read("node/node-util-39-rate.zig"));
    } else {
        try out.writeAll(rt_stubs.util_web_stub);
    }
    if (f.constants) {
        try emitFragment(out, rt_embed.read("node/node-constants.zig"));
        try emitFragment(out, rt_embed.read("node/node-dom-exception.zig"));
    } else try emitFragment(out, "const NodeConstants = struct {}; const DomExceptionBuiltin = struct {}; ");
    if (f.mc or f.util_web) {
        try emitFragment(out, rt_embed.read("node/node-worker-wire.zig"));
        try emitFragment(out, rt_embed.read("node/node-worker-wire-enc.zig"));
        try emitFragment(out, rt_embed.read("node/node-worker-wire-dec.zig"));
    } else try emitFragment(out, "const NodeWorkerWire = struct {}; ");
    if (f.mc) {
        try emitFragment(out, rt_embed.read("web/message-channel.zig"));
        try emitFragment(out, rt_embed.read("web/message-channel-obj.zig"));
        try emitFragment(out, rt_embed.read("web/worker-port-bridge.zig"));
        try emitFragment(out, rt_embed.read("node/node-worker.zig"));
        try emitFragment(out, rt_embed.read("node/node-worker-runtime.zig"));
        try emitFragment(out, rt_embed.read("node/node-worker-poll.zig"));
        try emitFragment(out, rt_embed.read("web/broadcast-channel.zig"));
    } else {
        try out.writeAll(rt_stubs.mc_stub);
    }
    if (f.process_binding) {
        try emitFragment(out, rt_embed.read("node/node-process-binding.zig"));
        try emitFragment(out, rt_embed.read("node/node-process-binding-wraps.zig"));
    } else try emitFragment(out, "const NodeProcessBinding = struct { fn cleanup() void {} }; ");
    if (f.napi) {
        try emitFragment(out, rt_embed.read("node/node-napi-pe.zig"));
        try emitFragment(out, rt_embed.read("node/node-napi.zig"));
        try emitFragment(out, rt_embed.read("node/node-napi-exports.zig"));
        try emitFragment(out, rt_embed.read("node/node-napi-objects.zig"));
        try emitFragment(out, rt_embed.read("node/node-napi-binary.zig"));
        try emitFragment(out, rt_embed.read("node/node-napi-async.zig"));
    } else try emitFragment(out, "const NodeNapi = struct { fn cleanup() void {} }; ");
    if (f.ffi) {
        try emitFragment(out, rt_embed.read("node/node-ffi.zig"));
    } else {
        try emitFragment(out, "const NodeFfi = struct {}; ");
    }
    if (f.tls) {
        try emitFragment(out, rt_embed.read("node/node-tls.zig"));
        try emitFragment(out, rt_embed.read("node/node-tls-runtime.zig"));
    } else {
        try out.writeAll(rt_stubs.tls_stub);
    }
    if (f.tls and f.mbedtls) {
        try emitFragment(out, rt_embed.read("node/node-tls-server.zig"));
        try emitFragment(out, rt_embed.read("node/node-tls-server-api.zig"));
        try emitFragment(out, rt_embed.read("node/node-tls-server-sock.zig"));
    } else {
        try out.writeAll(rt_stubs.tls_server_stub);
    }

    if (f.http_node and f.tls and f.mbedtls) {
        try emitFragment(out, rt_embed.read("node/node-https-server.zig"));
    } else {
        try emitFragment(out, rt_stubs.https_server_stub);
    }

    if (f.http2) {
        try emitFragment(out, rt_embed.read("node/node-http2-constants.zig"));

        try emitFragment(out, rt_embed.read("node/node-http2-io.zig"));
        try emitFragment(out, rt_embed.read("node/node-http2-io-core.zig"));

        try emitFragment(out, rt_embed.read("node/node-http2-io-cbs.zig"));

        try emitFragment(out, rt_embed.read("node/node-http2.zig"));
        try emitFragment(out, rt_embed.read("node/node-http2-stream.zig"));

        try emitFragment(out, rt_embed.read("node/node-http2-helpers.zig"));

        try emitFragment(out, rt_embed.read("node/node-http2-loop.zig"));
    } else {
        try out.writeAll(rt_stubs.http2_stub);
    }

    if (f.ws) {
        try emitFragment(out, rt_embed.read("web/web-socket.zig"));

        try emitFragment(out, rt_embed.read("web/web-socket-runtime.zig"));
    } else {
        try out.writeAll(rt_stubs.ws_stub);
    }

    if (f.test_rt) {
        try emitFragment(out, rt_embed.read("node/node-test.zig"));
        try emitFragment(out, rt_embed.read("node/node-test-tap.zig"));

        try emitFragment(out, rt_embed.read("node/node-test-api.zig"));

        try emitFragment(out, rt_embed.read("node/node-test-mock.zig"));

        try emitFragment(out, rt_embed.read("node/node-test-pro.zig"));
        try emitFragment(out, rt_embed.read("node/node-test-pro-snap.zig"));

        try emitFragment(out, rt_embed.read("node/node-test-pro-reporter.zig"));
    } else {
        try out.writeAll(rt_stubs.test_rt_stub);
    }
}
