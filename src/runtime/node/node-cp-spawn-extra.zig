// Native node:child_process cross-platform spawn helpers (CpSpawnExtra).
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const Collection = _zls.Collection;
const CpSpawnIo = _zls.CpSpawnIo;
const CpSpawnPosix = _zls.CpSpawnPosix;
const NodeChildProcess = _zls.NodeChildProcess;
const V = _zls.V;
var allocator: std.mem.Allocator = undefined;
var argv: []const [:0]const u8 = &.{};
var global_io: std.Io = undefined;
// @jex-zls:end

pub const CpSpawnExtra = struct {
    const builtin = @import("builtin");
    const is_windows = builtin.os.tag == .windows;
    const is_posix = !is_windows and builtin.os.tag != .wasi;
    const eq = std.mem.eql;
    const max_stdio: usize = 16;

    const StdioMode = enum(u8) { pipe, ignore, inherit, ipc };
    const ExtraHandle = if (is_windows)
        ?std.os.windows.HANDLE
    else if (is_posix)
        ?std.posix.fd_t
    else
        void;

    const SpawnResult = struct {
        child: std.process.Child,
        extras: [max_stdio]ExtraHandle = @splat(null_extra),
    };

    const null_extra: ExtraHandle = if (is_windows or is_posix) null else {};
    var pipe_seq: std.atomic.Value(u64) = .init(1);
    const Win = if (is_windows) struct {
        const W = std.os.windows;

        const SA = extern struct {
            nLength: u32,
            lpSecurityDescriptor: ?*anyopaque,
            bInheritHandle: i32,
        };

        const OV = extern struct {
            Internal: usize = 0,
            InternalHigh: usize = 0,
            Offset: u32 = 0,
            OffsetHigh: u32 = 0,
            hEvent: ?W.HANDLE = null,
        };
        extern "kernel32" fn CreatePipe(
            r: *W.HANDLE,
            w: *W.HANDLE,
            sa: ?*SA,
            sz: u32,
        ) callconv(.winapi) i32;
        extern "kernel32" fn SetHandleInformation(h: W.HANDLE, mask: u32, flags: u32) callconv(.winapi) i32;
        extern "kernel32" fn CreateNamedPipeW(
            name: [*:0]const u16,
            open: u32,
            mode: u32,
            max_inst: u32,
            ob: u32,
            ib: u32,
            to: u32,
            sa: ?*SA,
        ) callconv(.winapi) W.HANDLE;
        extern "kernel32" fn CreateFileW(
            name: [*:0]const u16,
            acc: u32,
            sh: u32,
            sa: ?*SA,
            disp: u32,
            fl: u32,
            tmpl: ?W.HANDLE,
        ) callconv(.winapi) W.HANDLE;
        extern "kernel32" fn CreateEventW(
            sa: ?*anyopaque,
            man: i32,
            init: i32,
            name: ?[*:0]const u16,
        ) callconv(.winapi) ?W.HANDLE;
        extern "kernel32" fn ReadFile(
            h: W.HANDLE,
            buf: [*]u8,
            len: u32,
            n: ?*u32,
            ov: ?*OV,
        ) callconv(.winapi) i32;
        extern "kernel32" fn WriteFile(
            h: W.HANDLE,
            buf: [*]const u8,
            len: u32,
            n: ?*u32,
            ov: ?*OV,
        ) callconv(.winapi) i32;
        extern "kernel32" fn GetOverlappedResult(h: W.HANDLE, ov: *OV, n: *u32, wait: i32) callconv(.winapi) i32;
        extern "kernel32" fn CancelIoEx(h: W.HANDLE, ov: ?*OV) callconv(.winapi) i32;
        extern "kernel32" fn GetLastError() callconv(.winapi) u32;
        extern "kernel32" fn GetCurrentProcessId() callconv(.winapi) u32;
        extern "kernel32" fn GetStdHandle(which: u32) callconv(.winapi) ?W.HANDLE;
        extern "kernel32" fn CreateProcessW(
            app: ?[*:0]const u16,
            cmd: ?[*:0]u16,
            pa: ?*anyopaque,
            ta: ?*anyopaque,
            inh: i32,
            fl: u32,
            env: ?*anyopaque,
            cwd: ?[*:0]const u16,
            si: *W.STARTUPINFOW,
            pi: *W.PROCESS.INFORMATION,
        ) callconv(.winapi) i32;
    } else struct {};

    fn toStdIo(m: StdioMode) std.process.SpawnOptions.StdIo {
        return switch (m) {
            .pipe => .pipe,
            .ignore, .ipc => .ignore,
            .inherit => .inherit,
        };
    }

    fn parseOneStdio(v: V, idx: usize) ?StdioMode {
        if (v.isUndef() or v.isNil()) {
            if (idx < 3) return .pipe;
            return .ignore;
        }

        if (v.isStr()) {
            if (eq(u8, v.asStr().bytes, "pipe") or eq(u8, v.asStr().bytes, "overlapped")) {
                return .pipe;
            }
            if (eq(u8, v.asStr().bytes, "ignore")) return .ignore;
            if (eq(u8, v.asStr().bytes, "inherit")) return .inherit;
            if (eq(u8, v.asStr().bytes, "ipc")) return .ipc;
            return null;
        }

        if (v.isNum() and (v.asNum() == 0.0 or v.asNum() == 1.0 or v.asNum() == 2.0)) {
            return .inherit;
        }

        return null;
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

        if (!s.*.isCol() or s.asCol().kind != .array) {
            return NodeChildProcess.badType(
                "The \"options.stdio\" property must be a string or an array",
            );
        }

        const items = s.asCol().items;
        const n = @max(@as(usize, 3), @min(items.len, max_stdio));
        for (0..n) |i| {
            const item = if (i < items.len) items[i] else V.undef;
            modes[i] = parseOneStdio(item, i) orelse {
                return NodeChildProcess.badVal("Invalid stdio entry");
            };
        }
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
                    const bs_n = if (ch == '"') bs * 2 + 1 else bs;
                    try out.appendNTimes(arena, '\\', bs_n);
                    try out.append(arena, ch);
                    bs = 0;
                }
            }
            try out.appendNTimes(arena, '\\', bs * 2);
            try out.append(arena, '"');
        }

        return std.unicode.wtf8ToWtf16LeAllocZ(arena, out.items);
    }

    fn spawnWindows(
        argv_list: []const []const u8,
        cwd: std.process.Child.Cwd,
        env_ptr: *const std.process.Environ.Map,
        modes: *const [max_stdio]StdioMode,
        stdio_len: usize,
        detached: bool,
    ) std.process.SpawnError!SpawnResult {
        if (comptime !is_windows) unreachable;
        const W = Win.W;
        var arena_st = std.heap.ArenaAllocator.init(allocator);
        defer arena_st.deinit();
        const arena = arena_st.allocator();
        const cmd_w = try formatWinCmdLine(arena, argv_list);
        const env_block = try env_ptr.createWindowsBlock(arena, .{});
        const cwd_w: ?[:0]u16 = if (cwd == .path)
            try std.unicode.wtf8ToWtf16LeAllocZ(arena, cwd.path)
        else
            null;
        var sa_inh = Win.SA{
            .nLength = @sizeOf(Win.SA),
            .lpSecurityDescriptor = null,
            .bInheritHandle = 1,
        };

        const nul_w = try std.unicode.wtf8ToWtf16LeAllocZ(arena, "NUL");
        const nul_h = Win.CreateFileW(nul_w.ptr, 0xC0000000, 3, &sa_inh, 3, 0, null);

        if (nul_h == W.INVALID_HANDLE_VALUE) return error.SystemResources;
        defer W.CloseHandle(nul_h);
        var child_h: [max_stdio]W.HANDLE = @splat(W.INVALID_HANDLE_VALUE);
        var close_ch: [max_stdio]bool = @splat(false);
        defer for (0..stdio_len) |i| if (close_ch[i]) W.CloseHandle(child_h[i]);
        var res = SpawnResult{
            .child = .{
                .id = null,
                .thread_handle = undefined,
                .stdin = null,
                .stdout = null,
                .stderr = null,
                .request_resource_usage_statistics = false,
            },
        };
        errdefer {
            if (res.child.stdin) |f| f.close(global_io);
            if (res.child.stdout) |f| f.close(global_io);
            if (res.child.stderr) |f| f.close(global_io);
            for (res.extras) |eh| if (eh) |h| W.CloseHandle(h);
        }

        const std_ids = [3]u32{
            @bitCast(@as(i32, -10)),
            @bitCast(@as(i32, -11)),
            @bitCast(@as(i32, -12)),
        };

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
                if (i == 0) {
                    res.child.stdin = f;
                } else if (i == 1) {
                    res.child.stdout = f;
                } else {
                    res.child.stderr = f;
                }
            },
            .ignore, .ipc => child_h[i] = nul_h,
            .inherit => child_h[i] = Win.GetStdHandle(std_ids[i]) orelse nul_h,
        };

        var extra_any = false;

        for (3..stdio_len) |i| if (modes[i] == .pipe) {
            extra_any = true;
            var nb: [64]u8 = undefined;
            const pid = Win.GetCurrentProcessId();
            const seq = pipe_seq.fetchAdd(1, .monotonic);
            const pn = std.fmt.bufPrint(&nb, "\\\\.\\pipe\\jex-fd-{d}-{d}", .{ pid, seq }) catch unreachable;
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
                r2[4 + i] = blk: {
                    if (modes[i] == .pipe) break :blk 0x09;
                    if (i < 3) break :blk 0x01;
                    break :blk 0x00;
                };
                const h_off = 4 + stdio_len + i * @sizeOf(W.HANDLE);
                std.mem.writeInt(usize, r2[h_off..][0..@sizeOf(W.HANDLE)], @intFromPtr(child_h[i]), .little);
            }
            si.cbReserved2 = @intCast(r2.len);
            si.lpReserved2 = &r2[0];
        }

        var pi: W.PROCESS.INFORMATION = undefined;
        const cflags: u32 = 0x00000400 |
            (if (detached) @as(u32, 0x00000208) else @as(u32, 0x08000000));

        const cwd_ptr = if (cwd_w) |c| c.ptr else null;
        const env_ptr_raw = @constCast(env_block.slice.ptr);
        if (Win.CreateProcessW(null, cmd_w.ptr, null, null, 1, cflags, env_ptr_raw, cwd_ptr, &si, &pi) == 0) {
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

    const closeFd = CpSpawnPosix.closeFd;
    const posixChildBail = CpSpawnPosix.posixChildBail;
    const posixChildRun = CpSpawnPosix.posixChildRun;
    const spawnPosix = CpSpawnPosix.spawnPosix;

    fn spawn(
        argv_list: []const []const u8,
        cwd: std.process.Child.Cwd,
        env_ptr: *const std.process.Environ.Map,
        modes: *const [max_stdio]StdioMode,
        stdio_len: usize,
        detached: bool,
    ) std.process.SpawnError!SpawnResult {
        if (!detached and !hasExtraPipes(modes, stdio_len)) {
            return .{
                .child = try std.process.spawn(global_io, .{
                    .argv = argv_list,
                    .cwd = cwd,
                    .environ_map = env_ptr,
                    .stdin = toStdIo(modes[0]),
                    .stdout = toStdIo(modes[1]),
                    .stderr = toStdIo(modes[2]),
                    .create_no_window = true,
                }),
            };
        }

        if (comptime is_windows) {
            return spawnWindows(argv_list, cwd, env_ptr, modes, stdio_len, detached);
        }

        if (comptime is_posix) {
            return spawnPosix(argv_list, cwd, env_ptr, modes, stdio_len, detached);
        }

        return error.OperationUnsupported;
    }

    const readExtra = CpSpawnIo.readExtra;
    const writeExtra = CpSpawnIo.writeExtra;
    const endExtra = CpSpawnIo.endExtra;
    const closeExtra = CpSpawnIo.closeExtra;
    const mapErrCode = CpSpawnIo.mapErrCode;
    const parseEnvMap = CpSpawnIo.parseEnvMap;
    const writeStdinWorker = CpSpawnIo.writeStdinWorker;
    const formatOutput = CpSpawnIo.formatOutput;
};
