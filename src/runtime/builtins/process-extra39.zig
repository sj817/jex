// Stage 11 process additions: uncaughtExceptionCaptureCallback, loadEnvFile, kill, umask, abort, activeResources, allowedEnvFlags.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const feat = _zls.feat;
const Builtins = _zls.Builtins;
const Callable = _zls.Callable;
const ChildProcessRuntime = _zls.ChildProcessRuntime;
const Collection = _zls.Collection;
const CollectionOps = _zls.CollectionOps;
const EventLoop = _zls.EventLoop;
const Frame = _zls.Frame;
const NodeFs = _zls.NodeFs;
const NumberBuiltin = _zls.NumberBuiltin;
const Pack = _zls.Pack;
const ProcessBuiltin = _zls.ProcessBuiltin;
const ProcessEvents = _zls.ProcessEvents;
const ProcessExtra = _zls.ProcessExtra;
const ProcessMore = _zls.ProcessMore;
const ProcessStdin = _zls.ProcessStdin;
const RtHelpers = _zls.RtHelpers;
const String = _zls.String;
const V = _zls.V;
const boolean = _zls.boolean;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var global_io: std.Io = undefined;
var output: *std.Io.Writer = undefined;
var pending: ?V = null;
// @jex-zls:end
pub const ProcessExtra39 = struct {
    const builtin = @import("builtin");
    const eq = std.mem.eql;

    const WinProc39 = if (builtin.os.tag == .windows) struct {
        const PROCESS_TERMINATE: u32 = 0x0001;
        const PROCESS_QUERY_LIMITED_INFORMATION: u32 = 0x1000;
        const STILL_ACTIVE: u32 = 259;

        extern "kernel32" fn OpenProcess(dwDesiredAccess: u32, bInheritHandle: i32, dwProcessId: u32) callconv(.winapi) ?*anyopaque;
        extern "kernel32" fn TerminateProcess(hProcess: *anyopaque, uExitCode: u32) callconv(.winapi) i32;
        extern "kernel32" fn GetExitCodeProcess(hProcess: *anyopaque, lpExitCode: *u32) callconv(.winapi) i32;
        extern "kernel32" fn CloseHandle(hObject: *anyopaque) callconv(.winapi) i32;
        extern "kernel32" fn GetLastError() callconv(.winapi) u32;
    } else struct {};

    const SigRow = struct { name: []const u8, num: i32 };
    const sig_table = [_]SigRow{
        .{ .name = "0", .num = 0 },         .{ .name = "SIGHUP", .num = 1 },
        .{ .name = "SIGINT", .num = 2 },    .{ .name = "SIGQUIT", .num = 3 },
        .{ .name = "SIGILL", .num = 4 },    .{ .name = "SIGTRAP", .num = 5 },
        .{ .name = "SIGABRT", .num = 6 },   .{ .name = "SIGIOT", .num = 6 },
        .{ .name = "SIGBUS", .num = 7 },    .{ .name = "SIGFPE", .num = 8 },
        .{ .name = "SIGKILL", .num = 9 },   .{ .name = "SIGUSR1", .num = 10 },
        .{ .name = "SIGSEGV", .num = 11 },  .{ .name = "SIGUSR2", .num = 12 },
        .{ .name = "SIGPIPE", .num = 13 },  .{ .name = "SIGALRM", .num = 14 },
        .{ .name = "SIGTERM", .num = 15 },  .{ .name = "SIGCHLD", .num = 17 },
        .{ .name = "SIGCONT", .num = 18 },  .{ .name = "SIGSTOP", .num = 19 },
        .{ .name = "SIGTSTP", .num = 20 },  .{ .name = "SIGBREAK", .num = 21 },
        .{ .name = "SIGWINCH", .num = 28 },
    };

    const allowed_env_flags = [_][]const u8{
        "--conditions",
        "-C",
        "--cpu-prof",
        "--cpu-prof-dir",
        "--cpu-prof-interval",
        "--cpu-prof-name",
        "--diagnostic-dir",
        "--disable-proto",
        "--dns-result-order",
        "--enable-fips",
        "--enable-source-maps",
        "--env-file",
        "--env-file-if-exists",
        "--experimental-default-type",
        "--experimental-import-meta-resolve",
        "--experimental-loader",
        "--experimental-network-inspection",
        "--experimental-permission",
        "--experimental-sea-config",
        "--experimental-strip-types",
        "--experimental-transform-types",
        "--experimental-vm-modules",
        "--experimental-wasm-modules",
        "--experimental-webstorage",
        "--force-context-aware",
        "--force-fips",
        "--frozen-intrinsics",
        "--heap-prof",
        "--heap-prof-dir",
        "--heap-prof-interval",
        "--heap-prof-name",
        "--heapsnapshot-near-heap-limit",
        "--heapsnapshot-signal",
        "--http-max-http-header-size",
        "--icu-data-dir",
        "--import",
        "--input-type",
        "--insecure-http-parser",
        "--inspect",
        "--inspect-brk",
        "--inspect-port",
        "--inspect-publish-uid",
        "--inspect-wait",
        "--max-http-header-size",
        "--max-old-space-size",
        "--max-semi-space-size",
        "--network-family-autoselection-attempt-timeout",
        "--no-addons",
        "--no-deprecation",
        "--no-experimental-detect-module",
        "--no-experimental-fetch",
        "--no-experimental-global-navigator",
        "--no-experimental-global-webcrypto",
        "--no-experimental-repl-await",
        "--no-experimental-require-module",
        "--no-experimental-strip-types",
        "--no-experimental-websocket",
        "--no-extra-info-on-fatal-exception",
        "--no-force-async-hooks-checks",
        "--no-global-search-paths",
        "--no-network-family-autoselection",
        "--no-warnings",
        "--openssl-config",
        "--openssl-legacy-provider",
        "--openssl-shared-config",
        "--pending-deprecation",
        "--preserve-symlinks",
        "--preserve-symlinks-main",
        "--redirect-warnings",
        "--report-compact",
        "--report-dir",
        "--report-directory",
        "--report-filename",
        "--report-on-fatalerror",
        "--report-on-signal",
        "--report-signal",
        "--report-uncaught-exception",
        "--require",
        "-r",
        "--secure-heap",
        "--secure-heap-min",
        "--stack-trace-limit",
        "--test-name-pattern",
        "--test-reporter",
        "--test-reporter-destination",
        "--test-shard",
        "--throw-deprecation",
        "--title",
        "--tls-cipher-list",
        "--tls-keylog",
        "--tls-max-v1.2",
        "--tls-max-v1.3",
        "--tls-min-v1.0",
        "--tls-min-v1.1",
        "--tls-min-v1.2",
        "--tls-min-v1.3",
        "--trace-deprecation",
        "--trace-event-categories",
        "--trace-event-file-pattern",
        "--trace-exit",
        "--trace-sigint",
        "--trace-sync-io",
        "--trace-tls",
        "--trace-uncaught",
        "--trace-warnings",
        "--track-heap-objects",
        "--unhandled-rejections",
        "--use-bundled-ca",
        "--use-largepages",
        "--use-openssl-ca",
        "--use-system-ca",
        "--v8-pool-size",
        "--watch-preserve-output",
        "--zero-fill-buffers",
    };

    var uncaught_capture_cb: V = .undef;
    var current_umask: u32 = if (builtin.os.tag == .windows) 0 else 0o022;

    fn cleanup() void {
        uncaught_capture_cb.drop();
        uncaught_capture_cb = .undef;
        ProcessStdin.cleanup();
    }

    fn setUncaughtExceptionCaptureCallback(args: []const V) V {
        defer Builtins.release(args);
        const fn_v = Builtins.arg(args, 0);
        if (fn_v.isNil() or fn_v.isUndef()) {
            uncaught_capture_cb.replace(.undef);
            return .undef;
        }
        if (!fn_v.isCall()) {
            return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"fn\" argument must be of type function or null");
        }
        if (uncaught_capture_cb.isCall()) {
            return RtHelpers.throwCodeError("Error", "ERR_UNCAUGHT_EXCEPTION_CAPTURE_ALREADY_SET", "process.setUncaughtExceptionCaptureCallback() was called while a capture callback was already active");
        }
        uncaught_capture_cb.replace(fn_v.read());
        return .undef;
    }

    fn hasUncaughtExceptionCaptureCallback(args: []const V) V {
        defer Builtins.release(args);
        return boolean(uncaught_capture_cb.isCall());
    }

    fn tryHandleUncaught(err: V) bool {
        if (!uncaught_capture_cb.isCall()) return false;
        const cb = uncaught_capture_cb.read();
        defer cb.drop();
        cb.asCall().call(&.{err.read()}).drop();
        return pending == null;
    }

    fn throwOpenError(err: anyerror, path: []const u8) V {
        if (comptime feat.fs_os) return NodeFs.throwFsError(err, "open", path);
        const code: []const u8 = switch (err) {
            error.FileNotFound => "ENOENT",
            error.AccessDenied, error.PermissionDenied => "EACCES",
            error.IsDir => "EISDIR",
            else => "EIO",
        };
        const msg = std.fmt.allocPrint(allocator, "{s}: open '{s}'", .{ code, path }) catch @panic("out of memory");
        const value = Collection.make(false, &.{
            str("name"),    str("Error"),
            str("message"), String.adopt(msg),
            str("code"),    str(code),
            str("path"),    RtHelpers.makeStr(path),
        });
        value.asCol().is_error = true;
        pending = value;
        return .undef;
    }

    fn parseQuotedEnvVal(s: []const u8, pos: *usize, quote: u8) ?[]u8 {
        var idx = pos.* + 1;
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(allocator);
        while (idx < s.len) {
            if (quote == '"' and s[idx] == '\\' and idx + 1 < s.len) {
                const next = s[idx + 1];
                const esc: ?u8 = if (next == 'n') '\n' else if (next == 'r') '\r' else if (next == 't') '\t' else if (next == '"' or next == '\\') next else null;
                if (esc) |ch| out.append(allocator, ch) catch @panic("out of memory") else out.appendSlice(allocator, &.{ '\\', next }) catch @panic("out of memory");
                idx += 2;
                continue;
            }
            if (s[idx] == quote) {
                idx += 1;
                while (idx < s.len and s[idx] != '\n') idx += 1;
                if (idx < s.len and s[idx] == '\n') idx += 1;
                pos.* = idx;
                return out.toOwnedSlice(allocator) catch @panic("out of memory");
            }
            out.append(allocator, s[idx]) catch @panic("out of memory");
            idx += 1;
        }
        return null;
    }

    fn parseUnquotedEnvVal(s: []const u8, pos: *usize) []u8 {
        const start = pos.*;
        var line_end = start;
        while (line_end < s.len and s[line_end] != '\n') line_end += 1;
        var raw = s[start..line_end];
        if (raw.len > 0 and raw[raw.len - 1] == '\r') raw = raw[0 .. raw.len - 1];
        if (std.mem.indexOfScalar(u8, raw, '#')) |hash_pos| raw = raw[0..hash_pos];
        pos.* = if (line_end < s.len) line_end + 1 else s.len;
        return allocator.dupe(u8, std.mem.trim(u8, raw, " \t\r")) catch @panic("out of memory");
    }

    fn parseEnvContentInto(s_raw: []const u8, parsed: *std.StringHashMapUnmanaged([]u8)) void {
        const s = if (std.mem.startsWith(u8, s_raw, "\xEF\xBB\xBF")) s_raw[3..] else s_raw;
        var i: usize = 0;
        while (i < s.len) {
            while (i < s.len and (s[i] == ' ' or s[i] == '\t' or s[i] == '\r' or s[i] == '\n')) i += 1;
            if (i >= s.len) break;
            if (s[i] == '#') {
                while (i < s.len and s[i] != '\n') i += 1;
                continue;
            }
            if (std.mem.startsWith(u8, s[i..], "export") and i + 6 < s.len and (s[i + 6] == ' ' or s[i + 6] == '\t')) {
                i += 6;
                while (i < s.len and (s[i] == ' ' or s[i] == '\t')) i += 1;
            }
            const key_start = i;
            while (i < s.len and s[i] != '=' and s[i] != '\n' and s[i] != '\r') i += 1;
            if (i >= s.len or s[i] != '=') {
                while (i < s.len and s[i] != '\n') i += 1;
                continue;
            }
            const key = std.mem.trim(u8, s[key_start..i], " \t");
            i += 1;
            while (i < s.len and (s[i] == ' ' or s[i] == '\t')) i += 1;
            if (key.len == 0) {
                while (i < s.len and s[i] != '\n') i += 1;
                continue;
            }
            const val_bytes: []u8 = if (i < s.len and (s[i] == '"' or s[i] == '\'' or s[i] == '`'))
                (parseQuotedEnvVal(s, &i, s[i]) orelse parseUnquotedEnvVal(s, &i))
            else
                parseUnquotedEnvVal(s, &i);
            const gop = parsed.getOrPut(allocator, key) catch @panic("out of memory");
            if (gop.found_existing) allocator.free(gop.value_ptr.*);
            gop.value_ptr.* = val_bytes;
        }
    }

    fn loadEnvFile(args: []const V) V {
        defer Builtins.release(args);
        const a0 = Builtins.arg(args, 0);
        var path: []const u8 = ".env";
        if (!a0.isUndef() and !a0.isNil()) {
            if (a0.isStr()) {
                path = a0.asStr().bytes;
            } else if ((comptime feat.binary) and a0.isCol() and a0.asCol().kind == .bytes) {
                path = a0.asCol().data.bytes.?.slice();
            } else {
                return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"path\" argument must be of type string or an instance of Buffer or URL");
            }
        }
        const bytes = std.Io.Dir.cwd().readFileAlloc(global_io, path, allocator, .limited(64 * 1024 * 1024)) catch |err|
            return throwOpenError(err, path);
        defer allocator.free(bytes);
        var parsed: std.StringHashMapUnmanaged([]u8) = .empty;
        defer {
            var it = parsed.valueIterator();
            while (it.next()) |vp| allocator.free(vp.*);
            parsed.deinit(allocator);
        }
        parseEnvContentInto(bytes, &parsed);
        var it = parsed.iterator();
        while (it.next()) |kv| {
            if (ProcessBuiltin.envMap().get(kv.key_ptr.*) == null) {
                ProcessBuiltin.envMap().put(kv.key_ptr.*, kv.value_ptr.*) catch @panic("out of memory");
                ProcessBuiltin.invalidateEnvCache();
            }
        }
        return .undef;
    }

    fn parseKillSignal(sig_v: V) ?i32 {
        if (sig_v.isUndef()) return 15;
        if (sig_v.isNum()) {
            if (!std.math.isFinite(sig_v.asNum()) or @trunc(sig_v.asNum()) != sig_v.asNum() or sig_v.asNum() < 0.0 or sig_v.asNum() > 64.0) {
                _ = RtHelpers.throwCodeError("TypeError", "ERR_UNKNOWN_SIGNAL", "Unknown signal");
                return null;
            }
            return @intFromFloat(sig_v.asNum());
        }
        if (sig_v.isStr()) {
            for (sig_table) |row| if (eq(u8, sig_v.asStr().bytes, row.name)) return row.num;
            _ = RtHelpers.throwCodeError("TypeError", "ERR_UNKNOWN_SIGNAL", "Unknown signal");
            return null;
        }
        _ = RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"signal\" argument must be of type string or number");
        return null;
    }

    fn killWin(pid: i32, sig: i32) V {
        if (pid <= 0) return RtHelpers.throwCodeError("Error", "ESRCH", "kill ESRCH");
        const upid: u32 = @intCast(pid);
        if (sig == 0) {
            const handle = WinProc39.OpenProcess(WinProc39.PROCESS_QUERY_LIMITED_INFORMATION, 0, upid) orelse {
                const code = WinProc39.GetLastError();
                return RtHelpers.throwCodeError("Error", if (code == 5) "EPERM" else "ESRCH", if (code == 5) "kill EPERM" else "kill ESRCH");
            };
            defer _ = WinProc39.CloseHandle(handle);
            var exit_code: u32 = 0;
            if (WinProc39.GetExitCodeProcess(handle, &exit_code) != 0 and exit_code != WinProc39.STILL_ACTIVE) {
                return RtHelpers.throwCodeError("Error", "ESRCH", "kill ESRCH");
            }
            return boolean(true);
        }
        const handle = WinProc39.OpenProcess(WinProc39.PROCESS_TERMINATE, 0, upid) orelse {
            const code = WinProc39.GetLastError();
            return RtHelpers.throwCodeError("Error", if (code == 5) "EPERM" else "ESRCH", if (code == 5) "kill EPERM" else "kill ESRCH");
        };
        defer _ = WinProc39.CloseHandle(handle);
        if (WinProc39.TerminateProcess(handle, 1) == 0) {
            return RtHelpers.throwCodeError("Error", "EPERM", "kill EPERM");
        }
        return boolean(true);
    }

    fn kill(args: []const V) V {
        defer Builtins.release(args);
        const pid_v = Builtins.arg(args, 0);
        if (!pid_v.isNum()) {
            return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"pid\" argument must be of type number");
        }
        if (!std.math.isFinite(pid_v.asNum()) or @trunc(pid_v.asNum()) != pid_v.asNum() or pid_v.asNum() < -2_147_483_648.0 or pid_v.asNum() > 2_147_483_647.0) {
            return RtHelpers.throwCodeError("RangeError", "ERR_OUT_OF_RANGE", "The value of \"pid\" is out of range");
        }
        const pid: i32 = @intFromFloat(pid_v.asNum());
        const sig = parseKillSignal(Builtins.arg(args, 1)) orelse return .undef;
        if (comptime builtin.os.tag == .windows) {
            return killWin(pid, sig);
        } else {
            if (comptime @hasDecl(std.c, "kill")) {
                const rc = std.c.kill(@intCast(pid), @intCast(sig));
                if (rc != 0) {
                    if (comptime @hasDecl(std.posix, "errno")) {
                        if (std.posix.errno(rc) == .PERM) return RtHelpers.throwCodeError("Error", "EPERM", "kill EPERM");
                    }
                    return RtHelpers.throwCodeError("Error", "ESRCH", "kill ESRCH");
                }
            } else {
                _ = .{ pid, sig };
            }
            return boolean(true);
        }
    }

    fn parseUmaskArg(v: V) ?u32 {
        if (v.isNum()) {
            if (!std.math.isFinite(v.asNum()) or @trunc(v.asNum()) != v.asNum() or v.asNum() < 0.0 or v.asNum() > 4_294_967_295.0) {
                _ = RtHelpers.throwCodeError("RangeError", "ERR_OUT_OF_RANGE", "The value of \"mask\" is out of range");
                return null;
            }
            return @as(u32, @intFromFloat(v.asNum())) & 0o777;
        }
        if (v.isStr()) {
            const trimmed = NumberBuiltin.trimUtf8(v.asStr().bytes);
            if (trimmed.len > 0) {
                const digits = if (trimmed.len > 2 and trimmed[0] == '0' and (trimmed[1] == 'o' or trimmed[1] == 'O')) trimmed[2..] else trimmed;
                if (std.fmt.parseInt(u32, digits, 8)) |m| return m & 0o777 else |_| {}
            }
            _ = RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_VALUE", "The argument 'mask' is invalid");
            return null;
        }
        _ = RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"mask\" argument must be of type number or string");
        return null;
    }

    fn umask(args: []const V) V {
        defer Builtins.release(args);
        const mask_v = Builtins.arg(args, 0);
        if (mask_v.isUndef()) {
            if (comptime builtin.os.tag != .windows and @hasDecl(std.c, "umask")) {
                const prev = std.c.umask(@intCast(current_umask));
                _ = std.c.umask(prev);
                current_umask = @intCast(prev);
            }
            return num(@floatFromInt(current_umask));
        }
        const next_mask = parseUmaskArg(mask_v) orelse return .undef;
        if (comptime builtin.os.tag != .windows and @hasDecl(std.c, "umask")) {
            const prev: u32 = @intCast(std.c.umask(@intCast(next_mask)));
            current_umask = next_mask;
            return num(@floatFromInt(prev));
        }
        const prev = current_umask;
        current_umask = next_mask;
        return num(@floatFromInt(prev));
    }

    fn abort(args: []const V) V {
        defer Builtins.release(args);
        output.flush() catch {};
        std.process.exit(134);
    }

    fn getActiveResourcesInfo(args: []const V) V {
        defer Builtins.release(args);
        var pack: Pack = .{};
        defer pack.free();
        if (comptime feat.async_rt) {
            for (EventLoop.timers.items) |t| {
                if (!t.cancelled and t.refed) pack.add(str("Timeout"));
            }
            for (EventLoop.immediates.items) |im| {
                if (!im.cancelled and im.refed) pack.add(str("Immediate"));
            }
        }
        if (comptime feat.child_proc) {
            if (ChildProcessRuntime.hasActive()) pack.add(str("ChildProcess"));
        }
        return Collection.make(true, pack.values.items);
    }

    fn allowedNodeEnvironmentFlags(args: []const V) V {
        defer Builtins.release(args);
        const set_v = Collection.makeTable(.set);
        const tbl = set_v.asCol().data.table.?;
        for (allowed_env_flags) |flag| {
            tbl.set(set_v.asCol(), str(flag), .undef, true);
        }
        return set_v;
    }

    fn stdColumns(fd: i32, args: []const V) V {
        defer Builtins.release(args);
        const tty = ProcessExtra.stdIsTty(fd);
        return if (tty.isBool() and tty.asBool()) num(80) else .undef;
    }

    fn stdRows(fd: i32, args: []const V) V {
        defer Builtins.release(args);
        const tty = ProcessExtra.stdIsTty(fd);
        return if (tty.isBool() and tty.asBool()) num(24) else .undef;
    }

    fn stdHasColors(fd: i32, args: []const V) V {
        defer Builtins.release(args);
        const tty = ProcessExtra.stdIsTty(fd);
        return boolean(tty.isBool() and tty.asBool());
    }

    fn procThunk(comptime kind: u8) *const fn (Frame) V {
        return struct {
            fn call(frame: Frame) V {
                return switch (kind) {
                    0 => ProcessBuiltin.cwd(frame.args),
                    1 => ProcessBuiltin.exit(frame.args),
                    2 => ProcessBuiltin.uptime(frame.args),
                    3 => ProcessBuiltin.hrtime(frame.args),
                    4 => ProcessBuiltin.memoryUsage(frame.args),
                    5 => ProcessBuiltin.writeStream(frame.args, false),
                    6 => ProcessBuiltin.writeStream(frame.args, true),
                    7 => stdHasColors(1, frame.args),
                    8 => stdHasColors(2, frame.args),
                    else => unreachable,
                };
            }
        }.call;
    }

    fn makeProcessObject(args: []const V) V {
        defer Builtins.release(args);
        const out_tty = ProcessExtra.stdIsTty(1);
        const err_tty = ProcessExtra.stdIsTty(2);
        const stdout_obj = Collection.make(false, &.{
            str("isTTY"),     out_tty,
            str("columns"),   stdColumns(1, &.{}),
            str("rows"),      stdRows(1, &.{}),
            str("hasColors"), if (out_tty.isBool() and out_tty.asBool()) Callable.make(procThunk(7), 0, 0x5052_0007, &.{}) else .undef,
            str("write"),     Callable.make(procThunk(5), 3, 0x5052_0005, &.{}),
        });
        const stderr_obj = Collection.make(false, &.{
            str("isTTY"),     err_tty,
            str("columns"),   stdColumns(2, &.{}),
            str("rows"),      stdRows(2, &.{}),
            str("hasColors"), if (err_tty.isBool() and err_tty.asBool()) Callable.make(procThunk(8), 0, 0x5052_0008, &.{}) else .undef,
            str("write"),     Callable.make(procThunk(6), 3, 0x5052_0006, &.{}),
        });
        ProcessStdin.attachStdioEvents(stdout_obj.asCol());
        ProcessStdin.attachStdioEvents(stderr_obj.asCol());
        const stdin_obj = if (comptime use_arc) ProcessStdin.makeObject() else Collection.make(false, &.{ str("isTTY"), ProcessExtra.stdIsTty(0) });
        const proc_obj = Collection.make(false, &.{
            str("argv"),        ProcessBuiltin.getArgv(),
            str("argv0"),       ProcessMore.argv0(&.{}),
            str("execArgv"),    ProcessMore.execArgv(&.{}),
            str("env"),         ProcessBuiltin.getEnvObject(),
            str("platform"),    str(ProcessBuiltin.platformName()),
            str("arch"),        str(ProcessBuiltin.archName()),
            str("pid"),         ProcessBuiltin.getPid(),
            str("ppid"),        ProcessMore.ppid(&.{}),
            str("version"),     ProcessBuiltin.getVersion(),
            str("versions"),    ProcessBuiltin.getVersions(),
            str("release"),     ProcessMore.release(&.{}),
            str("features"),    ProcessMore.features(&.{}),
            str("execPath"),    ProcessBuiltin.getExecPath(),
            str("title"),       ProcessBuiltin.getTitle(),
            str("exitCode"),    if (ProcessExtra.exit_code) |c| num(@floatFromInt(c)) else .undef,
            str("stdout"),      stdout_obj,
            str("stderr"),      stderr_obj,
            str("stdin"),       stdin_obj,
            str("cwd"),         Callable.make(procThunk(0), 0, 0x5052_0000, &.{}),
            str("exit"),        Callable.make(procThunk(1), 1, 0x5052_0001, &.{}),
            str("uptime"),      Callable.make(procThunk(2), 0, 0x5052_0002, &.{}),
            str("hrtime"),      Callable.make(procThunk(3), 1, 0x5052_0003, &.{}),
            str("memoryUsage"), Callable.make(procThunk(4), 0, 0x5052_0004, &.{}),
        });
        if (comptime use_arc and feat.events) attachProcEvents(proc_obj);
        return proc_obj;
    }

    fn evThunk(comptime kind: u8) *const fn (Frame) V {
        return struct {
            fn call(frame: Frame) V {
                const res = switch (kind) {
                    0 => ProcessEvents.on(frame.args, false, false),
                    1 => ProcessEvents.on(frame.args, true, false),
                    2 => ProcessEvents.off(frame.args),
                    3 => ProcessEvents.removeAllListeners(frame.args),
                    4 => return ProcessEvents.emit(frame.args),
                    5 => return ProcessEvents.listenerCount(frame.args),
                    6 => return ProcessEvents.listeners(frame.args),
                    7 => return ProcessEvents.eventNames(frame.args),
                    else => unreachable,
                };
                res.drop();
                return frame.receiver.read();
            }
        }.call;
    }

    fn attachProcEvents(proc_obj: V) void {
        inline for (.{
            .{ "on", 0, 2 },         .{ "addListener", 0, 2 },    .{ "once", 1, 2 },
            .{ "off", 2, 2 },        .{ "removeListener", 2, 2 }, .{ "removeAllListeners", 3, 1 },
            .{ "emit", 4, 64 },      .{ "listenerCount", 5, 1 },  .{ "listeners", 6, 1 },
            .{ "eventNames", 7, 0 },
        }) |e| CollectionOps.define(proc_obj, str(e[0]), Callable.make(evThunk(e[1]), e[2], 0x5052_0010 + e[1], &.{}));
    }
};
