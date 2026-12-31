// Native process.binding(name) modules and process.sourceMapsEnabled / setSourceMapsEnabled.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const feat = _zls.feat;
const BufferBuiltin = _zls.BufferBuiltin;
const BufferEs2025 = _zls.BufferEs2025;
const Builtins = _zls.Builtins;
const CallStack = _zls.CallStack;
const Callable = _zls.Callable;
const Collection = _zls.Collection;
const Flow = _zls.Flow;
const Frame = _zls.Frame;
const FsFdTable = _zls.FsFdTable;
const NodeConstants = _zls.NodeConstants;
const NodeFs = _zls.NodeFs;
const NodeFsExtra = _zls.NodeFsExtra;
const NodeOs = _zls.NodeOs;
const Pack = _zls.Pack;
const ProxyOps = _zls.ProxyOps;
const RtHelpers = _zls.RtHelpers;
const String = _zls.String;
const V = _zls.V;
const boolean = _zls.boolean;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var pending: ?V = null;
// @jex-zls:end
pub const NodeProcessBinding = struct {
    const builtin = @import("builtin");
    const eq = std.mem.eql;

    var source_maps_enabled: bool = false;

    const WinTty = if (builtin.os.tag == .windows) struct {
        const FILE_TYPE_DISK: u32 = 1;
        const FILE_TYPE_CHAR: u32 = 2;
        const FILE_TYPE_PIPE: u32 = 3;
        const INVALID_HANDLE: *anyopaque = @ptrFromInt(@as(usize, @bitCast(@as(isize, -1))));
        extern "kernel32" fn GetStdHandle(nStdHandle: u32) callconv(.winapi) ?*anyopaque;
        extern "kernel32" fn GetConsoleMode(hConsoleHandle: *anyopaque, lpMode: *u32) callconv(.winapi) i32;
        extern "kernel32" fn GetFileType(hFile: *anyopaque) callconv(.winapi) u32;
    } else struct {};

    const UvRow = struct { uv: []const u8, desc: []const u8, win: i32, posix: i32 };
    const uv_rows = [_]UvRow{
        .{ .uv = "UV_EOF", .desc = "end of file", .win = -4095, .posix = -4095 },
        .{ .uv = "UV_E2BIG", .desc = "argument list too long", .win = -4093, .posix = -7 },
        .{ .uv = "UV_EACCES", .desc = "permission denied", .win = -4092, .posix = -13 },
        .{ .uv = "UV_EADDRINUSE", .desc = "address already in use", .win = -4091, .posix = -98 },
        .{ .uv = "UV_EADDRNOTAVAIL", .desc = "address not available", .win = -4090, .posix = -99 },
        .{ .uv = "UV_EAFNOSUPPORT", .desc = "address family not supported", .win = -4089, .posix = -97 },
        .{ .uv = "UV_EAGAIN", .desc = "resource temporarily unavailable", .win = -4088, .posix = -11 },
        .{ .uv = "UV_EALREADY", .desc = "connection already in progress", .win = -4084, .posix = -114 },
        .{ .uv = "UV_EBADF", .desc = "bad file descriptor", .win = -4083, .posix = -9 },
        .{ .uv = "UV_EBUSY", .desc = "resource busy or locked", .win = -4082, .posix = -16 },
        .{ .uv = "UV_ECANCELED", .desc = "operation canceled", .win = -4081, .posix = -125 },
        .{ .uv = "UV_ECONNABORTED", .desc = "software caused connection abort", .win = -4079, .posix = -103 },
        .{ .uv = "UV_ECONNREFUSED", .desc = "connection refused", .win = -4078, .posix = -111 },
        .{ .uv = "UV_ECONNRESET", .desc = "connection reset by peer", .win = -4077, .posix = -104 },
        .{ .uv = "UV_EEXIST", .desc = "file already exists", .win = -4075, .posix = -17 },
        .{ .uv = "UV_EFAULT", .desc = "bad address in system call argument", .win = -4074, .posix = -14 },
        .{ .uv = "UV_EINTR", .desc = "interrupted system call", .win = -4072, .posix = -4 },
        .{ .uv = "UV_EINVAL", .desc = "invalid argument", .win = -4071, .posix = -22 },
        .{ .uv = "UV_EIO", .desc = "i/o error", .win = -4070, .posix = -5 },
        .{ .uv = "UV_EISCONN", .desc = "socket is already connected", .win = -4069, .posix = -106 },
        .{ .uv = "UV_EISDIR", .desc = "illegal operation on a directory", .win = -4068, .posix = -21 },
        .{ .uv = "UV_ELOOP", .desc = "too many symbolic links encountered", .win = -4067, .posix = -40 },
        .{ .uv = "UV_EMFILE", .desc = "too many open files", .win = -4066, .posix = -24 },
        .{ .uv = "UV_ENAMETOOLONG", .desc = "name too long", .win = -4064, .posix = -36 },
        .{ .uv = "UV_ENETUNREACH", .desc = "network is unreachable", .win = -4062, .posix = -101 },
        .{ .uv = "UV_ENODEV", .desc = "no such device", .win = -4059, .posix = -19 },
        .{ .uv = "UV_ENOENT", .desc = "no such file or directory", .win = -4058, .posix = -2 },
        .{ .uv = "UV_ENOMEM", .desc = "not enough memory", .win = -4057, .posix = -12 },
        .{ .uv = "UV_ENOSPC", .desc = "no space left on device", .win = -4055, .posix = -28 },
        .{ .uv = "UV_ENOSYS", .desc = "function not implemented", .win = -4054, .posix = -38 },
        .{ .uv = "UV_ENOTCONN", .desc = "socket is not connected", .win = -4053, .posix = -107 },
        .{ .uv = "UV_ENOTDIR", .desc = "not a directory", .win = -4052, .posix = -20 },
        .{ .uv = "UV_ENOTEMPTY", .desc = "directory not empty", .win = -4051, .posix = -39 },
        .{ .uv = "UV_ENOTSOCK", .desc = "socket operation on non-socket", .win = -4050, .posix = -88 },
        .{ .uv = "UV_EPERM", .desc = "operation not permitted", .win = -4048, .posix = -1 },
        .{ .uv = "UV_EPIPE", .desc = "broken pipe", .win = -4047, .posix = -32 },
        .{ .uv = "UV_EROFS", .desc = "read-only file system", .win = -4043, .posix = -30 },
        .{ .uv = "UV_ESRCH", .desc = "no such process", .win = -4040, .posix = -3 },
        .{ .uv = "UV_ETIMEDOUT", .desc = "connection timed out", .win = -4039, .posix = -110 },
        .{ .uv = "UV_EXDEV", .desc = "cross-device link not permitted", .win = -4037, .posix = -18 },
        .{ .uv = "UV_ERANGE", .desc = "result too large", .win = -4034, .posix = -34 },
    };

    const native_modules = [_][]const u8{ "assert", "async_hooks", "buffer", "child_process", "cluster", "console", "constants", "crypto", "dgram", "diagnostics_channel", "dns", "domain", "events", "fs", "http", "http2", "https", "inspector", "module", "net", "os", "path", "perf_hooks", "process", "punycode", "querystring", "readline", "repl", "stream", "string_decoder", "timers", "tls", "trace_events", "tty", "url", "util", "v8", "vm", "wasi", "worker_threads", "zlib" };
    const http_methods = [_][]const u8{ "DELETE", "GET", "HEAD", "POST", "PUT", "CONNECT", "OPTIONS", "TRACE", "PATCH" };

    const NumPair = struct { name: []const u8, val: f64 };
    const trace_consts = [_]NumPair{
        .{ .name = "TRACE_EVENT_PHASE_BEGIN", .val = 66 },
        .{ .name = "TRACE_EVENT_PHASE_END", .val = 69 },
        .{ .name = "TRACE_EVENT_PHASE_COMPLETE", .val = 88 },
        .{ .name = "TRACE_EVENT_PHASE_INSTANT", .val = 73 },
        .{ .name = "TRACE_EVENT_PHASE_ASYNC_BEGIN", .val = 83 },
        .{ .name = "TRACE_EVENT_PHASE_ASYNC_STEP_INTO", .val = 84 },
        .{ .name = "TRACE_EVENT_PHASE_ASYNC_END", .val = 70 },
        .{ .name = "TRACE_EVENT_PHASE_NESTABLE_ASYNC_BEGIN", .val = 98 },
        .{ .name = "TRACE_EVENT_PHASE_NESTABLE_ASYNC_END", .val = 101 },
        .{ .name = "TRACE_EVENT_PHASE_NESTABLE_ASYNC_INSTANT", .val = 110 },
        .{ .name = "TRACE_EVENT_PHASE_FLOW_BEGIN", .val = 115 },
        .{ .name = "TRACE_EVENT_PHASE_FLOW_STEP", .val = 116 },
        .{ .name = "TRACE_EVENT_PHASE_FLOW_END", .val = 102 },
        .{ .name = "TRACE_EVENT_PHASE_METADATA", .val = 77 },
        .{ .name = "TRACE_EVENT_PHASE_COUNTER", .val = 67 },
        .{ .name = "TRACE_EVENT_PHASE_SAMPLE", .val = 80 },
        .{ .name = "TRACE_EVENT_PHASE_CREATE_OBJECT", .val = 78 },
        .{ .name = "TRACE_EVENT_PHASE_SNAPSHOT_OBJECT", .val = 79 },
        .{ .name = "TRACE_EVENT_PHASE_DESTROY_OBJECT", .val = 68 },
    };

    const zlib_consts = [_]NumPair{
        .{ .name = "Z_NO_FLUSH", .val = 0 },
        .{ .name = "Z_PARTIAL_FLUSH", .val = 1 },
        .{ .name = "Z_SYNC_FLUSH", .val = 2 },
        .{ .name = "Z_FULL_FLUSH", .val = 3 },
        .{ .name = "Z_FINISH", .val = 4 },
        .{ .name = "Z_BLOCK", .val = 5 },
        .{ .name = "Z_OK", .val = 0 },
        .{ .name = "Z_STREAM_END", .val = 1 },
        .{ .name = "Z_NEED_DICT", .val = 2 },
        .{ .name = "Z_ERRNO", .val = -1 },
        .{ .name = "Z_STREAM_ERROR", .val = -2 },
        .{ .name = "Z_DATA_ERROR", .val = -3 },
        .{ .name = "Z_MEM_ERROR", .val = -4 },
        .{ .name = "Z_BUF_ERROR", .val = -5 },
        .{ .name = "Z_VERSION_ERROR", .val = -6 },
        .{ .name = "Z_DEFAULT_COMPRESSION", .val = -1 },
        .{ .name = "Z_DEFAULT_WINDOWBITS", .val = 15 },
        .{ .name = "Z_DEFAULT_MEMLEVEL", .val = 8 },
        .{ .name = "Z_DEFAULT_STRATEGY", .val = 0 },
        .{ .name = "Z_DEFAULT_CHUNK", .val = 16384 },
        .{ .name = "DEFLATE", .val = 1 },
        .{ .name = "INFLATE", .val = 2 },
        .{ .name = "GZIP", .val = 3 },
        .{ .name = "GUNZIP", .val = 4 },
        .{ .name = "DEFLATERAW", .val = 5 },
        .{ .name = "INFLATERAW", .val = 6 },
        .{ .name = "UNZIP", .val = 7 },
    };

    fn cleanup() void {
        source_maps_enabled = false;
    }
    fn sourceMapsEnabled(args: []const V) V {
        defer Builtins.release(args);
        return boolean(source_maps_enabled);
    }
    fn setSourceMapsEnabled(args: []const V) V {
        defer Builtins.release(args);
        const val = Builtins.arg(args, 0);
        if (!val.isBool()) {
            return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"val\" argument must be of type boolean");
        }
        const opts = Builtins.arg(args, 1);
        if (!opts.isUndef() and (!opts.isCol() or opts.asCol().kind != .object)) {
            return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"options\" argument must be of type object");
        }
        source_maps_enabled = val.asBool();
        return .undef;
    }
    fn uvCode(row: UvRow) i32 {
        return if (comptime builtin.os.tag == .windows) row.win else row.posix;
    }
    fn makeNumObj(pairs: []const NumPair) V {
        var pack: Pack = .{};
        defer pack.free();
        for (pairs) |p| {
            pack.add(str(p.name));
            pack.add(num(p.val));
        }
        return Collection.make(false, pack.values.items);
    }

    fn uvErrname(frame: Frame) V {
        defer Builtins.release(frame.args);
        const arg0 = Builtins.arg(frame.args, 0);
        if (!arg0.isNum()) {
            return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"err\" argument must be of type number");
        }
        if (!std.math.isFinite(arg0.asNum()) or @trunc(arg0.asNum()) != arg0.asNum()) {
            return RtHelpers.throwCodeError("RangeError", "ERR_OUT_OF_RANGE", "The value of \"err\" is out of range");
        }
        const code: i64 = @intFromFloat(arg0.asNum());
        for (uv_rows) |row| if (uvCode(row) == code) return str(row.uv[3..]);
        return String.adopt(std.fmt.allocPrint(allocator, "Unknown system error {d}", .{code}) catch @panic("out of memory"));
    }
    fn uvGetErrorMap(frame: Frame) V {
        defer Builtins.release(frame.args);
        const map_v = Collection.makeTable(.map);
        const tbl = map_v.asCol().data.table.?;
        for (uv_rows) |row| {
            const pair = Collection.make(true, &.{ str(row.uv[3..]), str(row.desc) });
            defer pair.drop();
            tbl.set(map_v.asCol(), num(@floatFromInt(uvCode(row))), pair, false);
        }
        return map_v;
    }

    fn bindingConstants() V {
        const os_v: V = if (comptime feat.constants) NodeConstants.osConstants(&.{}) else blk: {
            const errno_v = makeNumObj(&.{ .{ .name = "EPERM", .val = 1 }, .{ .name = "ENOENT", .val = 2 }, .{ .name = "EACCES", .val = 13 }, .{ .name = "EEXIST", .val = 17 }, .{ .name = "EINVAL", .val = 22 } });
            const sig_v = makeNumObj(&.{ .{ .name = "SIGINT", .val = 2 }, .{ .name = "SIGKILL", .val = 9 }, .{ .name = "SIGTERM", .val = 15 } });
            const prio_v = makeNumObj(&.{.{ .name = "PRIORITY_NORMAL", .val = 0 }});
            break :blk Collection.make(false, &.{ str("errno"), errno_v, str("signals"), sig_v, str("priority"), prio_v });
        };
        const fs_v: V = if (comptime feat.constants) NodeConstants.fsConstants(&.{}) else makeNumObj(&.{ .{ .name = "F_OK", .val = 0 }, .{ .name = "R_OK", .val = 4 }, .{ .name = "W_OK", .val = 2 }, .{ .name = "X_OK", .val = 1 }, .{ .name = "O_RDONLY", .val = 0 }, .{ .name = "O_WRONLY", .val = 1 }, .{ .name = "O_RDWR", .val = 2 } });
        const crypto_v: V = if (comptime feat.constants) NodeConstants.cryptoConstants(&.{}) else Collection.make(false, &.{});
        const zlib_v: V = if (comptime feat.constants) NodeConstants.zlibConstants(&.{}) else makeNumObj(&zlib_consts);
        return Collection.make(false, &.{ str("os"), os_v, str("fs"), fs_v, str("crypto"), crypto_v, str("zlib"), zlib_v, str("trace"), makeNumObj(&trace_consts) });
    }
    fn bindingUv() V {
        var pack: Pack = .{};
        defer pack.free();
        for (uv_rows) |row| {
            pack.add(str(row.uv));
            pack.add(num(@floatFromInt(uvCode(row))));
        }
        pack.add(str("errname"));
        pack.add(Callable.make(uvErrname, 1, 0x5042_0001, &.{}));
        pack.add(str("getErrorMap"));
        pack.add(Callable.make(uvGetErrorMap, 0, 0x5042_0002, &.{}));
        return Collection.make(false, pack.values.items);
    }
    fn bindingConfig() V {
        return Collection.make(false, &.{
            str("isDebugBuild"),       boolean(false),
            str("openSSLIsBoringSSL"), boolean(false),
            str("hasOpenSSL"),         boolean(true),
            str("fipsMode"),           boolean(false),
            str("hasIntl"),            boolean(true),
            str("hasTracing"),         boolean(false),
            str("hasNodeOptions"),     boolean(true),
            str("hasInspector"),       boolean(false),
            str("noBrowserGlobals"),   boolean(false),
            str("bits"),               num(@floatFromInt(@bitSizeOf(usize))),
        });
    }

    fn utilThunk(comptime kind: u8) *const fn (Frame) V {
        return struct {
            fn call(frame: Frame) V {
                defer Builtins.release(frame.args);
                const v = Builtins.arg(frame.args, 0);
                if (kind == 14) {
                    if (comptime feat.async_rt) {
                        if (v.isCol() and v.asCol().kind == .promise) {
                            const ps = v.asCol().data.promise.?;
                            return switch (ps.status) {
                                .pending => Collection.make(true, &.{num(0)}),
                                .fulfilled => Collection.make(true, &.{ num(1), ps.value.read() }),
                                .rejected => Collection.make(true, &.{ num(2), ps.value.read() }),
                            };
                        }
                    }
                    return .undef;
                }
                if (kind == 8) return boolean(if (comptime feat.proxy) ProxyOps.isProxy(v) else false);
                if (!v.isCol()) return boolean(false);
                const c = v.asCol();
                return boolean(switch (kind) {
                    0 => c.kind == .array_buffer,
                    1 => c.kind == .bytes or c.kind == .typed_array,
                    2 => c.kind == .bytes,
                    3 => c.kind == .date,
                    4 => c.kind == .regexp,
                    5 => c.kind == .map,
                    6 => c.kind == .set,
                    7 => c.kind == .promise,
                    9 => c.kind == .weak_map,
                    10 => c.kind == .weak_set,
                    11 => c.kind == .data_view,
                    12 => if (comptime feat.binary) c.kind == .typed_array and c.data.typed_array.?.elem_kind == .bigint64 else false,
                    13 => if (comptime feat.binary) c.kind == .typed_array and c.data.typed_array.?.elem_kind == .biguint64 else false,
                    else => false,
                });
            }
        }.call;
    }
    fn bindingUtil() V {
        var pack: Pack = .{};
        defer pack.free();
        inline for (.{ .{ "isArrayBuffer", 0 }, .{ "isTypedArray", 1 }, .{ "isUint8Array", 2 }, .{ "isDate", 3 }, .{ "isRegExp", 4 }, .{ "isMap", 5 }, .{ "isSet", 6 }, .{ "isPromise", 7 }, .{ "isProxy", 8 }, .{ "isWeakMap", 9 }, .{ "isWeakSet", 10 }, .{ "isDataView", 11 }, .{ "isBigInt64Array", 12 }, .{ "isBigUint64Array", 13 }, .{ "getPromiseDetails", 14 } }) |row| {
            pack.add(str(row[0]));
            pack.add(Callable.make(utilThunk(row[1]), 1, 0x5042_0010 + row[1], &.{}));
        }
        pack.add(str("kPending"));
        pack.add(num(0));
        pack.add(str("kFulfilled"));
        pack.add(num(1));
        pack.add(str("kRejected"));
        pack.add(num(2));
        return Collection.make(false, pack.values.items);
    }

    fn osThunk(comptime kind: u8) *const fn (Frame) V {
        return struct {
            fn call(frame: Frame) V {
                if (comptime feat.fs_os) {
                    return switch (kind) {
                        0 => NodeOs.cpus(frame.args),
                        1 => NodeOs.freemem(frame.args),
                        2 => NodeOs.totalmem(frame.args),
                        3 => NodeOs.uptime(frame.args),
                        4 => NodeOs.hostname(frame.args),
                        5 => NodeOs.release(frame.args),
                        6 => NodeOs.osType(frame.args),
                        7 => NodeOs.version(frame.args),
                        8 => NodeOs.machine(frame.args),
                        9 => NodeOs.homedir(frame.args),
                        else => unreachable,
                    };
                }
                Builtins.release(frame.args);
                return switch (kind) {
                    0 => Collection.make(true, &.{}),
                    1, 2, 3 => num(0),
                    4 => str("localhost"),
                    5, 7, 9 => str(""),
                    6 => str(if (comptime builtin.os.tag == .windows) "Windows_NT" else if (comptime builtin.os.tag == .macos) "Darwin" else "Linux"),
                    8 => str(switch (builtin.cpu.arch) {
                        .x86_64 => "x86_64",
                        .aarch64 => "arm64",
                        .x86 => "i686",
                        else => @tagName(builtin.cpu.arch),
                    }),
                    else => .undef,
                };
            }
        }.call;
    }
    fn bindingOs() V {
        var pack: Pack = .{};
        defer pack.free();
        inline for (.{ .{ "getCPUs", 0 }, .{ "getFreeMem", 1 }, .{ "getTotalMem", 2 }, .{ "getUptime", 3 }, .{ "getHostname", 4 }, .{ "getOSRelease", 5 }, .{ "getOSType", 6 }, .{ "getOSVersion", 7 }, .{ "getOSMachine", 8 }, .{ "getHomeDirectory", 9 } }) |row| {
            pack.add(str(row[0]));
            pack.add(Callable.make(osThunk(row[1]), 0, 0x5042_0020 + row[1], &.{}));
        }
        return Collection.make(false, pack.values.items);
    }

    fn fsThunk(comptime kind: u8) *const fn (Frame) V {
        return struct {
            fn call(frame: Frame) V {
                if (comptime feat.fs_os) {
                    return switch (kind) {
                        0 => NodeFs.statSync(frame.args),
                        1 => NodeFsExtra.lstatSync(frame.args),
                        2 => FsFdTable.openSync(frame.args),
                        3 => FsFdTable.closeSync(frame.args),
                        4 => FsFdTable.readSync(frame.args),
                        5 => FsFdTable.writeSync(frame.args),
                        else => unreachable,
                    };
                }
                Builtins.release(frame.args);
                return Flow.throwError("Error", "fs binding is unavailable");
            }
        }.call;
    }
    fn bindingFs() V {
        var pack: Pack = .{};
        defer pack.free();
        inline for (.{ .{ "stat", 0, 1 }, .{ "lstat", 1, 1 }, .{ "open", 2, 3 }, .{ "close", 3, 1 }, .{ "read", 4, 5 }, .{ "write", 5, 5 } }) |row| {
            pack.add(str(row[0]));
            pack.add(Callable.make(fsThunk(row[1]), row[2], 0x5042_0030 + row[1], &.{}));
        }
        return Collection.make(false, pack.values.items);
    }

    fn bufByteLengthUtf8(frame: Frame) V {
        defer Builtins.release(frame.args);
        const v = Builtins.arg(frame.args, 0);
        if (!v.isStr()) {
            return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"string\" argument must be of type string");
        }
        return Builtins.size(v.asStr().bytes.len);
    }
    fn bindingBuffer() V {
        const k_max: usize = if (comptime feat.binary) BufferBuiltin.max_bytes else 64 * 1024 * 1024;
        const k_str_max: usize = if (comptime feat.binary) BufferEs2025.k_string_max_length else 536_870_888;
        return Collection.make(false, &.{ str("kMaxLength"), Builtins.size(k_max), str("kStringMaxLength"), Builtins.size(k_str_max), str("byteLengthUtf8"), Callable.make(bufByteLengthUtf8, 1, 0x5042_0040, &.{}) });
    }
    fn bindingNatives() V {
        var pack: Pack = .{};
        defer pack.free();
        for (native_modules) |name| {
            pack.add(str(name));
            pack.add(str(""));
        }
        return Collection.make(false, pack.values.items);
    }

    fn parseFdArg(v: V) ?i32 {
        if (!v.isNum()) return null;
        if (!std.math.isFinite(v.asNum()) or @trunc(v.asNum()) != v.asNum() or v.asNum() < 0.0 or v.asNum() > 2_147_483_647.0) return null;
        return @intFromFloat(v.asNum());
    }
    fn ttyIsTty(frame: Frame) V {
        defer Builtins.release(frame.args);
        const fd = parseFdArg(Builtins.arg(frame.args, 0)) orelse return boolean(false);
        if (comptime builtin.os.tag == .windows) {
            const std_id: u32 = switch (fd) {
                0 => 0xFFFFFFF6,
                1 => 0xFFFFFFF5,
                2 => 0xFFFFFFF4,
                else => return boolean(false),
            };
            const handle = WinTty.GetStdHandle(std_id) orelse return boolean(false);
            if (handle == WinTty.INVALID_HANDLE) return boolean(false);
            var mode: u32 = 0;
            return boolean(WinTty.GetConsoleMode(handle, &mode) != 0);
        } else {
            return boolean(std.c.isatty(@intCast(fd)) != 0);
        }
    }
    fn ttyGuessHandleType(frame: Frame) V {
        defer Builtins.release(frame.args);
        const fd = parseFdArg(Builtins.arg(frame.args, 0)) orelse return str("UNKNOWN");
        if (comptime builtin.os.tag == .windows) {
            const std_id: u32 = switch (fd) {
                0 => 0xFFFFFFF6,
                1 => 0xFFFFFFF5,
                2 => 0xFFFFFFF4,
                else => {
                    if (comptime feat.fs_os) if (FsFdTable.table.contains(fd)) return str("FILE");
                    return str("UNKNOWN");
                },
            };
            const handle = WinTty.GetStdHandle(std_id) orelse return str("UNKNOWN");
            if (handle == WinTty.INVALID_HANDLE) return str("UNKNOWN");
            const ft = WinTty.GetFileType(handle);
            if (ft == WinTty.FILE_TYPE_DISK) return str("FILE");
            if (ft == WinTty.FILE_TYPE_PIPE) return str("PIPE");
            if (ft == WinTty.FILE_TYPE_CHAR) {
                var mode: u32 = 0;
                return if (WinTty.GetConsoleMode(handle, &mode) != 0) str("TTY") else str("FILE");
            }
            return str("UNKNOWN");
        } else {
            if (std.c.isatty(@intCast(fd)) != 0) return str("TTY");
            if (comptime feat.fs_os) if (FsFdTable.table.contains(fd)) return str("FILE");
            if (comptime @hasDecl(std.c, "fstat") and @hasDecl(std.c, "Stat")) {
                var st: std.c.Stat = std.mem.zeroes(std.c.Stat);
                if (std.c.fstat(@intCast(fd), &st) == 0) {
                    const mode = if (comptime @hasField(std.c.Stat, "mode")) st.mode else st.st_mode;
                    const ft = mode & 0o170000;
                    if (ft == 0o100000) return str("FILE");
                    if (ft == 0o010000 or ft == 0o140000) return str("PIPE");
                    if (ft == 0o020000) return str("TTY");
                }
            }
            return str("UNKNOWN");
        }
    }
    fn bindingTtyWrap() V {
        return Collection.make(false, &.{ str("isTTY"), Callable.make(ttyIsTty, 1, 0x5042_0041, &.{}), str("guessHandleType"), Callable.make(ttyGuessHandleType, 1, 0x5042_0042, &.{}) });
    }
    fn bindingCaresWrap() V {
        const af_inet6: f64 = if (comptime builtin.os.tag == .windows) 23 else if (comptime builtin.os.tag == .macos) 30 else 10;
        return Collection.make(false, &.{ str("AF_INET"), num(2), str("AF_INET6"), num(af_inet6), str("AF_UNSPEC"), num(0) });
    }

    fn wrapCtor(frame: Frame) V {
        defer Builtins.release(frame.args);
        return Collection.make(false, &.{});
    }
    fn bindingWraps(name: []const u8) ?V {
        if (eq(u8, name, "process_wrap")) {
            return Collection.make(false, &.{ str("Process"), Callable.make(wrapCtor, 0, 0x5042_0050, &.{}) });
        }
        if (eq(u8, name, "tcp_wrap")) {
            const c = makeNumObj(&.{ .{ .name = "SOCKET", .val = 0 }, .{ .name = "SERVER", .val = 1 }, .{ .name = "UV_TCP_IPV6ONLY", .val = 1 } });
            return Collection.make(false, &.{ str("TCP"), Callable.make(wrapCtor, 1, 0x5042_0051, &.{}), str("TCPConnectWrap"), Callable.make(wrapCtor, 0, 0x5042_0052, &.{}), str("constants"), c });
        }
        if (eq(u8, name, "pipe_wrap")) {
            const c = makeNumObj(&.{ .{ .name = "SOCKET", .val = 0 }, .{ .name = "SERVER", .val = 1 }, .{ .name = "IPC", .val = 2 } });
            return Collection.make(false, &.{ str("Pipe"), Callable.make(wrapCtor, 1, 0x5042_0053, &.{}), str("PipeConnectWrap"), Callable.make(wrapCtor, 0, 0x5042_0054, &.{}), str("constants"), c });
        }
        if (eq(u8, name, "http_parser")) {
            var m_items: [http_methods.len]V = undefined;
            for (http_methods, 0..) |m, i| m_items[i] = str(m);
            return Collection.make(false, &.{ str("HTTPParser"), Callable.make(wrapCtor, 1, 0x5042_0055, &.{}), str("methods"), Collection.make(true, &m_items), str("kOnMessageBegin"), num(0), str("kOnHeaders"), num(1), str("kOnHeadersComplete"), num(2), str("kOnBody"), num(3), str("kOnMessageComplete"), num(4), str("kOnExecute"), num(5), str("kOnTimeout"), num(6) });
        }
        if (eq(u8, name, "zlib")) {
            var pack: Pack = .{};
            defer pack.free();
            pack.add(str("Zlib"));
            pack.add(Callable.make(wrapCtor, 1, 0x5042_0056, &.{}));
            pack.add(str("BrotliEncoder"));
            pack.add(Callable.make(wrapCtor, 1, 0x5042_0057, &.{}));
            pack.add(str("BrotliDecoder"));
            pack.add(Callable.make(wrapCtor, 1, 0x5042_0058, &.{}));
            for (zlib_consts) |p| {
                pack.add(str(p.name));
                pack.add(num(p.val));
            }
            return Collection.make(false, pack.values.items);
        }
        return null;
    }

    fn binding(args: []const V) V {
        defer Builtins.release(args);
        const name_v = Builtins.arg(args, 0);
        if (!name_v.isStr()) {
            return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"name\" argument must be of type string");
        }
        const name = name_v.asStr().bytes;
        if (eq(u8, name, "constants")) return bindingConstants();
        if (eq(u8, name, "uv")) return bindingUv();
        if (eq(u8, name, "config")) return bindingConfig();
        if (eq(u8, name, "util")) return bindingUtil();
        if (eq(u8, name, "os")) return bindingOs();
        if (eq(u8, name, "fs")) return bindingFs();
        if (eq(u8, name, "buffer")) return bindingBuffer();
        if (eq(u8, name, "natives")) return bindingNatives();
        if (eq(u8, name, "tty_wrap")) return bindingTtyWrap();
        if (eq(u8, name, "cares_wrap")) return bindingCaresWrap();
        if (bindingWraps(name)) |res| return res;
        const msg = std.fmt.allocPrint(allocator, "No such module: {s}", .{name}) catch @panic("out of memory");
        const err = Collection.make(false, &.{ str("name"), str("Error"), str("message"), String.adopt(msg) });
        err.asCol().is_error = true;
        CallStack.attach(err.asCol());
        pending = err;
        return .undef;
    }
};
