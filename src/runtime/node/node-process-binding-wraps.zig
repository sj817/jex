// Node process.binding() util/os/fs/buffer/natives/wrap submodules.
// @jex-rt:begin
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const feat = _zls.feat;
const BufferBuiltin = _zls.BufferBuiltin;
const BufferEs2025 = _zls.BufferEs2025;
const Builtins = _zls.Builtins;
const Callable = _zls.Callable;
const Collection = _zls.Collection;
const Flow = _zls.Flow;
const Frame = _zls.Frame;
const FsFdTable = _zls.FsFdTable;
const NodeFs = _zls.NodeFs;
const NodeFsExtra = _zls.NodeFsExtra;
const NodeOs = _zls.NodeOs;
const NodeProcessBinding = _zls.NodeProcessBinding;
const Pack = _zls.Pack;
const ProxyOps = _zls.ProxyOps;
const RtHelpers = _zls.RtHelpers;
const V = _zls.V;
const boolean = _zls.boolean;
const num = _zls.num;
const str = _zls.str;
var pending: ?V = null;
// @jex-zls:end
pub const NodeProcessBindingWraps = struct {
    const eq = std.mem.eql;
    const makeNumObj = NodeProcessBinding.makeNumObj;
    const NumPair = NodeProcessBinding.NumPair;
    const builtin = NodeProcessBinding.builtin;
    const native_modules = NodeProcessBinding.native_modules;
    const http_methods = NodeProcessBinding.http_methods;
    const zlib_consts = NodeProcessBinding.zlib_consts;
    const WinTty = NodeProcessBinding.WinTty;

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
                if (kind == 8) {
                    if (comptime feat.proxy) return boolean(ProxyOps.isProxy(v));
                    return boolean(false);
                }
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
                    12 => if (comptime feat.binary) c.kind == .typed_array and
                        c.data.typed_array.?.elem_kind == .bigint64 else false,
                    13 => if (comptime feat.binary) c.kind == .typed_array and
                        c.data.typed_array.?.elem_kind == .biguint64 else false,
                    else => false,
                });
            }
        }.call;
    }

    fn bindingUtil() V {
        var pack: Pack = .{};
        defer pack.free();
        inline for (.{
            .{ "isArrayBuffer", 0 },
            .{ "isTypedArray", 1 },
            .{ "isUint8Array", 2 },
            .{ "isDate", 3 },
            .{ "isRegExp", 4 },
            .{ "isMap", 5 },
            .{ "isSet", 6 },
            .{ "isPromise", 7 },
            .{ "isProxy", 8 },
            .{ "isWeakMap", 9 },
            .{ "isWeakSet", 10 },
            .{ "isDataView", 11 },
            .{ "isBigInt64Array", 12 },
            .{ "isBigUint64Array", 13 },
            .{ "getPromiseDetails", 14 },
        }) |row| {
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
                    6 => str(os_name_blk: {
                        if (comptime builtin.os.tag == .windows) break :os_name_blk "Windows_NT";
                        if (comptime builtin.os.tag == .macos) break :os_name_blk "Darwin";
                        break :os_name_blk "Linux";
                    }),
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
        inline for (.{
            .{ "getCPUs", 0 },
            .{ "getFreeMem", 1 },
            .{ "getTotalMem", 2 },
            .{ "getUptime", 3 },
            .{ "getHostname", 4 },
            .{ "getOSRelease", 5 },
            .{ "getOSType", 6 },
            .{ "getOSVersion", 7 },
            .{ "getOSMachine", 8 },
            .{ "getHomeDirectory", 9 },
        }) |row| {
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
        inline for (.{
            .{ "stat", 0, 1 },
            .{ "lstat", 1, 1 },
            .{ "open", 2, 3 },
            .{ "close", 3, 1 },
            .{ "read", 4, 5 },
            .{ "write", 5, 5 },
        }) |row| {
            pack.add(str(row[0]));
            pack.add(Callable.make(fsThunk(row[1]), row[2], 0x5042_0030 + row[1], &.{}));
        }

        return Collection.make(false, pack.values.items);
    }

    fn bufByteLengthUtf8(frame: Frame) V {
        defer Builtins.release(frame.args);
        const v = Builtins.arg(frame.args, 0);
        if (!v.isStr()) {
            return RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"string\" argument must be of type string",
            );
        }

        return Builtins.size(v.asStr().bytes.len);
    }

    fn bindingBuffer() V {
        const k_max: usize = b233: {
            if (comptime feat.binary) break :b233 BufferBuiltin.max_bytes;
            break :b233 64 * 1024 * 1024;
        };
        const k_str_max: usize = b234: {
            if (comptime feat.binary) break :b234 BufferEs2025.k_string_max_length;
            break :b234 536_870_888;
        };

        return Collection.make(false, &.{
            str("kMaxLength"),
            Builtins.size(k_max),
            str("kStringMaxLength"),
            Builtins.size(k_str_max),
            str("byteLengthUtf8"),
            Callable.make(bufByteLengthUtf8, 1, 0x5042_0040, &.{}),
        });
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
        if (!std.math.isFinite(v.asNum()) or
            @trunc(v.asNum()) != v.asNum() or
            v.asNum() < 0.0 or
            v.asNum() > 2_147_483_647.0)
        {
            return null;
        }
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
                    if (comptime feat.fs_os) {
                        if (FsFdTable.table.contains(fd)) return str("FILE");
                    }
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
                if (WinTty.GetConsoleMode(handle, &mode) != 0) {
                    return str("TTY");
                }
                return str("FILE");
            }
            return str("UNKNOWN");
        } else {
            if (std.c.isatty(@intCast(fd)) != 0) return str("TTY");
            if (comptime feat.fs_os) {
                if (FsFdTable.table.contains(fd)) return str("FILE");
            }
            if (comptime @hasDecl(std.c, "fstat") and @hasDecl(std.c, "Stat")) {
                var st: std.c.Stat = std.mem.zeroes(std.c.Stat);
                if (std.c.fstat(@intCast(fd), &st) == 0) {
                    const mode = b320: {
                        if (comptime @hasField(std.c.Stat, "mode")) break :b320 st.mode;
                        break :b320 st.st_mode;
                    };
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
        return Collection.make(false, &.{
            str("isTTY"),
            Callable.make(ttyIsTty, 1, 0x5042_0041, &.{}),
            str("guessHandleType"),
            Callable.make(ttyGuessHandleType, 1, 0x5042_0042, &.{}),
        });
    }

    fn bindingCaresWrap() V {
        const af_inet6: f64 = blk: {
            if (comptime builtin.os.tag == .windows) {
                break :blk 23;
            } else if (comptime builtin.os.tag == .macos) {
                break :blk 30;
            } else {
                break :blk 10;
            }
        };
        return Collection.make(
            false,
            &.{ str("AF_INET"), num(2), str("AF_INET6"), num(af_inet6), str("AF_UNSPEC"), num(0) },
        );
    }

    fn wrapCtor(frame: Frame) V {
        defer Builtins.release(frame.args);
        return Collection.make(false, &.{});
    }

    fn bindingWraps(name: []const u8) ?V {
        if (eq(u8, name, "process_wrap")) {
            return Collection.make(
                false,
                &.{ str("Process"), Callable.make(wrapCtor, 0, 0x5042_0050, &.{}) },
            );
        }
        if (eq(u8, name, "tcp_wrap")) {
            const c = makeNumObj(&.{
                .{ .name = "SOCKET", .val = 0 },
                .{ .name = "SERVER", .val = 1 },
                .{ .name = "UV_TCP_IPV6ONLY", .val = 1 },
            });
            return Collection.make(false, &.{
                str("TCP"),
                Callable.make(wrapCtor, 1, 0x5042_0051, &.{}),
                str("TCPConnectWrap"),
                Callable.make(wrapCtor, 0, 0x5042_0052, &.{}),
                str("constants"),
                c,
            });
        }
        if (eq(u8, name, "pipe_wrap")) {
            const c = makeNumObj(&.{
                .{ .name = "SOCKET", .val = 0 },
                .{ .name = "SERVER", .val = 1 },
                .{ .name = "IPC", .val = 2 },
            });
            return Collection.make(false, &.{
                str("Pipe"),
                Callable.make(wrapCtor, 1, 0x5042_0053, &.{}),
                str("PipeConnectWrap"),
                Callable.make(wrapCtor, 0, 0x5042_0054, &.{}),
                str("constants"),
                c,
            });
        }
        if (eq(u8, name, "http_parser")) {
            var m_items: [http_methods.len]V = undefined;
            for (http_methods, 0..) |m, i| m_items[i] = str(m);
            return Collection.make(false, &.{
                str("HTTPParser"),
                Callable.make(wrapCtor, 1, 0x5042_0055, &.{}),
                str("methods"),
                Collection.make(true, &m_items),
                str("kOnMessageBegin"),
                num(0),
                str("kOnHeaders"),
                num(1),
                str("kOnHeadersComplete"),
                num(2),
                str("kOnBody"),
                num(3),
                str("kOnMessageComplete"),
                num(4),
                str("kOnExecute"),
                num(5),
                str("kOnTimeout"),
                num(6),
            });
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
};
// @jex-rt:end
