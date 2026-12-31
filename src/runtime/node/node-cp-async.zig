// Native node:child_process async exec/execFile and detached/multi-FD spawn helpers.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const BufferBuiltin = _zls.BufferBuiltin;
const BufferEncoding = _zls.BufferEncoding;
const Builtins = _zls.Builtins;
const Callable = _zls.Callable;
const ChildProcessObj = _zls.ChildProcessObj;
const Collection = _zls.Collection;
const Flow = _zls.Flow;
const Frame = _zls.Frame;
const NodeChildProcess = _zls.NodeChildProcess;
const Objects = _zls.Objects;
const Pack = _zls.Pack;
const ProcessBuiltin = _zls.ProcessBuiltin;
const RtHelpers = _zls.RtHelpers;
const ShapeTable = _zls.ShapeTable;
const String = _zls.String;
const V = _zls.V;
const boolean = _zls.boolean;
const fail = _zls.fail;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var argv: []const [:0]const u8 = &.{};
var global_io: std.Io = undefined;
var pending: ?V = null;
// @jex-zls:end
pub const NodeCpAsync = struct {
    const eq = std.mem.eql;
    fn badType(msg: []const u8) V {
        return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", msg);
    }
    fn encodeEncTag(enc: ?BufferEncoding) V {
        return if (enc) |e| num(@floatFromInt(@intFromEnum(e))) else V.nil;
    }
    fn decodeEncTag(v: V) ?BufferEncoding {
        return if (!v.isNum()) null else @enumFromInt(@as(usize, @intFromFloat(v.asNum())));
    }
    fn parseExecEncoding(opts_v: V, ok: *bool) ?BufferEncoding {
        ok.* = true;
        if (opts_v.isUndef() or opts_v.isNil()) return .utf8;
        if (!opts_v.isCol() or opts_v.asCol().kind != .object) {
            _ = badType("The \"options\" argument must be of type object");
            ok.* = false;
            return null;
        }
        const slot = opts_v.asCol().lookup("encoding") orelse return .utf8;
        if (slot.*.isUndef() or slot.*.isNil()) return .utf8;
        if (slot.*.isStr() and std.ascii.eqlIgnoreCase(slot.asStr().bytes, "buffer")) return null;
        if (BufferBuiltin.parseEncoding(slot.*)) |enc| return enc;
        _ = Flow.throwError("TypeError", "Unknown encoding");
        ok.* = false;
        return null;
    }
    fn makeExecOptions(opts_v: V) V {
        var pack: Pack = .{};
        defer pack.free();
        var has_shell_str = false;
        if (opts_v.isCol() and opts_v.asCol().kind == .object) {
            opts_v.asCol().ensurePairs();
            const items = opts_v.asCol().items;
            var i: usize = 0;
            while (i < items.len) : (i += 2) {
                if (items[i].isStr() and eq(u8, items[i].asStr().bytes, "shell")) {
                    if (items[i + 1].isStr() and items[i + 1].asStr().bytes.len > 0) {
                        has_shell_str = true;
                        pack.field(items[i].read(), items[i + 1].read());
                    }
                    continue;
                }
                pack.field(items[i].read(), items[i + 1].read());
            }
        }
        if (!has_shell_str) pack.field(str("shell"), boolean(true));
        return Collection.make(false, pack.values.items);
    }
    fn formatEmpty(enc: ?BufferEncoding) V {
        return if (enc != null) str("") else BufferBuiltin.makeFromRaw(allocator.alloc(u8, 0) catch @panic("out of memory"), true);
    }
    fn concatChunks(arr_col: *Collection, enc: ?BufferEncoding) V {
        var total: usize = 0;
        for (arr_col.items) |item| total += item.asCol().data.bytes.?.len;
        const raw = allocator.alloc(u8, total) catch @panic("out of memory");
        var pos: usize = 0;
        for (arr_col.items) |item| {
            const slice = item.asCol().data.bytes.?.slice();
            @memcpy(raw[pos..][0..slice.len], slice);
            pos += slice.len;
        }
        if (enc) |e| {
            defer allocator.free(raw);
            return BufferBuiltin.decodeBytes(raw, e);
        }
        return BufferBuiltin.makeFromRaw(raw, true);
    }
    fn makeExecError(cmd: []const u8, code_v: V, sig_v: V) V {
        const msg = std.fmt.allocPrint(allocator, "Command failed: {s}", .{cmd}) catch @panic("out of memory");
        const err_v = Collection.make(false, &.{ str("name"), str("Error"), str("message"), String.adopt(msg), str("code"), code_v.read(), str("killed"), boolean(!sig_v.isNil() and !sig_v.isUndef()), str("signal"), sig_v.read(), str("cmd"), RtHelpers.makeStr(cmd) });
        err_v.asCol().is_error = true;
        return err_v;
    }
    fn onData(frame: Frame) V {
        defer frame.releaseExtra(1);
        const chunk = Builtins.arg(frame.args, 0);
        if (chunk.isCol() and chunk.asCol().kind == .bytes) {
            frame.env[0].asCol().pushItem(chunk);
        } else chunk.drop();
        return .undef;
    }
    fn onError(frame: Frame) V {
        defer frame.releaseExtra(1);
        const err_v = Builtins.arg(frame.args, 0);
        const done_col = frame.env[0].asCol();
        if (done_col.items[0].asBool()) {
            err_v.drop();
            return .undef;
        }
        done_col.items[0] = boolean(true);
        const enc = decodeEncTag(frame.env[2]);
        frame.env[1].asCall().call(&.{ err_v, formatEmpty(enc), formatEmpty(enc) }).drop();
        return .undef;
    }
    fn onClose(frame: Frame) V {
        defer frame.releaseExtra(2);
        const code_v = Builtins.arg(frame.args, 0);
        defer code_v.drop();
        const sig_v = Builtins.arg(frame.args, 1);
        defer sig_v.drop();
        const done_col = frame.env[0].asCol();
        if (done_col.items[0].asBool()) return .undef;
        done_col.items[0] = boolean(true);
        const enc = decodeEncTag(frame.env[2]);
        const failed = (!code_v.isNum() or code_v.asNum() != 0.0) or (!sig_v.isNil() and !sig_v.isUndef());
        const err_v: V = if (failed) makeExecError(frame.env[5].asStr().bytes, code_v, sig_v) else V.nil;
        frame.env[1].asCall().call(&.{ err_v, concatChunks(frame.env[3].asCol(), enc), concatChunks(frame.env[4].asCol(), enc) }).drop();
        return .undef;
    }
    fn attachCallback(cp_obj: *ChildProcessObj, cmd_v: V, cb_v: V, enc: ?BufferEncoding) void {
        const out_chunks = Collection.make(true, &.{});
        defer out_chunks.drop();
        const err_chunks = Collection.make(true, &.{});
        defer err_chunks.drop();
        const done_flag = Collection.make(true, &.{boolean(false)});
        defer done_flag.drop();
        const enc_v = encodeEncTag(enc);
        const on_stdout = Callable.make(onData, 1, 0, &.{out_chunks.read()});
        const on_stderr = Callable.make(onData, 1, 0, &.{err_chunks.read()});
        const on_error = Callable.make(onError, 1, 0, &.{ done_flag.read(), cb_v.read(), enc_v });
        const on_close = Callable.make(onClose, 2, 0, &.{ done_flag.read(), cb_v.read(), enc_v, out_chunks.read(), err_chunks.read(), cmd_v.read() });
        inline for (.{ .{ 1, on_stdout }, .{ 2, on_stderr } }) |p| {
            if (cp_obj.stdioCol(p[0])) |col| {
                col.data.child_stream.?.data_listeners.append(allocator, p[1]) catch @panic("out of memory");
                col.data.child_stream.?.flushBuffered();
            } else p[1].drop();
        }
        cp_obj.listeners[2].add(on_error, false);
        on_error.drop();
        cp_obj.listeners[1].add(on_close, false);
        on_close.drop();
    }
    fn checkCbArg(v: V, cb_out: *V) bool {
        if (v.isCall()) {
            cb_out.* = v;
            return true;
        }
        if (v.isUndef() or v.isNil()) return true;
        _ = badType("The \"callback\" argument must be of type function");
        return false;
    }
    fn exec(args: []const V) V {
        if (!use_arc) fail("child_process.exec requires ARC");
        defer Builtins.release(args);
        const cmd_v = Builtins.arg(args, 0);
        if (!cmd_v.isStr()) return badType("The \"command\" argument must be of type string");
        const a1 = Builtins.arg(args, 1);
        var opts_v: V = .undef;
        var cb_v: V = .undef;
        if (a1.isCall()) cb_v = a1 else {
            opts_v = a1;
            if (!checkCbArg(Builtins.arg(args, 2), &cb_v)) return .undef;
        }
        var enc_ok = true;
        const enc = parseExecEncoding(opts_v, &enc_ok);
        if (!enc_ok) return .undef;
        var spawn_args = [2]V{ cmd_v.read(), makeExecOptions(opts_v) };
        const cp_v = NodeChildProcess.spawn(&spawn_args);
        if (pending == null and cp_v.isCol() and cb_v.isCall()) attachCallback(cp_v.asCol().data.child_process.?, cmd_v, cb_v, enc);
        return cp_v;
    }
    fn execFile(args: []const V) V {
        if (!use_arc) fail("child_process.execFile requires ARC");
        defer Builtins.release(args);
        const file_v = Builtins.arg(args, 0);
        if (!file_v.isStr()) return badType("The \"file\" argument must be of type string");
        var idx: usize = 1;
        var args_v: V = .undef;
        var opts_v: V = .undef;
        var cb_v: V = .undef;
        const p1 = Builtins.arg(args, idx);
        if (p1.isCol() and p1.asCol().kind == .array) {
            args_v = p1;
            idx += 1;
        } else if ((p1.isUndef() or p1.isNil()) and args.len > idx + 1) idx += 1;
        const p2 = Builtins.arg(args, idx);
        if (p2.isCall()) cb_v = p2 else if ((p2.isCol() and p2.asCol().kind == .object) or p2.isUndef() or p2.isNil()) {
            if (p2.isCol()) opts_v = p2;
            if (!checkCbArg(Builtins.arg(args, idx + 1), &cb_v)) return .undef;
        } else return badType("The \"options\" argument must be of type object");
        var enc_ok = true;
        const enc = parseExecEncoding(opts_v, &enc_ok);
        if (!enc_ok) return .undef;
        var spawn_args = [3]V{ file_v.read(), args_v.read(), opts_v.read() };
        const cp_v = NodeChildProcess.spawn(&spawn_args);
        if (pending == null and cp_v.isCol() and cb_v.isCall()) attachCallback(cp_v.asCol().data.child_process.?, file_v, cb_v, enc);
        return cp_v;
    }
};
pub const CpSpawnExtra = struct {
    const builtin = @import("builtin");
    const is_windows = builtin.os.tag == .windows;
    const is_posix = !is_windows and builtin.os.tag != .wasi;
    const eq = std.mem.eql;
    const max_stdio: usize = 16;
    const StdioMode = enum(u8) { pipe, ignore, inherit, ipc };
    const ExtraHandle = if (is_windows) ?std.os.windows.HANDLE else if (is_posix) ?std.posix.fd_t else void;
    const SpawnResult = struct { child: std.process.Child, extras: [max_stdio]ExtraHandle = @splat(null_extra) };
    const null_extra: ExtraHandle = if (is_windows or is_posix) null else {};
    var pipe_seq: std.atomic.Value(u64) = .init(1);
    const Win = if (is_windows) struct {
        const W = std.os.windows;
        const SA = extern struct { nLength: u32, lpSecurityDescriptor: ?*anyopaque, bInheritHandle: i32 };
        const OV = extern struct { Internal: usize = 0, InternalHigh: usize = 0, Offset: u32 = 0, OffsetHigh: u32 = 0, hEvent: ?W.HANDLE = null };
        extern "kernel32" fn CreatePipe(r: *W.HANDLE, w: *W.HANDLE, sa: ?*SA, sz: u32) callconv(.winapi) i32;
        extern "kernel32" fn SetHandleInformation(h: W.HANDLE, mask: u32, flags: u32) callconv(.winapi) i32;
        extern "kernel32" fn CreateNamedPipeW(name: [*:0]const u16, open: u32, mode: u32, max_inst: u32, ob: u32, ib: u32, to: u32, sa: ?*SA) callconv(.winapi) W.HANDLE;
        extern "kernel32" fn CreateFileW(name: [*:0]const u16, acc: u32, sh: u32, sa: ?*SA, disp: u32, fl: u32, tmpl: ?W.HANDLE) callconv(.winapi) W.HANDLE;
        extern "kernel32" fn CreateEventW(sa: ?*anyopaque, man: i32, init: i32, name: ?[*:0]const u16) callconv(.winapi) ?W.HANDLE;
        extern "kernel32" fn ReadFile(h: W.HANDLE, buf: [*]u8, len: u32, n: ?*u32, ov: ?*OV) callconv(.winapi) i32;
        extern "kernel32" fn WriteFile(h: W.HANDLE, buf: [*]const u8, len: u32, n: ?*u32, ov: ?*OV) callconv(.winapi) i32;
        extern "kernel32" fn GetOverlappedResult(h: W.HANDLE, ov: *OV, n: *u32, wait: i32) callconv(.winapi) i32;
        extern "kernel32" fn CancelIoEx(h: W.HANDLE, ov: ?*OV) callconv(.winapi) i32;
        extern "kernel32" fn GetLastError() callconv(.winapi) u32;
        extern "kernel32" fn GetCurrentProcessId() callconv(.winapi) u32;
        extern "kernel32" fn GetStdHandle(which: u32) callconv(.winapi) ?W.HANDLE;
        extern "kernel32" fn CreateProcessW(app: ?[*:0]const u16, cmd: ?[*:0]u16, pa: ?*anyopaque, ta: ?*anyopaque, inh: i32, fl: u32, env: ?*anyopaque, cwd: ?[*:0]const u16, si: *W.STARTUPINFOW, pi: *W.PROCESS.INFORMATION) callconv(.winapi) i32;
    } else struct {};
    fn toStdIo(m: StdioMode) std.process.SpawnOptions.StdIo {
        return switch (m) {
            .pipe => .pipe,
            .ignore, .ipc => .ignore,
            .inherit => .inherit,
        };
    }
    fn parseOneStdio(v: V, idx: usize) ?StdioMode {
        if (v.isUndef() or v.isNil()) return if (idx < 3) .pipe else .ignore;
        if (v.isStr()) {
            if (eq(u8, v.asStr().bytes, "pipe") or eq(u8, v.asStr().bytes, "overlapped")) return .pipe;
            if (eq(u8, v.asStr().bytes, "ignore")) return .ignore;
            if (eq(u8, v.asStr().bytes, "inherit")) return .inherit;
            if (eq(u8, v.asStr().bytes, "ipc")) return .ipc;
            return null;
        }
        return if (v.isNum() and (v.asNum() == 0.0 or v.asNum() == 1.0 or v.asNum() == 2.0)) .inherit else null;
    }
    fn parseStdio(modes: *[max_stdio]StdioMode, len_out: *usize, has_opt: *bool, opts: *Collection) bool {
        const s = opts.lookup("stdio") orelse return true;
        if (s.*.isUndef() or s.*.isNil()) return true;
        has_opt.* = true;
        if (s.*.isStr()) {
            const m = parseOneStdio(s.*, 0) orelse return NodeChildProcess.badVal("Invalid stdio option");
            modes[0] = m;
            modes[1] = m;
            modes[2] = m;
            len_out.* = 3;
            return true;
        }
        if (!s.*.isCol() or s.asCol().kind != .array) return NodeChildProcess.badType("The \"options.stdio\" property must be a string or an array");
        const items = s.asCol().items;
        const n = @max(@as(usize, 3), @min(items.len, max_stdio));
        for (0..n) |i| modes[i] = parseOneStdio(if (i < items.len) items[i] else V.undef, i) orelse return NodeChildProcess.badVal("Invalid stdio entry");
        len_out.* = n;
        return true;
    }
    fn hasExtraPipes(modes: *const [max_stdio]StdioMode, stdio_len: usize) bool {
        for (3..stdio_len) |i| if (modes[i] == .pipe) return true;
        return false;
    }
    fn formatWinCmdLine(arena: std.mem.Allocator, args_list: []const []const u8) ![:0]u16 {
        var out: std.ArrayList(u8) = .empty;
        for (args_list, 0..) |arg, idx| {
            if (idx > 0) try out.append(arena, ' ');
            if (arg.len > 0 and std.mem.indexOfAny(u8, arg, " \t\"") == null) {
                try out.appendSlice(arena, arg);
                continue;
            }
            try out.append(arena, '"');
            var bs: usize = 0;
            for (arg) |ch| {
                if (ch == '\\') bs += 1 else {
                    try out.appendNTimes(arena, '\\', if (ch == '"') bs * 2 + 1 else bs);
                    try out.append(arena, ch);
                    bs = 0;
                }
            }
            try out.appendNTimes(arena, '\\', bs * 2);
            try out.append(arena, '"');
        }
        return std.unicode.wtf8ToWtf16LeAllocZ(arena, out.items);
    }
    fn spawnWindows(argv_list: []const []const u8, cwd: std.process.Child.Cwd, env_ptr: *const std.process.Environ.Map, modes: *const [max_stdio]StdioMode, stdio_len: usize, detached: bool) std.process.SpawnError!SpawnResult {
        if (comptime !is_windows) unreachable;
        const W = Win.W;
        var arena_st = std.heap.ArenaAllocator.init(allocator);
        defer arena_st.deinit();
        const arena = arena_st.allocator();
        const cmd_w = try formatWinCmdLine(arena, argv_list);
        const env_block = try env_ptr.createWindowsBlock(arena, .{});
        const cwd_w: ?[:0]u16 = if (cwd == .path) try std.unicode.wtf8ToWtf16LeAllocZ(arena, cwd.path) else null;
        var sa_inh = Win.SA{ .nLength = @sizeOf(Win.SA), .lpSecurityDescriptor = null, .bInheritHandle = 1 };
        const nul_w = try std.unicode.wtf8ToWtf16LeAllocZ(arena, "NUL");
        const nul_h = Win.CreateFileW(nul_w.ptr, 0xC0000000, 3, &sa_inh, 3, 0, null);
        if (nul_h == W.INVALID_HANDLE_VALUE) return error.SystemResources;
        defer W.CloseHandle(nul_h);
        var child_h: [max_stdio]W.HANDLE = @splat(W.INVALID_HANDLE_VALUE);
        var close_ch: [max_stdio]bool = @splat(false);
        defer for (0..stdio_len) |i| if (close_ch[i]) W.CloseHandle(child_h[i]);
        var res = SpawnResult{ .child = .{ .id = null, .thread_handle = undefined, .stdin = null, .stdout = null, .stderr = null, .request_resource_usage_statistics = false } };
        errdefer {
            if (res.child.stdin) |f| f.close(global_io);
            if (res.child.stdout) |f| f.close(global_io);
            if (res.child.stderr) |f| f.close(global_io);
            for (res.extras) |eh| if (eh) |h| W.CloseHandle(h);
        }
        const std_ids = [3]u32{ @bitCast(@as(i32, -10)), @bitCast(@as(i32, -11)), @bitCast(@as(i32, -12)) };
        for (0..3) |i| switch (modes[i]) {
            .pipe => {
                var r: W.HANDLE = undefined;
                var w: W.HANDLE = undefined;
                if (Win.CreatePipe(&r, &w, &sa_inh, 65536) == 0) return error.SystemResources;
                const ph = if (i == 0) w else r;
                _ = Win.SetHandleInformation(ph, 1, 0);
                child_h[i] = if (i == 0) r else w;
                close_ch[i] = true;
                const f = std.Io.File{ .handle = ph, .flags = .{ .nonblocking = false } };
                if (i == 0) res.child.stdin = f else if (i == 1) res.child.stdout = f else res.child.stderr = f;
            },
            .ignore, .ipc => child_h[i] = nul_h,
            .inherit => child_h[i] = Win.GetStdHandle(std_ids[i]) orelse nul_h,
        };
        var extra_any = false;
        for (3..stdio_len) |i| if (modes[i] == .pipe) {
            extra_any = true;
            var nb: [64]u8 = undefined;
            const pn = std.fmt.bufPrint(&nb, "\\\\.\\pipe\\jex-fd-{d}-{d}", .{ Win.GetCurrentProcessId(), pipe_seq.fetchAdd(1, .monotonic) }) catch unreachable;
            const pw = try std.unicode.wtf8ToWtf16LeAllocZ(arena, pn);
            const srv_h = Win.CreateNamedPipeW(pw.ptr, 0x40000003, 0, 1, 65536, 65536, 0, null);
            if (srv_h == W.INVALID_HANDLE_VALUE) return error.SystemResources;
            const cli_h = Win.CreateFileW(pw.ptr, 0xC0000000, 0, &sa_inh, 3, 0, null);
            if (cli_h == W.INVALID_HANDLE_VALUE) {
                W.CloseHandle(srv_h);
                return error.SystemResources;
            }
            res.extras[i] = srv_h;
            child_h[i] = cli_h;
            close_ch[i] = true;
        };
        var si: W.STARTUPINFOW = std.mem.zeroes(W.STARTUPINFOW);
        si.cb = @sizeOf(W.STARTUPINFOW);
        si.dwFlags = W.STARTF_USESTDHANDLES;
        si.hStdInput = child_h[0];
        si.hStdOutput = child_h[1];
        si.hStdError = child_h[2];
        if (extra_any) {
            const r2 = try arena.alloc(u8, 4 + stdio_len * (1 + @sizeOf(W.HANDLE)));
            @memset(r2, 0);
            std.mem.writeInt(u32, r2[0..4], @intCast(stdio_len), .little);
            for (0..stdio_len) |i| {
                r2[4 + i] = if (modes[i] == .pipe) 0x09 else if (i < 3) 0x01 else 0x00;
                std.mem.writeInt(usize, r2[4 + stdio_len + i * @sizeOf(W.HANDLE) ..][0..@sizeOf(W.HANDLE)], @intFromPtr(child_h[i]), .little);
            }
            si.cbReserved2 = @intCast(r2.len);
            si.lpReserved2 = &r2[0];
        }
        var pi: W.PROCESS.INFORMATION = undefined;
        const cflags: u32 = 0x00000400 | (if (detached) @as(u32, 0x00000208) else @as(u32, 0x08000000));
        if (Win.CreateProcessW(null, cmd_w.ptr, null, null, 1, cflags, @constCast(env_block.slice.ptr), if (cwd_w) |c| c.ptr else null, &si, &pi) == 0) {
            return switch (Win.GetLastError()) {
                2, 3, 123, 267 => error.FileNotFound,
                5, 193, 216 => error.AccessDenied,
                8, 14, 1455 => error.SystemResources,
                else => error.InvalidExe,
            };
        }
        res.child.id = pi.hProcess;
        res.child.thread_handle = pi.hThread;
        return res;
    }
    fn closeFd(fd: std.posix.fd_t) void {
        if (comptime !is_posix) unreachable;
        if (fd >= 0) _ = std.posix.system.close(fd);
    }
    fn posixChildBail(err_fd: std.posix.fd_t, e: std.posix.E) noreturn {
        if (comptime !is_posix) unreachable;
        var code: [4]u8 = undefined;
        std.mem.writeInt(u32, &code, @intFromEnum(e), .little);
        _ = std.posix.system.write(err_fd, &code, 4);
        if (comptime builtin.os.tag == .linux and !builtin.link_libc) std.os.linux.exit_group(127) else std.c._exit(127);
    }
    fn posixChildRun(p_fds: *[max_stdio]std.posix.fd_t, c_fds: *[max_stdio]std.posix.fd_t, modes: *const [max_stdio]StdioMode, stdio_len: usize, err_fd_in: std.posix.fd_t, detached: bool, cwd_z: ?[:0]u8, argv_z: [*:null]const ?[*:0]const u8, envp: [*:null]const ?[*:0]const u8, prog: []const u8, path_env: []const u8) noreturn {
        if (comptime !is_posix) unreachable;
        if (detached) {
            _ = if (comptime builtin.os.tag == .linux and !builtin.link_libc) std.os.linux.setsid() else std.c.setsid();
        }
        const min_safe: i32 = @intCast(max_stdio + 2);
        var err_fd = err_fd_in;
        if (err_fd < min_safe) {
            const mv = std.posix.system.fcntl(err_fd, std.posix.F.DUPFD_CLOEXEC, min_safe);
            if (std.posix.errno(mv) == .SUCCESS) {
                closeFd(err_fd);
                err_fd = @intCast(mv);
            }
        }
        for (0..stdio_len) |i| {
            closeFd(p_fds[i]);
            if (c_fds[i] >= 0 and c_fds[i] < min_safe) {
                const mv = std.posix.system.fcntl(c_fds[i], std.posix.F.DUPFD, min_safe);
                if (std.posix.errno(mv) == .SUCCESS) {
                    closeFd(c_fds[i]);
                    c_fds[i] = @intCast(mv);
                }
            }
        }
        const devnull = std.posix.system.open("/dev/null", .{ .ACCMODE = .RDWR }, @as(std.posix.mode_t, 0));
        for (0..stdio_len) |i| {
            const dst: std.posix.fd_t = @intCast(i);
            if (modes[i] == .pipe and c_fds[i] >= 0) {
                if (c_fds[i] != dst) {
                    _ = std.posix.system.dup2(c_fds[i], dst);
                    closeFd(c_fds[i]);
                }
            } else if ((modes[i] == .ignore or modes[i] == .ipc) and i < 3 and devnull >= 0) {
                _ = std.posix.system.dup2(@intCast(devnull), dst);
            }
        }
        if (devnull >= @as(isize, @intCast(stdio_len))) closeFd(@intCast(devnull));
        if (cwd_z) |cz| if (std.posix.errno(std.posix.system.chdir(cz.ptr)) != .SUCCESS) posixChildBail(err_fd, .NOENT);
        if (std.mem.indexOfScalar(u8, prog, '/') != null) posixChildBail(err_fd, std.posix.errno(std.posix.system.execve(argv_z[0].?, argv_z, envp)));
        var buf: [std.fs.max_path_bytes]u8 = undefined;
        var it = std.mem.splitScalar(u8, path_env, ':');
        var last_err: std.posix.E = .NOENT;
        while (it.next()) |dir| {
            const full = std.fmt.bufPrintZ(&buf, "{s}/{s}", .{ if (dir.len == 0) "." else dir, prog }) catch continue;
            const e = std.posix.errno(std.posix.system.execve(full.ptr, argv_z, envp));
            if (e != .NOENT and e != .NOTDIR) last_err = e;
        }
        posixChildBail(err_fd, last_err);
    }
    fn spawnPosix(argv_list: []const []const u8, cwd: std.process.Child.Cwd, env_ptr: *const std.process.Environ.Map, modes: *const [max_stdio]StdioMode, stdio_len: usize, detached: bool) std.process.SpawnError!SpawnResult {
        if (comptime !is_posix) unreachable;
        var arena_st = std.heap.ArenaAllocator.init(allocator);
        defer arena_st.deinit();
        const arena = arena_st.allocator();
        const argv_z = try arena.allocSentinel(?[*:0]const u8, argv_list.len, null);
        for (argv_list, 0..) |a, i| argv_z[i] = try arena.dupeZ(u8, a);
        const env_block = try env_ptr.createPosixBlock(arena, .{});
        const cwd_z: ?[:0]u8 = if (cwd == .path) try arena.dupeZ(u8, cwd.path) else null;
        var err_pipe: [2]std.posix.fd_t = undefined;
        if (std.posix.errno(std.posix.system.pipe(&err_pipe)) != .SUCCESS) return error.SystemResources;
        inline for (err_pipe) |fd| _ = std.posix.system.fcntl(fd, std.posix.F.SETFD, @as(u32, std.posix.FD_CLOEXEC));
        var p_fds: [max_stdio]std.posix.fd_t = @splat(-1);
        var c_fds: [max_stdio]std.posix.fd_t = @splat(-1);
        errdefer {
            inline for (err_pipe) |fd| closeFd(fd);
            for (0..stdio_len) |i| {
                closeFd(p_fds[i]);
                closeFd(c_fds[i]);
            }
        }
        for (0..stdio_len) |i| if (modes[i] == .pipe) {
            var pair: [2]std.posix.fd_t = undefined;
            const rc = if (i < 3) std.posix.system.pipe(&pair) else std.posix.system.socketpair(std.posix.AF.UNIX, std.posix.SOCK.STREAM, 0, &pair);
            if (std.posix.errno(rc) != .SUCCESS) return error.SystemResources;
            p_fds[i] = if (i == 0) pair[1] else pair[0];
            c_fds[i] = if (i == 0) pair[0] else pair[1];
            _ = std.posix.system.fcntl(p_fds[i], std.posix.F.SETFD, @as(u32, std.posix.FD_CLOEXEC));
        };
        const path_env = ProcessBuiltin.envMap().get("PATH") orelse "/usr/local/bin:/usr/bin:/bin";
        const frc = std.posix.system.fork();
        if (std.posix.errno(frc) != .SUCCESS) return error.SystemResources;
        if (frc == 0) posixChildRun(&p_fds, &c_fds, modes, stdio_len, err_pipe[1], detached, cwd_z, argv_z.ptr, @ptrCast(env_block.slice.ptr), argv_list[0], path_env);
        const pid: std.posix.pid_t = @intCast(frc);
        closeFd(err_pipe[1]);
        for (0..stdio_len) |i| {
            closeFd(c_fds[i]);
            c_fds[i] = -1;
        }
        var ebuf: [4]u8 = undefined;
        const rn = std.posix.system.read(err_pipe[0], &ebuf, 4);
        closeFd(err_pipe[0]);
        if (std.posix.errno(rn) == .SUCCESS and rn == 4) {
            for (0..stdio_len) |i| closeFd(p_fds[i]);
            var ch = std.process.Child{ .id = pid, .thread_handle = {}, .stdin = null, .stdout = null, .stderr = null, .request_resource_usage_statistics = false };
            _ = ch.wait(global_io) catch {};
            return switch (@as(std.posix.E, @enumFromInt(std.mem.readInt(u32, &ebuf, .little)))) {
                .ACCES, .PERM => error.AccessDenied,
                .NOMEM, .AGAIN => error.SystemResources,
                else => error.FileNotFound,
            };
        }
        var res = SpawnResult{ .child = .{ .id = pid, .thread_handle = {}, .stdin = if (p_fds[0] >= 0) .{ .handle = p_fds[0], .flags = .{ .nonblocking = false } } else null, .stdout = if (p_fds[1] >= 0) .{ .handle = p_fds[1], .flags = .{ .nonblocking = false } } else null, .stderr = if (p_fds[2] >= 0) .{ .handle = p_fds[2], .flags = .{ .nonblocking = false } } else null, .request_resource_usage_statistics = false } };
        for (3..stdio_len) |i| if (p_fds[i] >= 0) {
            res.extras[i] = p_fds[i];
        };
        return res;
    }
    fn spawn(argv_list: []const []const u8, cwd: std.process.Child.Cwd, env_ptr: *const std.process.Environ.Map, modes: *const [max_stdio]StdioMode, stdio_len: usize, detached: bool) std.process.SpawnError!SpawnResult {
        if (!detached and !hasExtraPipes(modes, stdio_len)) {
            return .{ .child = try std.process.spawn(global_io, .{ .argv = argv_list, .cwd = cwd, .environ_map = env_ptr, .stdin = toStdIo(modes[0]), .stdout = toStdIo(modes[1]), .stderr = toStdIo(modes[2]), .create_no_window = true }) };
        }
        if (comptime is_windows) return spawnWindows(argv_list, cwd, env_ptr, modes, stdio_len, detached);
        if (comptime is_posix) return spawnPosix(argv_list, cwd, env_ptr, modes, stdio_len, detached);
        return error.OperationUnsupported;
    }
    fn readExtra(h: ExtraHandle, buf: []u8) ?usize {
        if (comptime is_windows) {
            const fh = h orelse return null;
            const ev = Win.CreateEventW(null, 1, 0, null) orelse return null;
            defer Win.W.CloseHandle(ev);
            var ov = Win.OV{ .hEvent = ev };
            var n: u32 = 0;
            if (Win.ReadFile(fh, buf.ptr, @intCast(buf.len), &n, &ov) == 0 and (Win.GetLastError() != 997 or Win.GetOverlappedResult(fh, &ov, &n, 1) == 0)) return null;
            return if (n == 0) null else @intCast(n);
        } else if (comptime is_posix) {
            const fd = h orelse return null;
            while (true) {
                const rc = std.posix.system.read(fd, buf.ptr, buf.len);
                if (std.posix.errno(rc) == .INTR) continue;
                return if (std.posix.errno(rc) == .SUCCESS and rc > 0) @intCast(rc) else null;
            }
        } else return null;
    }
    fn writeExtra(h: ExtraHandle, bytes: []const u8) void {
        if (bytes.len == 0) return;
        if (comptime is_windows) {
            const fh = h orelse return;
            const ev = Win.CreateEventW(null, 1, 0, null) orelse return;
            defer Win.W.CloseHandle(ev);
            var off: usize = 0;
            while (off < bytes.len) {
                var ov = Win.OV{ .hEvent = ev };
                var n: u32 = 0;
                const chunk: u32 = @intCast(@min(bytes.len - off, @as(usize, 0x7fff_0000)));
                if (Win.WriteFile(fh, bytes[off..].ptr, chunk, &n, &ov) == 0 and (Win.GetLastError() != 997 or Win.GetOverlappedResult(fh, &ov, &n, 1) == 0)) return;
                if (n == 0) return;
                off += n;
            }
        } else if (comptime is_posix) {
            const fd = h orelse return;
            var off: usize = 0;
            while (off < bytes.len) {
                const rc = std.posix.system.write(fd, bytes[off..].ptr, bytes.len - off);
                if (std.posix.errno(rc) == .INTR) continue;
                if (std.posix.errno(rc) != .SUCCESS or rc <= 0) return;
                off += @intCast(rc);
            }
        }
    }
    fn endExtra(h: ExtraHandle) void {
        if (comptime is_posix) if (h) |fd| {
            _ = std.posix.system.shutdown(fd, std.posix.SHUT.WR);
        };
    }
    fn closeExtra(h: ExtraHandle) void {
        if (comptime is_windows) {
            if (h) |fh| {
                _ = Win.CancelIoEx(fh, null);
                Win.W.CloseHandle(fh);
            }
        } else if (comptime is_posix) if (h) |fd| {
            _ = std.posix.system.close(fd);
        };
    }
    fn mapErrCode(err: anyerror) []const u8 {
        return switch (err) {
            error.FileNotFound, error.NotDir, error.InvalidName => "ENOENT",
            error.AccessDenied, error.PermissionDenied, error.InvalidExe, error.IsDir => "EACCES",
            error.SystemResources, error.OutOfMemory => "ENOMEM",
            error.ProcessFdQuotaExceeded, error.SystemFdQuotaExceeded => "EMFILE",
            error.SymLinkLoop => "ELOOP",
            else => "EINVAL",
        };
    }
    fn parseEnvMap(col: *Collection) std.process.Environ.Map {
        var env_map = std.process.Environ.Map.init(allocator);
        var buf: [64]u8 = undefined;
        if (col.isDense()) {
            var kbuf: [ShapeTable.max_dense_props]V = undefined;
            const n = ShapeTable.fillKeys(col.shape_id, kbuf[0..col.items.len]);
            for (0..n) |i| {
                const key = kbuf[i].asStr().bytes;
                const ev = col.items[i];
                if (!ev.isUndef() and !ev.isCol() and !ev.isCall() and std.process.Environ.Map.validateKeyForPut(key)) env_map.put(key, Builtins.asText(ev, &buf)) catch @panic("out of memory");
            }
            return env_map;
        }
        const order = Objects.ownIndices(col.items);
        defer allocator.free(order);
        for (order) |pos| {
            const key = col.items[pos].asStr().bytes;
            const ev = col.items[pos + 1];
            if (!ev.isUndef() and !ev.isCol() and !ev.isCall() and std.process.Environ.Map.validateKeyForPut(key)) env_map.put(key, Builtins.asText(ev, &buf)) catch @panic("out of memory");
        }
        return env_map;
    }
    fn writeStdinWorker(file: std.Io.File, bytes: []const u8) void {
        defer file.close(global_io);
        file.writeStreamingAll(global_io, bytes) catch {};
    }
    fn formatOutput(bytes: []const u8, enc: ?BufferEncoding) V {
        return if (enc) |e| BufferBuiltin.decodeBytes(bytes, e) else BufferBuiltin.makeFromRaw(allocator.dupe(u8, bytes) catch @panic("out of memory"), true);
    }
};
