// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const report_memory = _zls.report_memory;
const feat = _zls.feat;
const entry = _zls.entry;
const AsyncHooksRuntime = _zls.AsyncHooksRuntime;
const CallStack = _zls.CallStack;
const CallableObj = _zls.CallableObj;
const CallableProps = _zls.CallableProps;
const Collection = _zls.Collection;
const CollectionPool = _zls.CollectionPool;
const ConsoleExtra = _zls.ConsoleExtra;
const CycleGc = _zls.CycleGc;
const EventLoop = _zls.EventLoop;
const Flow = _zls.Flow;
const FsFdTable = _zls.FsFdTable;
const JsonBuiltin = _zls.JsonBuiltin;
const Microtasks = _zls.Microtasks;
const NodeFs37 = _zls.NodeFs37;
const NodeHttpAgent = _zls.NodeHttpAgent;
const NodeModuleHooks = _zls.NodeModuleHooks;
const NodeNapi = _zls.NodeNapi;
const NodeNetWt39 = _zls.NodeNetWt39;
const NodeProcessBinding = _zls.NodeProcessBinding;
const NodeSqlite = _zls.NodeSqlite;
const NodeTtyStreams = _zls.NodeTtyStreams;
const NodeZlibBrotli = _zls.NodeZlibBrotli;
const ObjectUrlRegistry = _zls.ObjectUrlRegistry;
const Objects = _zls.Objects;
const PerfHist = _zls.PerfHist;
const PerfHooks = _zls.PerfHooks;
const ProcessBuiltin = _zls.ProcessBuiltin;
const ProcessEvents = _zls.ProcessEvents;
const ProcessExtra = _zls.ProcessExtra;
const ProcessExtra39 = _zls.ProcessExtra39;
const ProxyOps = _zls.ProxyOps;
const RegexCache = _zls.RegexCache;
const ScopedArena = _zls.ScopedArena;
const SliceObj = _zls.SliceObj;
const StaticStr = _zls.StaticStr;
const String = _zls.String;
const SymbolRuntime = _zls.SymbolRuntime;
const TestRuntime = _zls.TestRuntime;
const V = _zls.V;
const ValueNanbox = _zls.ValueNanbox;
const WeakRuntime = _zls.WeakRuntime;
const WorkerBuiltin = _zls.WorkerBuiltin;
const dropGlobals = _zls.dropGlobals;
var allocated: usize = 0;
var allocator: std.mem.Allocator = undefined;
var freed: usize = 0;
var global_io: std.Io = undefined;
var live_bytes: usize = 0;
var output: *std.Io.Writer = undefined;
var peak_bytes: usize = 0;
var pending: ?V = null;
var process_exit_code: u8 = 0;
var process_exit_emitted: bool = false;
var process_exiting: bool = false;
// @jex-zls:end

var raw_args: std.process.Args = undefined;
pub var argv: []const [:0]const u8 = &.{};
var argv_ready: bool = false;
var argv_arena: ?std.heap.ArenaAllocator = null;

pub fn ensureArgv() []const [:0]const u8 {
    if (!argv_ready) {
        argv_arena = std.heap.ArenaAllocator.init(allocator);
        argv = raw_args.toSlice(argv_arena.?.allocator()) catch @panic("out of memory");
        argv_ready = true;
    }
    return argv;
}

fn freeArgv() void {
    argv_arena, argv, argv_ready = blk: {
        if (argv_arena) |*a| a.deinit();
        break :blk .{ null, &.{}, false };
    };
}

fn argument(i: usize) V {
    const a = ensureArgv();
    if (i < a.len) {
        return str(a[i]);
    }
    return V.undef;
}

const CycleGcCleanup = struct {
    fn cleanup() void {
        CycleGc.drainAll();
        CycleGc.cleanup();
    }
};

