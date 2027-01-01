// Native Node.js-compatible process global and stdio helpers.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const feat = _zls.feat;
const BufferBuiltin = _zls.BufferBuiltin;
const Builtins = _zls.Builtins;
const Callable = _zls.Callable;
const Collection = _zls.Collection;
const Flow = _zls.Flow;
const Frame = _zls.Frame;
const Microtasks = _zls.Microtasks;
const NodeFs = _zls.NodeFs;
const NumberBuiltin = _zls.NumberBuiltin;
const Pack = _zls.Pack;
const ProcessEvents = _zls.ProcessEvents;
const ProcessExtra = _zls.ProcessExtra;
const RtHelpers = _zls.RtHelpers;
const String = _zls.String;
const V = _zls.V;
const boolean = _zls.boolean;
const ensureArgv = _zls.ensureArgv;
const fail = _zls.fail;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var global_io: std.Io = undefined;
var live_bytes: usize = 0;
var output: *std.Io.Writer = undefined;
var peak_bytes: usize = 0;
var pending: ?V = null;
var process_exit_code: u8 = 0;
var process_exit_emitted: bool = false;
var process_exiting: bool = false;
// @jex-zls:end
pub const ProcessBuiltin = struct {
    const builtin = @import("builtin");

    const WinProc = if (builtin.os.tag == .windows) struct {
        extern "kernel32" fn GetCurrentProcessId() callconv(.winapi) u32;
    } else struct {};

    var raw_environ: std.process.Environ = .empty;
    var lazy_env_map: ?std.process.Environ.Map = null;
    var env_cache: ?V = null;

    const env_l1_len: usize = 32;
    const EnvL1 = struct {
        key_buf: [31]u8 = [_]u8{0} ** 31,
        key_len: u8 = 0,
        has: bool = false,
        is_miss: bool = false,
        val: []const u8 = "",
    };
    var env_l1: [env_l1_len]EnvL1 = [_]EnvL1{.{}} ** env_l1_len;

    inline fn envSlotIdx(key: []const u8) usize {
        var h: usize = 2166136261 ^ key.len;
        for (key) |b| h = (h ^ b) *% 16777619;
        return h & (env_l1_len - 1);
    }
    var start_ns: i96 = 0;
    var custom_title: ?[]u8 = null;

    fn initMinimal(env: std.process.Environ) void {
        raw_environ = env;
        start_ns = std.Io.Clock.awake.now(global_io).nanoseconds;
    }

    fn envMap() *std.process.Environ.Map {
        if (lazy_env_map == null) {
            lazy_env_map = raw_environ.createMap(allocator) catch @panic("out of memory");
        }

        return &lazy_env_map.?;
    }

    pub fn invalidateEnvCache() void {
        env_l1 = [_]EnvL1{.{}} ** env_l1_len;
        if (env_cache) |v| {
            env_cache = null;
            v.drop();
        }
    }

    fn cleanup() void {
        invalidateEnvCache();
        if (lazy_env_map) |*m| {
            m.deinit();
            lazy_env_map = null;
        }

        if (custom_title) |t| {
            allocator.free(t);
            custom_title = null;
        }
    }

    fn platformName() []const u8 {
        return switch (builtin.os.tag) {
            .windows => "win32",
            .macos => "darwin",
            .linux => "linux",
            .freebsd => "freebsd",
            else => @tagName(builtin.os.tag),
        };
    }

    fn archName() []const u8 {
        return switch (builtin.cpu.arch) {
            .x86_64 => "x64",
            .aarch64 => "arm64",
            .x86 => "ia32",
            .arm => "arm",
            else => @tagName(builtin.cpu.arch),
        };
    }

    fn getPid() V {
        const pid: u64 = if (builtin.os.tag == .windows)
            WinProc.GetCurrentProcessId()
        else
            @intCast(std.c.getpid());
        return num(@floatFromInt(pid));
    }

    fn getArgv() V {
        const args = ensureArgv();
        const total = if (args.len == 0) 2 else args.len + 1;
        const arr = Collection.make(true, &.{});
        arr.asCol().allocItems(total);
        const exe: V = if (args.len > 0) str(args[0]) else str("");
        arr.asCol().items[0] = exe;
        arr.asCol().items[1] = exe.read();
        if (args.len > 1) {
            for (args[1..], 2..) |a, i| arr.asCol().items[i] = str(a);
        }

        return arr;
    }

    fn getEnvObject() V {
        if (env_cache) |cached| return cached.read();
        var pack: Pack = .{};
        defer pack.free();

        var it = envMap().iterator();
        while (it.next()) |pair| {
            const k = String.adopt(allocator.dupe(u8, pair.key_ptr.*) catch @panic("out of memory"));
            const v = String.adopt(allocator.dupe(u8, pair.value_ptr.*) catch @panic("out of memory"));
            pack.add(k);
            pack.add(v);
        }

        const obj = Collection.make(false, pack.values.items);
        env_cache = obj;
        return obj.read();
    }

    fn envGet(args: []const V) V {
        defer Builtins.release(args);

        const raw_k = Builtins.arg(args, 0);
        var buf: [64]u8 = undefined;
        const key = Collection.property(raw_k, &buf);
        if (key.len <= 31) {
            const idx = envSlotIdx(key);
            const slot = &env_l1[idx];
            if (slot.has and
                slot.key_len == key.len and
                std.mem.eql(u8, slot.key_buf[0..slot.key_len], key))
            {
                if (slot.is_miss) return .undef;
                return str(slot.val);
            }

            const found = envMap().get(key);
            var next: EnvL1 = .{
                .key_len = @intCast(key.len),
                .has = true,
                .is_miss = found == null,
                .val = found orelse "",
            };
            @memcpy(next.key_buf[0..key.len], key);
            env_l1[idx] = next;
            if (found) |val| {
                return str(val);
            }

            return .undef;
        }

        const found = envMap().get(key) orelse return .undef;
        return str(found);
    }

    fn envSet(args: []const V) V {
        if (!use_arc) fail("process.env writes require ARC");
        defer Builtins.release(args);

        var kbuf: [64]u8 = undefined;
        var vbuf: [64]u8 = undefined;
        const key = Collection.property(Builtins.arg(args, 0), &kbuf);
        const val = Builtins.asText(Builtins.arg(args, 1), &vbuf);
        envMap().put(key, val) catch @panic("out of memory");
        env_l1 = [_]EnvL1{.{}} ** env_l1_len;
        const out = String.adopt(allocator.dupe(u8, val) catch @panic("out of memory"));
        if (env_cache) |cached| {
            const kv = String.adopt(allocator.dupe(u8, key) catch @panic("out of memory"));
            Collection.setBorrowed(cached, kv, out.read());
        }

        return out;
    }

    fn cwd(args: []const V) V {
        defer Builtins.release(args);

        var buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
        const n = std.process.currentPath(global_io, &buf) catch
            return Flow.throwError("Error", "failed to read current working directory");
        return String.adopt(allocator.dupe(u8, buf[0..n]) catch @panic("out of memory"));
    }

    fn chdir(args: []const V) V {
        defer Builtins.release(args);

        const target = Builtins.arg(args, 0);
        if (!target.isStr()) {
            return Flow.throwError("TypeError", "process.chdir path must be a string");
        }

        std.process.setCurrentPath(global_io, target.asStr().bytes) catch |err| {
            if (comptime feat.fs_os) {
                return NodeFs.throwFsError(err, "chdir", target.asStr().bytes);
            }

            return Flow.throwError("Error", "chdir failed");
        };
        return .undef;
    }

    fn exit(args: []const V) V {
        defer Builtins.release(args);

        const code_arg = Builtins.arg(args, 0);
        const code: u8 =
            if (code_arg.isUndef())
                (ProcessExtra.exit_code orelse 0)
            else
                @truncate(NumberBuiltin.toUint32(NumberBuiltin.toNumber(code_arg)));
        ProcessExtra.exit_code = code;
        process_exit_code = code;
        if (!process_exit_emitted) {
            process_exit_emitted = true;
            if (comptime feat.events) {
                ProcessEvents.emitExit(code);
                ProcessEvents.cleanup();
            }
        }

        process_exiting = true;
        if (pending != null) Flow.caught().drop();
        output.flush() catch {};
        return .undef;
    }

    fn writeStream(args: []const V, is_stderr: bool) V {
        defer Builtins.release(args);

        const arg0 = Builtins.arg(args, 0);
        const arg1 = Builtins.arg(args, 1);
        const arg2 = Builtins.arg(args, 2);
        var tmp: [64]u8 = undefined;
        var owned: ?[]u8 = null;
        defer if (owned) |o| allocator.free(o);

        const bytes: []const u8 = if (comptime feat.binary) blk: {
            if (arg0.isCol() and arg0.asCol().kind == .bytes) {
                break :blk arg0.asCol().data.bytes.?.slice();
            }

            if (arg1.isStr()) {
                const enc = BufferBuiltin.parseEncoding(arg1) orelse {
                    _ = RtHelpers.throwCodeError("TypeError", "ERR_UNKNOWN_ENCODING", "Unknown encoding");
                    return .undef;
                };
                if (enc != .utf8) {
                    const txt = Builtins.asText(arg0, &tmp);
                    owned = BufferBuiltin.encodeString(txt, enc);
                    break :blk owned.?;
                }
            }

            break :blk Builtins.asText(arg0, &tmp);
        } else Builtins.asText(arg0, &tmp);
        if (is_stderr) {
            var sbuf: [1024]u8 = undefined;
            var err_w = std.Io.File.Writer.init(.stderr(), global_io, &sbuf);
            err_w.interface.writeAll(bytes) catch @panic("stderr");
            err_w.interface.flush() catch @panic("stderr");
        } else {
            output.writeAll(bytes) catch @panic("stdout");
            output.flush() catch @panic("stdout");
        }

        const cb =
            if (arg1.isCall())
                arg1
            else if (arg2.isCall())
                arg2
            else
                V.undef;
        if (cb.isCall()) {
            const fn_copy = cb.read();
            defer fn_copy.drop();

            fn_copy.asCall().call(&.{}).drop();
        }

        return boolean(true);
    }

    fn getVersion() V {
        return str("v24.0.0");
    }

    fn getVersions() V {
        return Collection.make(false, &.{
            str("node"), str("24.0.0"),
            str("jex"),  str("0.2.0-beta.1"),
        });
    }

    fn getExecPath() V {
        const args = ensureArgv();
        if (args.len > 0) {
            return str(args[0]);
        } else {
            return str("");
        }
    }

    fn getTitle() V {
        if (custom_title) |t| {
            return RtHelpers.makeStr(t);
        } else {
            return str("jex");
        }
    }

    fn setTitle(args: []const V) V {
        defer Builtins.release(args);

        var buf: [64]u8 = undefined;
        const txt = Builtins.asText(Builtins.arg(args, 0), &buf);
        if (custom_title) |old| allocator.free(old);
        custom_title = allocator.dupe(u8, txt) catch @panic("out of memory");
        return .undef;
    }

    fn nextTickThunk(frame: Frame) V {
        defer Builtins.release(frame.args);

        const cb = frame.env[0];
        const extra_len = frame.env.len - 1;
        const call_args = allocator.alloc(V, extra_len) catch @panic("out of memory");
        defer allocator.free(call_args);

        for (frame.env[1..], 0..) |v, i| call_args[i] = v.read();
        cb.asCall().call(call_args).drop();
        return .undef;
    }

    fn nextTick(args: []const V) V {
        if (!use_arc) fail("process.nextTick requires ARC");
        if (comptime !feat.async_rt) unreachable;
        defer Builtins.release(args);

        const cb = Builtins.arg(args, 0);
        if (!cb.isCall())
            return RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"callback\" argument must be of type function",
            );
        if (args.len <= 1) {
            Microtasks.enqueueNextTick(cb.read());
        } else {
            const env_vals = allocator.alloc(V, args.len) catch @panic("out of memory");
            defer allocator.free(env_vals);

            for (args, 0..) |a, i| env_vals[i] = a.read();
            Microtasks.enqueueNextTick(Callable.make(nextTickThunk, 0, 0, env_vals));
        }

        return .undef;
    }

    fn uptime(args: []const V) V {
        defer Builtins.release(args);

        const now_ns = std.Io.Clock.awake.now(global_io).nanoseconds;
        const diff: i96 = if (now_ns > start_ns) now_ns - start_ns else 0;
        return num(@as(f64, @floatFromInt(diff)) / 1_000_000_000.0);
    }

    fn hrtime(args: []const V) V {
        defer Builtins.release(args);

        const now_ns = std.Io.Clock.awake.now(global_io).nanoseconds;
        const elapsed: i96 = if (now_ns > start_ns) now_ns - start_ns else 0;
        var sec: i64 = @intCast(@divTrunc(elapsed, 1_000_000_000));
        var nsec: i64 = @intCast(@rem(elapsed, 1_000_000_000));
        const prev = Builtins.arg(args, 0);
        if (!prev.isUndef()) {
            if (!prev.isCol() or prev.asCol().kind != .array or prev.asCol().items.len < 2 or
                !prev.asCol().items[0].isNum() or !prev.asCol().items[1].isNum() or
                !std.math.isFinite(prev.asCol().items[0].asNum()) or
                !std.math.isFinite(prev.asCol().items[1].asNum()))
            {
                return RtHelpers.throwCodeError(
                    "TypeError",
                    "ERR_INVALID_ARG_TYPE",
                    "The \"time\" argument must be an instance of Array",
                );
            }

            const psec: i64 = @intFromFloat(@trunc(prev.asCol().items[0].asNum()));
            const pnsec: i64 = @intFromFloat(@trunc(prev.asCol().items[1].asNum()));
            sec -= psec;
            nsec -= pnsec;
            if (nsec < 0) {
                sec -= 1;
                nsec += 1_000_000_000;
            }
        }

        return Collection.make(true, &.{ num(@floatFromInt(sec)), num(@floatFromInt(nsec)) });
    }

    fn memoryUsage(args: []const V) V {
        defer Builtins.release(args);

        const used: f64 = @floatFromInt(live_bytes);
        const total: f64 = @floatFromInt(@max(peak_bytes, live_bytes) + 65536);
        const rss: f64 = total + 1048576.0;
        return Collection.make(false, &.{
            str("rss"),          num(rss),
            str("heapTotal"),    num(total),
            str("heapUsed"),     num(used),
            str("external"),     num(0),
            str("arrayBuffers"), num(0),
        });
    }
};
