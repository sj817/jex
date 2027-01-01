// Process kill, umask, abort, stdio metadata, and event helpers.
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
const NumberBuiltin = _zls.NumberBuiltin;
const Pack = _zls.Pack;
const ProcessBuiltin = _zls.ProcessBuiltin;
const ProcessEvents = _zls.ProcessEvents;
const ProcessExtra = _zls.ProcessExtra;
const ProcessExtra39 = _zls.ProcessExtra39;
const ProcessMore = _zls.ProcessMore;
const ProcessStdin = _zls.ProcessStdin;
const RtHelpers = _zls.RtHelpers;
const V = _zls.V;
const boolean = _zls.boolean;
const num = _zls.num;
const str = _zls.str;
var output: *std.Io.Writer = undefined;
// @jex-zls:end
pub const ProcessSys39 = struct {
    const WinProc39 = ProcessExtra39.WinProc39;
    const allowed_env_flags = ProcessExtra39.allowed_env_flags;
    const builtin = ProcessExtra39.builtin;
    const eq = ProcessExtra39.eq;
    const sig_table = ProcessExtra39.sig_table;

    var current_umask: u32 = if (builtin.os.tag == .windows) 0 else 0o022;

    fn parseKillSignal(sig_v: V) ?i32 {
        if (sig_v.isUndef()) return 15;
        if (sig_v.isNum()) {
            if (!std.math.isFinite(sig_v.asNum()) or
                @trunc(sig_v.asNum()) != sig_v.asNum() or
                sig_v.asNum() < 0.0 or
                sig_v.asNum() > 64.0)
            {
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

        _ = RtHelpers.throwCodeError(
            "TypeError",
            "ERR_INVALID_ARG_TYPE",
            "The \"signal\" argument must be of type string or number",
        );
        return null;
    }

    fn killWin(pid: i32, sig: i32) V {
        if (pid <= 0) return RtHelpers.throwCodeError("Error", "ESRCH", "kill ESRCH");
        const upid: u32 = @intCast(pid);
        if (sig == 0) {
            const handle = WinProc39.OpenProcess(WinProc39.PROCESS_QUERY_LIMITED_INFORMATION, 0, upid) orelse
                {
                    const code = WinProc39.GetLastError();
                    return RtHelpers.throwCodeError(
                        "Error",
                        if (code == 5) "EPERM" else "ESRCH",
                        if (code == 5) "kill EPERM" else "kill ESRCH",
                    );
                };
            defer _ = WinProc39.CloseHandle(handle);

            var exit_code: u32 = 0;
            if (WinProc39.GetExitCodeProcess(handle, &exit_code) != 0 and
                exit_code != WinProc39.STILL_ACTIVE)
            {
                return RtHelpers.throwCodeError("Error", "ESRCH", "kill ESRCH");
            }

            return boolean(true);
        }

        const handle = WinProc39.OpenProcess(WinProc39.PROCESS_TERMINATE, 0, upid) orelse {
            const code = WinProc39.GetLastError();
            return RtHelpers.throwCodeError(
                "Error",
                if (code == 5) "EPERM" else "ESRCH",
                if (code == 5) "kill EPERM" else "kill ESRCH",
            );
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
            return RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"pid\" argument must be of type number",
            );
        }

        if (!std.math.isFinite(pid_v.asNum()) or
            @trunc(pid_v.asNum()) != pid_v.asNum() or
            pid_v.asNum() < -2_147_483_648.0 or
            pid_v.asNum() > 2_147_483_647.0)
        {
            return RtHelpers.throwCodeError(
                "RangeError",
                "ERR_OUT_OF_RANGE",
                "The value of \"pid\" is out of range",
            );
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
                        if (std.posix.errno(rc) == .PERM) {
                            return RtHelpers.throwCodeError("Error", "EPERM", "kill EPERM");
                        }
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
            if (!std.math.isFinite(v.asNum()) or
                @trunc(v.asNum()) != v.asNum() or
                v.asNum() < 0.0 or
                v.asNum() > 4_294_967_295.0)
            {
                _ = RtHelpers.throwCodeError(
                    "RangeError",
                    "ERR_OUT_OF_RANGE",
                    "The value of \"mask\" is out of range",
                );
                return null;
            }

            return @as(u32, @intFromFloat(v.asNum())) & 0o777;
        }

        if (v.isStr()) {
            const trimmed = NumberBuiltin.trimUtf8(v.asStr().bytes);
            if (trimmed.len > 0) {
                const digits =
                    if (trimmed.len > 2 and trimmed[0] == '0' and (trimmed[1] == 'o' or trimmed[1] == 'O'))
                        trimmed[2..]
                    else
                        trimmed;
                if (std.fmt.parseInt(u32, digits, 8)) |m| {
                    return m & 0o777;
                } else |_| {}
            }

            _ = RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_VALUE",
                "The argument 'mask' is invalid",
            );
            return null;
        }

        _ = RtHelpers.throwCodeError(
            "TypeError",
            "ERR_INVALID_ARG_TYPE",
            "The \"mask\" argument must be of type number or string",
        );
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
        if (tty.isBool() and tty.asBool()) {
            return num(80);
        } else {
            return .undef;
        }
    }

    fn stdRows(fd: i32, args: []const V) V {
        defer Builtins.release(args);

        const tty = ProcessExtra.stdIsTty(fd);
        if (tty.isBool() and tty.asBool()) {
            return num(24);
        } else {
            return .undef;
        }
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
            str("hasColors"),
            if (out_tty.isBool() and out_tty.asBool())
                Callable.make(procThunk(7), 0, 0x5052_0007, &.{})
            else
                .undef,
            str("write"),     Callable.make(procThunk(5), 3, 0x5052_0005, &.{}),
        });
        const stderr_obj = Collection.make(false, &.{
            str("isTTY"),     err_tty,
            str("columns"),   stdColumns(2, &.{}),
            str("rows"),      stdRows(2, &.{}),
            str("hasColors"),
            if (err_tty.isBool() and err_tty.asBool())
                Callable.make(procThunk(8), 0, 0x5052_0008, &.{})
            else
                .undef,
            str("write"),     Callable.make(procThunk(6), 3, 0x5052_0006, &.{}),
        });
        ProcessStdin.attachStdioEvents(stdout_obj.asCol());
        ProcessStdin.attachStdioEvents(stderr_obj.asCol());
        const stdin_obj =
            if (comptime use_arc)
                ProcessStdin.makeObject()
            else
                Collection.make(false, &.{ str("isTTY"), ProcessExtra.stdIsTty(0) });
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
            str("exitCode"),
            if (ProcessExtra.exit_code) |c|
                num(@floatFromInt(c))
            else
                .undef,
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
        }) |e| CollectionOps.define(
            proc_obj,
            str(e[0]),
            Callable.make(evThunk(e[1]), e[2], 0x5052_0010 + e[1], &.{}),
        );
    }
};