pub fn runCleanup() void {
    dropGlobals();
    inline for (.{
        .{ feat.proc_more, ProcessExtra39 },
        .{ feat.process_binding, NodeProcessBinding },
        .{ feat.napi, NodeNapi },
        .{ feat.async_rt, PerfHist },
        .{ feat.http_node, NodeHttpAgent },
        .{ feat.net or feat.mc, NodeNetWt39 },
        .{ feat.sqlite, NodeSqlite },
        .{ feat.brotli, NodeZlibBrotli },
        .{ feat.events, ProcessEvents },
        .{ feat.binary, ObjectUrlRegistry },
        .{ feat.fs_os, NodeFs37 },
        .{ feat.fs_os, FsFdTable },
        .{ feat.regex, RegexCache },
        .{ feat.proxy, ProxyOps },
        .{ feat.weak, WeakRuntime },
        .{ feat.symbol, SymbolRuntime },
        .{ feat.util_web, ConsoleExtra },
        .{ feat.util_web, NodeTtyStreams },
        .{ feat.als_diag, AsyncHooksRuntime },
        .{ feat.mod_builtin, NodeModuleHooks },
        .{ @hasDecl(ProcessBuiltin, "cleanup"), ProcessBuiltin },
        .{ true, CallStack },
        .{ true, Objects },
        .{ true, CallableProps },
        .{
            @hasDecl(@This(), "ScopedArena"),
            if (comptime @hasDecl(@This(), "ScopedArena"))
                @This().ScopedArena
            else
                CycleGcCleanup,
        },
        .{ use_arc, CycleGcCleanup },
        .{ true, CollectionPool },
        .{ true, Collection },
        .{ true, SlicePool },
        .{ true, CallablePool },
        .{ @hasDecl(JsonBuiltin, "cleanup"), JsonBuiltin },
        .{ true, String },
    }) |e| {
        if (comptime e[0]) e[1].cleanup();
    }
}

pub fn main(init: std.process.Init.Minimal) !void {
    allocator, raw_args = .{ std.heap.smp_allocator, init.args };

    const needs_io = feat.async_rt or feat.http_node or feat.net or feat.fetch or
        feat.http_web or feat.child_proc or feat.cp_ipc or feat.mc or feat.fs_os or
        feat.crypto or feat.crypto_asym or feat.tls or feat.ws or feat.http2 or feat.sqlite;
    var threaded_io: std.Io.Threaded = if (comptime needs_io)
        .init(allocator, .{ .environ = init.environ })
    else
        .init_single_threaded;
    global_io = threaded_io.io();
    if (comptime @hasDecl(ProcessBuiltin, "initMinimal")) ProcessBuiltin.initMinimal(init.environ);
    if (comptime feat.mc) WorkerBuiltin.initWorkerSide();
    if (comptime feat.async_rt) {
        EventLoop.initClock();
        PerfHooks.init();
    }
    if (comptime (feat.net or feat.mc or feat.test_rt or feat.util_web or feat.cp_ipc or feat.proc_more)) {
        _ = ensureArgv();
    }

    var buf: [4096]u8 = undefined;
    var file = std.Io.File.Writer.init(.stdout(), global_io, &buf);
    output = &file.interface;
    if (comptime @hasDecl(@import("root"), "jex_rt_standalone")) {
        const jex_entry = struct {
            extern fn jex_user_entry() callconv(.c) u64;
        };
        const ev: V = .{ .bits = jex_entry.jex_user_entry() };
        ev.drop();
    } else {
        entry().drop();
    }
    if (comptime feat.async_rt)
        if (!process_exiting and pending == null) EventLoop.run() else {
            EventLoop.cleanup();
            Microtasks.cleanup();
        };
    if (comptime feat.proc_more)
        if (!process_exiting and pending != null) {
            const err = Flow.caught();
            if (ProcessExtra39.tryHandleUncaught(err)) {
                err.drop();
                if (comptime feat.async_rt)
                    if (!process_exiting and pending == null) EventLoop.run();
            } else if (pending == null) pending = err else err.drop();
        };
    if (comptime feat.events)
        if (pending == null and !process_exit_emitted) ProcessEvents.emitExit(blk: {
            process_exit_emitted = true;
            if (process_exiting) {
                break :blk process_exit_code;
            }
            break :blk ProcessExtra.exit_code orelse 0;
        });

    const failed = !process_exiting and pending != null;
    if (failed)
        if (comptime feat.mc) {
            if (WorkerBuiltin.isMainThread()) {
                Flow.report(Flow.caught());
            } else {
                Flow.caught().drop();
            }
        } else {
            Flow.report(Flow.caught());
        }
    else if (pending != null) Flow.caught().drop();
    if (comptime report_memory) runCleanup();
    const test_fail = if (comptime feat.test_rt) TestRuntime.hasFailure() else false;
    const exit_fail = failed or (!process_exiting and test_fail);
    output.flush() catch {};

    if (comptime !report_memory) {
        const code: u8 = if (process_exiting)
            process_exit_code
        else if (exit_fail)
            1
        else
            ProcessExtra.exit_code orelse 0;
        std.process.exit(code);
    }
    freeArgv();
    if (comptime needs_io) threaded_io.deinit();
    const mode = if (use_arc) "arc" else "no-arc";
    std.debug.print(
        "JEX_MEMORY mode={s} allocated={d} freed={d} live_bytes={d} peak_bytes={d}\n",
        .{ mode, allocated, freed, live_bytes, peak_bytes },
    );
    if (Collection.created > 0) {
        std.debug.print(
            "JEX_COLLECTIONS created={d} destroyed={d} peak_live={d}\n",
            .{ Collection.created, Collection.destroyed, Collection.peak },
        );
    }
    if (allocated != freed or live_bytes != 0 or Collection.created != Collection.destroyed) {
        std.process.exit(3);
    }
    if (process_exiting) {
        if (process_exit_code != 0) {
            std.process.exit(process_exit_code);
        }
        return;
    }
    if (exit_fail) std.process.exit(1);
    if (ProcessExtra.exit_code) |code| {
        if (code != 0) {
            std.process.exit(code);
        }
    }
}

