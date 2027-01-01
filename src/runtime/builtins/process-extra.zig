// Lightweight process extensions: exitCode, cpuUsage, resourceUsage, and stdio isTTY.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const Builtins = _zls.Builtins;
const Collection = _zls.Collection;
const NumberBuiltin = _zls.NumberBuiltin;
const RtHelpers = _zls.RtHelpers;
const V = _zls.V;
const boolean = _zls.boolean;
const num = _zls.num;
const str = _zls.str;
// @jex-zls:end
pub const ProcessExtra = struct {
    const builtin = @import("builtin");

    const FILETIME = extern struct {
        dwLowDateTime: u32,
        dwHighDateTime: u32,
    };

    const PROCESS_MEMORY_COUNTERS = extern struct {
        cb: u32,
        PageFaultCount: u32,
        PeakWorkingSetSize: usize,
        WorkingSetSize: usize,
        QuotaPeakPagedPoolUsage: usize,
        QuotaPagedPoolUsage: usize,
        QuotaPeakNonPagedPoolUsage: usize,
        QuotaNonPagedPoolUsage: usize,
        PagefileUsage: usize,
        PeakPagefileUsage: usize,
    };

    const WinProcExtra = if (builtin.os.tag == .windows) struct {
        const GetProcMemFn = *const fn (*anyopaque, *PROCESS_MEMORY_COUNTERS, u32) callconv(.winapi) i32;
        extern "kernel32" fn GetCurrentProcess() callconv(.winapi) *anyopaque;
        extern "kernel32" fn GetProcessTimes(
            hProcess: *anyopaque,
            lpCreationTime: *FILETIME,
            lpExitTime: *FILETIME,
            lpKernelTime: *FILETIME,
            lpUserTime: *FILETIME,
        ) callconv(.winapi) i32;
        extern "kernel32" fn GetModuleHandleA(lpModuleName: ?[*:0]const u8) callconv(.winapi) ?*anyopaque;
        extern "kernel32" fn GetProcAddress(
            hModule: *anyopaque,
            lpProcName: [*:0]const u8,
        ) callconv(.winapi) ?*anyopaque;
        extern "kernel32" fn GetStdHandle(nStdHandle: u32) callconv(.winapi) ?*anyopaque;
        extern "kernel32" fn GetConsoleMode(hConsoleHandle: *anyopaque, lpMode: *u32) callconv(.winapi) i32;
    } else struct {};

    const CpuSample = struct { user_us: u64 = 0, sys_us: u64 = 0 };
    const MemSample = struct { max_rss_kb: u64 = 0, minor_pf: u64 = 0 };

    var exit_code: ?u8 = null;

    fn getExitCode() V {
        if (exit_code) |c| {
            return num(@floatFromInt(c));
        } else {
            return .undef;
        }
    }

    fn setExitCode(args: []const V) V {
        defer Builtins.release(args);

        const v = Builtins.arg(args, 0);
        if (v.isUndef() or v.isNil()) {
            exit_code = null;
            return .undef;
        }

        if (!v.isNum() and !v.isStr() and !v.isBool()) {
            return RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"code\" argument must be of type number",
            );
        }

        const c: u8 = @truncate(NumberBuiltin.toUint32(NumberBuiltin.toNumber(v)));
        exit_code = c;
        return num(@floatFromInt(c));
    }

    fn filetimeToUs(ft: FILETIME) u64 {
        const t100ns: u64 = (@as(u64, ft.dwHighDateTime) << 32) | @as(u64, ft.dwLowDateTime);
        return t100ns / 10;
    }

    fn tvToUs(tv: anytype) u64 {
        const sec =
            if (comptime @hasField(@TypeOf(tv), "sec"))
                tv.sec
            else
                tv.tv_sec;
        const usec =
            if (comptime @hasField(@TypeOf(tv), "usec"))
                tv.usec
            else
                tv.tv_usec;
        return @as(u64, @intCast(@max(sec, 0))) * 1_000_000 + @as(u64, @intCast(@max(usec, 0)));
    }

    fn sampleCpu() CpuSample {
        if (builtin.os.tag == .windows) {
            var creation: FILETIME = .{ .dwLowDateTime = 0, .dwHighDateTime = 0 };
            var exit_t: FILETIME = .{ .dwLowDateTime = 0, .dwHighDateTime = 0 };
            var kernel: FILETIME = .{ .dwLowDateTime = 0, .dwHighDateTime = 0 };
            var user: FILETIME = .{ .dwLowDateTime = 0, .dwHighDateTime = 0 };
            const cur = WinProcExtra.GetCurrentProcess();
            if (WinProcExtra.GetProcessTimes(cur, &creation, &exit_t, &kernel, &user) != 0) {
                return .{ .user_us = filetimeToUs(user), .sys_us = filetimeToUs(kernel) };
            }

            return .{};
        }

        if (comptime @hasDecl(std.c, "getrusage") and
            @hasDecl(std.c, "rusage") and
            @hasDecl(std.c, "RUSAGE"))
        {
            var ru: std.c.rusage = std.mem.zeroes(std.c.rusage);
            if (std.c.getrusage(std.c.RUSAGE.SELF, &ru) == 0) {
                return .{ .user_us = tvToUs(ru.utime), .sys_us = tvToUs(ru.stime) };
            }
        }

        return .{};
    }

    fn sampleMem() MemSample {
        if (builtin.os.tag == .windows) {
            var pmc: PROCESS_MEMORY_COUNTERS = std.mem.zeroes(PROCESS_MEMORY_COUNTERS);
            pmc.cb = @sizeOf(PROCESS_MEMORY_COUNTERS);
            if (WinProcExtra.GetModuleHandleA("kernel32.dll")) |k32| {
                if (WinProcExtra.GetProcAddress(k32, "K32GetProcessMemoryInfo")) |raw| {
                    const query_mem: WinProcExtra.GetProcMemFn = @ptrCast(@alignCast(raw));
                    const cur = WinProcExtra.GetCurrentProcess();
                    if (query_mem(cur, &pmc, @sizeOf(PROCESS_MEMORY_COUNTERS)) != 0) {
                        return .{
                            .max_rss_kb = @as(u64, @intCast(pmc.PeakWorkingSetSize)) / 1024,
                            .minor_pf = pmc.PageFaultCount,
                        };
                    }
                }
            }

            return .{};
        }

        if (comptime @hasDecl(std.c, "getrusage") and
            @hasDecl(std.c, "rusage") and
            @hasDecl(std.c, "RUSAGE"))
        {
            var ru: std.c.rusage = std.mem.zeroes(std.c.rusage);
            if (std.c.getrusage(std.c.RUSAGE.SELF, &ru) == 0) {
                const raw_rss: u64 = @intCast(@max(ru.maxrss, 0));
                const rss_kb: u64 =
                    if (builtin.os.tag == .macos)
                        raw_rss / 1024
                    else
                        raw_rss;
                return .{ .max_rss_kb = rss_kb, .minor_pf = @intCast(@max(ru.minflt, 0)) };
            }
        }

        return .{};
    }

    fn readPrevField(obj: *Collection, key: []const u8) ?f64 {
        const slot = obj.lookup(key) orelse {
            _ = RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"previousValue\" property must be of type number",
            );
            return null;
        };
        if (!slot.*.isNum()) {
            _ = RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"previousValue\" property must be of type number",
            );
            return null;
        }

        if (!std.math.isFinite(slot.asNum()) or slot.asNum() < 0.0) {
            _ = RtHelpers.throwCodeError(
                "RangeError",
                "ERR_INVALID_ARG_VALUE",
                "The \"previousValue\" property is invalid",
            );
            return null;
        }

        return slot.asNum();
    }

    fn cpuUsage(args: []const V) V {
        defer Builtins.release(args);

        const cur = sampleCpu();
        var user_f: f64 = @floatFromInt(cur.user_us);
        var sys_f: f64 = @floatFromInt(cur.sys_us);
        const prev = Builtins.arg(args, 0);
        if (!prev.isUndef()) {
            if (!prev.isCol() or prev.asCol().kind != .object) {
                return RtHelpers.throwCodeError(
                    "TypeError",
                    "ERR_INVALID_ARG_TYPE",
                    "The \"previousValue\" argument must be of type object",
                );
            }

            const pu = readPrevField(prev.asCol(), "user") orelse return .undef;
            const ps = readPrevField(prev.asCol(), "system") orelse return .undef;
            user_f -= pu;
            sys_f -= ps;
        }

        return Collection.make(false, &.{
            str("user"),   num(user_f),
            str("system"), num(sys_f),
        });
    }

    fn resourceUsage(args: []const V) V {
        defer Builtins.release(args);

        const cpu = sampleCpu();
        const mem = sampleMem();
        return Collection.make(false, &.{
            str("userCPUTime"),                num(@floatFromInt(cpu.user_us)),
            str("systemCPUTime"),              num(@floatFromInt(cpu.sys_us)),
            str("maxRSS"),                     num(@floatFromInt(mem.max_rss_kb)),
            str("sharedMemorySize"),           num(0),
            str("unsharedDataSize"),           num(0),
            str("unsharedStackSize"),          num(0),
            str("minorPageFault"),             num(@floatFromInt(mem.minor_pf)),
            str("majorPageFault"),             num(0),
            str("swappedOut"),                 num(0),
            str("fsRead"),                     num(0),
            str("fsWrite"),                    num(0),
            str("ipcSent"),                    num(0),
            str("ipcReceived"),                num(0),
            str("signalsCount"),               num(0),
            str("voluntaryContextSwitches"),   num(0),
            str("involuntaryContextSwitches"), num(0),
        });
    }

    fn stdIsTty(fd: i32) V {
        if (builtin.os.tag == .windows) {
            const std_id: u32 = switch (fd) {
                0 => 0xFFFFFFF6,
                1 => 0xFFFFFFF5,
                2 => 0xFFFFFFF4,
                else => return .undef,
            };
            const handle = WinProcExtra.GetStdHandle(std_id) orelse return .undef;
            const invalid: *anyopaque = @ptrFromInt(@as(usize, @bitCast(@as(isize, -1))));
            if (handle == invalid) return .undef;
            var mode: u32 = 0;
            if (WinProcExtra.GetConsoleMode(handle, &mode) != 0) {
                return boolean(true);
            } else {
                return .undef;
            }
        }

        if (std.c.isatty(@intCast(fd)) != 0) {
            return boolean(true);
        } else {
            return .undef;
        }
    }
};
