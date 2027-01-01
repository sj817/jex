// Native node:https client entrypoints and node:module built-in registry queries.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const Builtins = _zls.Builtins;
const Collection = _zls.Collection;
const NodeHttpClient = _zls.NodeHttpClient;
const V = _zls.V;
const boolean = _zls.boolean;
const str = _zls.str;
// @jex-zls:end

pub const NodeHttpsMod = struct {
    const builtin_names = [_][]const u8{
        "assert",
        "assert/strict",
        "async_hooks",
        "buffer",
        "child_process",
        "cluster",
        "console",
        "constants",
        "crypto",
        "dgram",
        "diagnostics_channel",
        "dns",
        "dns/promises",
        "domain",
        "events",
        "fs",
        "fs/promises",
        "http",
        "http2",
        "https",
        "inspector",
        "module",
        "net",
        "node:sqlite",
        "node:test",
        "os",
        "path",
        "path/posix",
        "path/win32",
        "perf_hooks",
        "process",
        "punycode",
        "querystring",
        "readline",
        "readline/promises",
        "repl",
        "stream",
        "stream/consumers",
        "stream/promises",
        "stream/web",
        "string_decoder",
        "timers",
        "timers/promises",
        "tls",
        "trace_events",
        "tty",
        "url",
        "util",
        "util/types",
        "v8",
        "vm",
        "wasi",
        "worker_threads",
        "zlib",
    };

    fn httpsRequest(args: []const V, auto_end: bool) V {
        return NodeHttpClient.requestWithProto(args, auto_end, "https:");
    }

    fn isBuiltinName(raw: []const u8) bool {
        if (std.mem.eql(u8, raw, "node:test") or
            std.mem.eql(u8, raw, "node:test/reporters") or
            std.mem.eql(u8, raw, "node:sqlite"))
        {
            return true;
        }
        if (std.mem.eql(u8, raw, "test") or
            std.mem.eql(u8, raw, "test/reporters") or
            std.mem.eql(u8, raw, "sqlite"))
        {
            return false;
        }
        const name = if (std.mem.startsWith(u8, raw, "node:")) raw[5..] else raw;
        if (name.len == 0) return false;
        for (builtin_names) |item| {
            if (std.mem.eql(u8, name, item)) return true;
        }

        return false;
    }

    fn builtinModules(args: []const V) V {
        defer Builtins.release(args);
        var items: [builtin_names.len]V = undefined;
        for (builtin_names, 0..) |name, i| items[i] = str(name);
        return Collection.make(true, &items);
    }

    fn isBuiltin(args: []const V) V {
        defer Builtins.release(args);
        const arg0 = Builtins.arg(args, 0);
        return boolean(arg0.isStr() and isBuiltinName(arg0.asStr().bytes));
    }
};