pub fn fail(msg: []const u8) noreturn {
    std.debug.print("Jex 0.2 unsupported: {s}\n", .{msg});
    std.process.exit(2);
}

pub fn num(n: f64) V {
    return V.makeNum(n);
}

pub fn boolean(b: bool) V {
    return V.makeBool(b);
}

pub fn str(s: []const u8) V {
    if (String.immShort(s)) |v| return v;

    if (ValueNanbox.internStatic(s)) |ss| {
        return V.mk(V.TAG_STATIC_STR, @intFromPtr(ss));
    }

    return String.copy(s);
}

pub inline fn strLit(comptime s: []const u8) V {
    if (comptime s.len == 0) return V.empty_str;
    if (comptime s.len == 1) return V.mk(V.TAG_CHAR1_STR, s[0]);
    if (comptime s.len == 2 and s[0] < 128 and s[1] < 128) {
        return V.mk(V.TAG_CHAR2_STR, (@as(u64, s[0]) << 7) | s[1]);
    }
    const ab: usize = @as(usize, 1) << (@bitSizeOf(usize) - 1);
    const is_ascii = comptime blk: {
        @setEvalBranchQuota(@max(10_000_000, s.len * 4 + 64));
        for (s) |b| if (b >= 0x80) break :blk false;
        break :blk true;
    };
    const H = struct {
        const ascii_flag: usize = if (is_ascii) ab else 0;
        const ss: StaticStr = .{ .ptr = s.ptr, .len = s.len | ascii_flag };
    };

    return V.mk(V.TAG_STATIC_STR, @intFromPtr(&H.ss));
}

pub const SlicePool = struct {
    const P = ValueNanbox.RtSlabPool(SliceObj, 512);

    inline fn alloc(v: SliceObj) *SliceObj {
        return P.alloc(allocator, v);
    }

    inline fn recycle(o: *SliceObj) void {
        P.recycle(allocator, o);
    }

    fn cleanup() void {
        P.cleanup(allocator);
    }
};
pub const CallablePool = struct {
    const P = ValueNanbox.RtSlabPool(CallableObj, 256);

    inline fn alloc(v: CallableObj) *CallableObj {
        return P.alloc(allocator, v);
    }

    inline fn recycle(o: *CallableObj) void {
        P.recycle(allocator, o);
    }

    fn cleanup() void {
        P.cleanup(allocator);
    }
};
