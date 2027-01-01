// Stage 11 process additions: uncaught callback, loadEnvFile, kill, umask, abort, resources.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const feat = _zls.feat;
const Builtins = _zls.Builtins;
const Collection = _zls.Collection;
const NodeFs = _zls.NodeFs;
const ProcessBuiltin = _zls.ProcessBuiltin;
const ProcessStdin = _zls.ProcessStdin;
const ProcessSys39 = _zls.ProcessSys39;
const RtHelpers = _zls.RtHelpers;
const String = _zls.String;
const V = _zls.V;
const boolean = _zls.boolean;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var global_io: std.Io = undefined;
var pending: ?V = null;
// @jex-zls:end
pub const ProcessExtra39 = struct {
    const builtin = @import("builtin");

    const eq = std.mem.eql;

    const WinProc39 = if (builtin.os.tag == .windows) struct {
        const PROCESS_TERMINATE: u32 = 0x0001;
        const PROCESS_QUERY_LIMITED_INFORMATION: u32 = 0x1000;
        const STILL_ACTIVE: u32 = 259;

        extern "kernel32" fn OpenProcess(
            dwDesiredAccess: u32,
            bInheritHandle: i32,
            dwProcessId: u32,
        ) callconv(.winapi) ?*anyopaque;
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
            return RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"fn\" argument must be of type function or null",
            );
        }

        if (uncaught_capture_cb.isCall()) {
            return RtHelpers.throwCodeError(
                "Error",
                "ERR_UNCAUGHT_EXCEPTION_CAPTURE_ALREADY_SET",
                "process.setUncaughtExceptionCaptureCallback() was called while " ++
                    "a capture callback was already active",
            );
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
        const msg = std.fmt.allocPrint(allocator, "{s}: open '{s}'", .{ code, path }) catch
            @panic("out of memory");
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
                const esc: ?u8 =
                    if (next == 'n')
                        '\n'
                    else if (next == 'r')
                        '\r'
                    else if (next == 't')
                        '\t'
                    else if (next == '"' or next == '\\')
                        next
                    else
                        null;
                if (esc) |ch| {
                    out.append(allocator, ch) catch @panic("out of memory");
                } else {
                    out.appendSlice(allocator, &.{ '\\', next }) catch @panic("out of memory");
                }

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
        const s =
            if (std.mem.startsWith(u8, s_raw, "\xEF\xBB\xBF"))
                s_raw[3..]
            else
                s_raw;
        var i: usize = 0;
        while (i < s.len) {
            while (i < s.len and (s[i] == ' ' or s[i] == '\t' or s[i] == '\r' or s[i] == '\n')) i += 1;
            if (i >= s.len) break;
            if (s[i] == '#') {
                while (i < s.len and s[i] != '\n') i += 1;
                continue;
            }

            if (std.mem.startsWith(u8, s[i..], "export") and
                i + 6 < s.len and
                (s[i + 6] == ' ' or s[i + 6] == '\t'))
            {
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
                return RtHelpers.throwCodeError(
                    "TypeError",
                    "ERR_INVALID_ARG_TYPE",
                    "The \"path\" argument must be of type string or an instance of Buffer or URL",
                );
            }
        }

        const cwd = std.Io.Dir.cwd();
        const bytes = cwd.readFileAlloc(global_io, path, allocator, .limited(64 * 1024 * 1024)) catch |err|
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

    const abort = ProcessSys39.abort;
    const allowedNodeEnvironmentFlags = ProcessSys39.allowedNodeEnvironmentFlags;
    const attachProcEvents = ProcessSys39.attachProcEvents;
    const evThunk = ProcessSys39.evThunk;
    const getActiveResourcesInfo = ProcessSys39.getActiveResourcesInfo;
    const kill = ProcessSys39.kill;
    const killWin = ProcessSys39.killWin;
    const makeProcessObject = ProcessSys39.makeProcessObject;
    const parseKillSignal = ProcessSys39.parseKillSignal;
    const parseUmaskArg = ProcessSys39.parseUmaskArg;
    const procThunk = ProcessSys39.procThunk;
    const stdColumns = ProcessSys39.stdColumns;
    const stdHasColors = ProcessSys39.stdHasColors;
    const stdRows = ProcessSys39.stdRows;
    const umask = ProcessSys39.umask;
};
