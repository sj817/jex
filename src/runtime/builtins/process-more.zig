// Additional Node.js process properties, memory helpers, warning emission, and env map ops.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const feat = _zls.feat;
const Builtins = _zls.Builtins;
const Callable = _zls.Callable;
const Collection = _zls.Collection;
const Frame = _zls.Frame;
const LangOps = _zls.LangOps;
const Microtasks = _zls.Microtasks;
const Pack = _zls.Pack;
const ProcessBuiltin = _zls.ProcessBuiltin;
const ProcessEvents = _zls.ProcessEvents;
const ProcessExtra = _zls.ProcessExtra;
const ProcessStdin = _zls.ProcessStdin;
const RtHelpers = _zls.RtHelpers;
const V = _zls.V;
const boolean = _zls.boolean;
const num = _zls.num;
const str = _zls.str;
var argv: []const [:0]const u8 = &.{};
var global_io: std.Io = undefined;
// @jex-zls:end
pub const ProcessMore = struct {
    const builtin = @import("builtin");

    const PROCESSENTRY32W = extern struct {
        dwSize: u32,
        cntUsage: u32,
        th32ProcessID: u32,
        th32DefaultHeapID: usize,
        th32ModuleID: u32,
        cntThreads: u32,
        th32ParentProcessID: u32,
        pcPriClassBase: i32,
        dwFlags: u32,
        szExeFile: [260]u16,
    };

    const MEMORYSTATUSEX = extern struct {
        dwLength: u32,
        dwMemoryLoad: u32,
        ullTotalPhys: u64,
        ullAvailPhys: u64,
        ullTotalPageFile: u64,
        ullAvailPageFile: u64,
        ullTotalVirtual: u64,
        ullAvailVirtual: u64,
        ullAvailExtendedVirtual: u64,
    };

    const WinProcMore = if (builtin.os.tag == .windows) struct {
        const TH32CS_SNAPPROCESS: u32 = 0x00000002;
        const INVALID_HANDLE: *anyopaque = @ptrFromInt(@as(usize, @bitCast(@as(isize, -1))));
        extern "kernel32" fn GetCurrentProcessId() callconv(.winapi) u32;
        extern "kernel32" fn CreateToolhelp32Snapshot(dwFlags: u32, th32ProcessID: u32) callconv(.winapi) *anyopaque;
        extern "kernel32" fn Process32FirstW(hSnapshot: *anyopaque, lppe: *PROCESSENTRY32W) callconv(.winapi) i32;
        extern "kernel32" fn Process32NextW(hSnapshot: *anyopaque, lppe: *PROCESSENTRY32W) callconv(.winapi) i32;
        extern "kernel32" fn CloseHandle(hObject: *anyopaque) callconv(.winapi) i32;
        extern "kernel32" fn GlobalMemoryStatusEx(lpBuffer: *MEMORYSTATUSEX) callconv(.winapi) i32;
    } else struct {};

    const WarningSpec = struct {
        name: []const u8,
        msg: []const u8,
        code: ?[]const u8 = null,
        detail: ?[]const u8 = null,
    };

    fn argv0(args: []const V) V {
        defer Builtins.release(args);

        if (argv.len > 0) {
            return str(argv[0]);
        } else {
            return str("jex");
        }
    }

    fn execArgv(args: []const V) V {
        defer Builtins.release(args);

        return Collection.make(true, &.{});
    }

    fn ppid(args: []const V) V {
        defer Builtins.release(args);

        var parent_pid: u64 = 0;
        if (builtin.os.tag == .windows) {
            const self_pid = WinProcMore.GetCurrentProcessId();
            const snap = WinProcMore.CreateToolhelp32Snapshot(WinProcMore.TH32CS_SNAPPROCESS, 0);
            if (snap != WinProcMore.INVALID_HANDLE) {
                defer _ = WinProcMore.CloseHandle(snap);

                var pe: PROCESSENTRY32W = std.mem.zeroes(PROCESSENTRY32W);
                pe.dwSize = @sizeOf(PROCESSENTRY32W);
                if (WinProcMore.Process32FirstW(snap, &pe) != 0) {
                    while (true) {
                        if (pe.th32ProcessID == self_pid) {
                            parent_pid = pe.th32ParentProcessID;
                            break;
                        }

                        if (WinProcMore.Process32NextW(snap, &pe) == 0) break;
                    }
                }
            }
        } else if (comptime @hasDecl(std.c, "getppid")) {
            const raw = std.c.getppid();
            if (raw > 0) parent_pid = @intCast(raw);
        }

        return num(@floatFromInt(parent_pid));
    }

    fn release(args: []const V) V {
        defer Builtins.release(args);

        return Collection.make(false, &.{
            str("name"), str("node"),
            str("lts"),  str("Krypton"),
        });
    }

    fn features(args: []const V) V {
        defer Builtins.release(args);

        return Collection.make(false, &.{
            str("inspector"),       boolean(false),
            str("debug"),           boolean(false),
            str("uv"),              boolean(false),
            str("ipv6"),            boolean(true),
            str("tls_alpn"),        boolean(true),
            str("tls_sni"),         boolean(true),
            str("tls_ocsp"),        boolean(false),
            str("tls"),             boolean(true),
            str("cached_builtins"), boolean(true),
        });
    }

    fn queryLinuxAvailMem() u64 {
        var buf: [2048]u8 = undefined;
        if (std.Io.Dir.cwd().readFile(global_io, "/proc/meminfo", &buf)) |data| {
            var it = std.mem.splitScalar(u8, data, '\n');
            while (it.next()) |line| {
                if (!std.mem.startsWith(u8, line, "MemAvailable:")) continue;
                const rest = std.mem.trimStart(u8, line["MemAvailable:".len..], " \t");
                var end: usize = 0;
                while (end < rest.len and std.ascii.isDigit(rest[end])) : (end += 1) {}
                if (end > 0) {
                    if (std.fmt.parseInt(u64, rest[0..end], 10)) |kb| {
                        return kb * 1024;
                    } else |_| {}
                }
                break;
            }
        } else |_| {}
        var si: std.os.linux.Sysinfo = undefined;
        if (std.os.linux.syscall1(.sysinfo, @intFromPtr(&si)) != 0) return 0;
        const unit: u64 = if (si.mem_unit > 0) @intCast(si.mem_unit) else 1;
        return @as(u64, si.freeram) * unit;
    }

    fn availableMemory(args: []const V) V {
        defer Builtins.release(args);

        if (builtin.os.tag == .windows) {
            var ms: MEMORYSTATUSEX = std.mem.zeroes(MEMORYSTATUSEX);
            ms.dwLength = @sizeOf(MEMORYSTATUSEX);
            if (WinProcMore.GlobalMemoryStatusEx(&ms) != 0) {
                return num(@floatFromInt(ms.ullAvailPhys));
            }
        } else if (comptime builtin.os.tag == .linux) {
            return num(@floatFromInt(queryLinuxAvailMem()));
        }

        return num(0);
    }

    fn constrainedMemory(args: []const V) V {
        defer Builtins.release(args);

        return num(0);
    }

    fn memoryUsageRss(args: []const V) V {
        defer Builtins.release(args);

        if (builtin.os.tag == .windows) {
            var pmc: ProcessExtra.PROCESS_MEMORY_COUNTERS =
                std.mem.zeroes(ProcessExtra.PROCESS_MEMORY_COUNTERS);
            pmc.cb = @sizeOf(ProcessExtra.PROCESS_MEMORY_COUNTERS);
            if (ProcessExtra.WinProcExtra.GetModuleHandleA("kernel32.dll")) |k32| {
                if (ProcessExtra.WinProcExtra.GetProcAddress(k32, "K32GetProcessMemoryInfo")) |raw| {
                    const query_mem: ProcessExtra.WinProcExtra.GetProcMemFn = @ptrCast(@alignCast(raw));
                    const cur = ProcessExtra.WinProcExtra.GetCurrentProcess();
                    const pmc_sz = @sizeOf(ProcessExtra.PROCESS_MEMORY_COUNTERS);
                    if (query_mem(cur, &pmc, pmc_sz) != 0) {
                        return num(@floatFromInt(pmc.WorkingSetSize));
                    }
                }
            }

            return num(0);
        }

        return num(@floatFromInt(ProcessExtra.sampleMem().max_rss_kb * 1024));
    }

    fn lookupStr(obj: *Collection, key: []const u8) ?[]const u8 {
        const slot = obj.lookup(key) orelse return null;
        if (slot.*.isStr()) {
            return slot.asStr().bytes;
        } else {
            return null;
        }
    }

    fn parseWarningOptStr(obj: *Collection, key: []const u8, dst: *?[]const u8) bool {
        const slot = obj.lookup(key) orelse return true;
        if (slot.*.isUndef()) return true;
        if (!slot.*.isStr()) {
            _ = RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "Warning option property must be of type string",
            );
            return false;
        }

        dst.* = slot.asStr().bytes;
        return true;
    }

    fn parseWarningArgs(args: []const V) ?WarningSpec {
        const w = Builtins.arg(args, 0);
        var spec: WarningSpec = undefined;
        if (w.isStr()) {
            spec = .{ .name = "Warning", .msg = w.asStr().bytes };
        } else if (w.isCol() and w.asCol().is_error) {
            const obj = w.asCol();
            spec = .{
                .name = lookupStr(obj, "name") orelse LangOps.builtinErrorName(obj) orelse "Error",
                .msg = lookupStr(obj, "message") orelse "",
                .code = lookupStr(obj, "code"),
                .detail = lookupStr(obj, "detail"),
            };
        } else {
            _ = RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"warning\" argument must be of type string or an instance of Error",
            );
            return null;
        }

        const a1 = Builtins.arg(args, 1);
        if (a1.isStr()) {
            spec.name = a1.asStr().bytes;
            const a2 = Builtins.arg(args, 2);
            if (a2.isStr()) {
                spec.code = a2.asStr().bytes;
            } else if (!a2.isUndef() and !a2.isNil() and !a2.isCall()) {
                _ = RtHelpers.throwCodeError(
                    "TypeError",
                    "ERR_INVALID_ARG_TYPE",
                    "The \"code\" argument must be of type string",
                );
                return null;
            }
        } else if (a1.isCol() and a1.asCol().kind == .object) {
            var opt_type: ?[]const u8 = null;
            if (!parseWarningOptStr(a1.asCol(), "type", &opt_type)) return null;
            if (opt_type) |t| spec.name = t;
            if (!parseWarningOptStr(a1.asCol(), "code", &spec.code)) return null;
            if (!parseWarningOptStr(a1.asCol(), "detail", &spec.detail)) return null;
        } else if (!a1.isUndef() and !a1.isNil() and !a1.isCall()) {
            _ = RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"options\" argument must be of type string or an object",
            );
            return null;
        }

        return spec;
    }

    fn buildWarningError(spec: WarningSpec) V {
        var pack: Pack = .{};
        defer pack.free();

        pack.add(str("name"));
        pack.add(RtHelpers.makeStr(spec.name));
        pack.add(str("message"));
        pack.add(RtHelpers.makeStr(spec.msg));
        if (spec.code) |c| {
            pack.add(str("code"));
            pack.add(RtHelpers.makeStr(c));
        }

        if (spec.detail) |d| {
            pack.add(str("detail"));
            pack.add(RtHelpers.makeStr(d));
        }

        const err_v = Collection.make(false, pack.values.items);
        err_v.asCol().is_error = true;
        return err_v;
    }

    fn printWarningStderr(spec: WarningSpec) void {
        const pid: u64 = @intFromFloat(ProcessBuiltin.getPid().asNum());
        var sbuf: [1024]u8 = undefined;
        var err_w = std.Io.File.Writer.init(.stderr(), global_io, &sbuf);
        if (spec.code) |c| {
            err_w.interface.print("(jex:{d}) [{s}] {s}: {s}\n", .{ pid, c, spec.name, spec.msg }) catch {};
        } else {
            err_w.interface.print("(jex:{d}) {s}: {s}\n", .{ pid, spec.name, spec.msg }) catch {};
        }

        if (spec.detail) |d| {
            err_w.interface.print("{s}\n", .{d}) catch {};
        }

        err_w.interface.flush() catch {};
    }

    fn deliverWarningTick(frame: Frame) V {
        defer Builtins.release(frame.args);

        if (comptime !feat.events) unreachable;
        const w = frame.env[0];
        if (ProcessEvents.listenerCount(&.{str("warning")}).asNum() > 0) {
            _ = ProcessEvents.emit(&.{ str("warning"), w.read() });
            return .undef;
        }

        const obj = w.asCol();
        const name_s =
            if (obj.lookup("name")) |sl|
                if (sl.*.isStr()) sl.asStr().bytes else "Warning"
            else
                "Warning";
        const msg_s =
            if (obj.lookup("message")) |sl|
                if (sl.*.isStr()) sl.asStr().bytes else ""
            else
                "";
        const code_s: ?[]const u8 =
            if (obj.lookup("code")) |sl|
                if (sl.*.isStr()) sl.asStr().bytes else null
            else
                null;
        const det_s: ?[]const u8 =
            if (obj.lookup("detail")) |sl|
                if (sl.*.isStr()) sl.asStr().bytes else null
            else
                null;
        printWarningStderr(.{ .name = name_s, .msg = msg_s, .code = code_s, .detail = det_s });
        return .undef;
    }

    fn emitWarning(args: []const V) V {
        defer Builtins.release(args);

        const spec = parseWarningArgs(args) orelse return .undef;
        if (comptime feat.events and feat.async_rt) {
            if (use_arc) {
                const warn_err = buildWarningError(spec);
                Microtasks.enqueueNextTick(Callable.make(deliverWarningTick, 0, 0, &.{warn_err}));
                return .undef;
            }
        }

        printWarningStderr(spec);
        return .undef;
    }

    fn callEnvRemove(comptime func: anytype, key: []const u8) void {
        const Ret = @typeInfo(@TypeOf(func)).@"fn".return_type.?;
        if (comptime Ret == void) {
            func(ProcessBuiltin.envMap(), key);
        } else {
            _ = func(ProcessBuiltin.envMap(), key);
        }
    }

    fn envDelete(args: []const V) V {
        defer Builtins.release(args);

        const key_v = Builtins.arg(args, 0);
        if (comptime feat.symbol) {
            if (key_v.isCol() and key_v.asCol().kind == .symbol) {
                return boolean(true);
            }
        }

        var kbuf: [64]u8 = undefined;
        const key = Collection.property(key_v, &kbuf);
        const EnvMap = std.process.Environ.Map;
        if (comptime @hasDecl(EnvMap, "swapRemove")) {
            callEnvRemove(EnvMap.swapRemove, key);
        } else if (comptime @hasDecl(EnvMap, "remove")) {
            callEnvRemove(EnvMap.remove, key);
        } else if (comptime @hasDecl(EnvMap, "orderedRemove")) {
            callEnvRemove(EnvMap.orderedRemove, key);
        }

        ProcessBuiltin.invalidateEnvCache();
        return boolean(true);
    }

    fn envHas(args: []const V) V {
        defer Builtins.release(args);

        const key_v = Builtins.arg(args, 0);
        if (comptime feat.symbol) {
            if (key_v.isCol() and key_v.asCol().kind == .symbol) {
                return boolean(false);
            }
        }

        var kbuf: [64]u8 = undefined;
        const key = Collection.property(key_v, &kbuf);
        return boolean(ProcessBuiltin.envMap().get(key) != null);
    }

    fn call(comptime name: []const u8, args: []const V) ?V {
        const eq = std.mem.eql;
        if (comptime eq(u8, name, "process_argv0")) return argv0(args);
        if (comptime eq(u8, name, "process_execArgv")) return execArgv(args);
        if (comptime eq(u8, name, "process_ppid")) return ppid(args);
        if (comptime eq(u8, name, "process_release")) return release(args);
        if (comptime eq(u8, name, "process_features")) return features(args);
        if (comptime eq(u8, name, "process_availableMemory")) return availableMemory(args);
        if (comptime eq(u8, name, "process_constrainedMemory")) return constrainedMemory(args);
        if (comptime eq(u8, name, "process_memoryUsage_rss")) return memoryUsageRss(args);
        if (comptime eq(u8, name, "process_emitWarning")) return emitWarning(args);
        if (comptime eq(u8, name, "process_env_delete")) return envDelete(args);
        if (comptime eq(u8, name, "process_env_has")) return envHas(args);
        if (comptime eq(u8, name, "process_set_title")) return ProcessBuiltin.setTitle(args);
        if (comptime eq(u8, name, "process_stdio_event_noop")) {
            Builtins.release(args);
            return .undef;
        }

        if (comptime std.mem.startsWith(u8, name, "process_stdin_")) {
            return ProcessStdin.call(name, args);
        }

        return null;
    }
};
