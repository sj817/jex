// Native node:os module built-in implementation.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const feat = _zls.feat;
const BufferBuiltin = _zls.BufferBuiltin;
const Builtins = _zls.Builtins;
const Collection = _zls.Collection;
const Pack = _zls.Pack;
const ProcessBuiltin = _zls.ProcessBuiltin;
const String = _zls.String;
const V = _zls.V;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var global_io: std.Io = undefined;
// @jex-zls:end
pub const NodeOs = struct {
    const builtin = @import("builtin");

    const MemoryStatusEx = extern struct {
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

    const RtlOsVersionInfoW = extern struct {
        dwOSVersionInfoSize: u32,
        dwMajorVersion: u32,
        dwMinorVersion: u32,
        dwBuildNumber: u32,
        dwPlatformId: u32,
        szCSDVersion: [128]u16,
    };

    const WinOs = if (builtin.os.tag == .windows) struct {
        extern "kernel32" fn GlobalMemoryStatusEx(lpBuffer: *MemoryStatusEx) callconv(.winapi) i32;
        extern "kernel32" fn GetTickCount64() callconv(.winapi) u64;
        extern "ntdll" fn RtlGetVersion(lpVersionInformation: *RtlOsVersionInfoW) callconv(.winapi) i32;
    } else struct {};

    fn eol() V {
        return str(if (builtin.os.tag == .windows) "\r\n" else "\n");
    }

    fn devNull() V {
        return str(if (builtin.os.tag == .windows) "\\\\.\\nul" else "/dev/null");
    }

    fn platform(args: []const V) V {
        defer Builtins.release(args);
        return str(ProcessBuiltin.platformName());
    }

    fn arch(args: []const V) V {
        defer Builtins.release(args);
        return str(ProcessBuiltin.archName());
    }

    fn machine(args: []const V) V {
        defer Builtins.release(args);
        return str(switch (builtin.cpu.arch) {
            .x86_64 => "x86_64",
            .aarch64 => "arm64",
            .x86 => "i686",
            else => @tagName(builtin.cpu.arch),
        });
    }

    fn osType(args: []const V) V {
        defer Builtins.release(args);
        return str(switch (builtin.os.tag) {
            .windows => "Windows_NT",
            .macos => "Darwin",
            .linux => "Linux",
            else => @tagName(builtin.os.tag),
        });
    }

    fn endianness(args: []const V) V {
        defer Builtins.release(args);
        return str(if (builtin.cpu.arch.endian() == .little) "LE" else "BE");
    }

    fn trimTrailingSep(s: []const u8) []const u8 {
        var end = s.len;
        if (builtin.os.tag == .windows) {
            while (end > 1 and (s[end - 1] == '\\' or s[end - 1] == '/')) {
                if (end == 3 and s[1] == ':') break;
                end -= 1;
            }
        } else {
            while (end > 1 and s[end - 1] == '/') end -= 1;
        }
        return s[0..end];
    }

    fn tmpdir(args: []const V) V {
        defer Builtins.release(args);
        if (builtin.os.tag == .windows) {
            const raw = ProcessBuiltin.envMap().get("TEMP") orelse
                ProcessBuiltin.envMap().get("TMP") orelse blk: {
                const win_root = ProcessBuiltin.envMap().get("SystemRoot") orelse
                    ProcessBuiltin.envMap().get("windir");
                if (win_root) |root| {
                    return String.concat(trimTrailingSep(root), "\\temp");
                }
                break :blk "C:\\Windows\\Temp";
            };
            return String.adopt(allocator.dupe(u8, trimTrailingSep(raw)) catch @panic("out of memory"));
        }
        const raw = ProcessBuiltin.envMap().get("TMPDIR") orelse
            ProcessBuiltin.envMap().get("TMP") orelse
            ProcessBuiltin.envMap().get("TEMP") orelse "/tmp";
        return String.adopt(allocator.dupe(u8, trimTrailingSep(raw)) catch @panic("out of memory"));
    }

    fn homedirOwned() []u8 {
        if (builtin.os.tag == .windows) {
            if (ProcessBuiltin.envMap().get("USERPROFILE")) |p|
                return allocator.dupe(u8, p) catch @panic("out of memory");
            const drv = ProcessBuiltin.envMap().get("HOMEDRIVE") orelse "";
            const hp = ProcessBuiltin.envMap().get("HOMEPATH") orelse "";
            if (drv.len + hp.len > 0)
                return std.mem.concat(allocator, u8, &.{ drv, hp }) catch @panic("out of memory");
            return allocator.dupe(u8, "") catch @panic("out of memory");
        }
        const raw = ProcessBuiltin.envMap().get("HOME") orelse "";
        return allocator.dupe(u8, raw) catch @panic("out of memory");
    }

    fn homedir(args: []const V) V {
        defer Builtins.release(args);
        return String.adopt(homedirOwned());
    }

    fn hostname(args: []const V) V {
        defer Builtins.release(args);
        if (builtin.os.tag == .windows) {
            const raw = ProcessBuiltin.envMap().get("COMPUTERNAME") orelse "localhost";
            return String.adopt(allocator.dupe(u8, raw) catch @panic("out of memory"));
        }
        var buf: [std.posix.HOST_NAME_MAX]u8 = undefined;
        const raw = std.posix.gethostname(&buf) catch "localhost";
        return String.adopt(allocator.dupe(u8, raw) catch @panic("out of memory"));
    }

    fn cpuCount() usize {
        return std.Thread.getCpuCount() catch 1;
    }

    fn availableParallelism(args: []const V) V {
        defer Builtins.release(args);
        return Builtins.size(cpuCount());
    }

    fn cpus(args: []const V) V {
        defer Builtins.release(args);
        const n = cpuCount();
        var pack: Pack = .{};
        defer pack.free();
        for (0..n) |_| {
            pack.add(Collection.make(false, &.{ str("model"), str("native-cpu"), str("speed"), num(0) }));
        }
        return Collection.make(true, pack.values.items);
    }

    fn loadavg(args: []const V) V {
        defer Builtins.release(args);
        return Collection.make(true, &.{ num(0), num(0), num(0) });
    }

    fn queryWinMem() MemoryStatusEx {
        var ms: MemoryStatusEx = std.mem.zeroes(MemoryStatusEx);
        ms.dwLength = @sizeOf(MemoryStatusEx);
        _ = WinOs.GlobalMemoryStatusEx(&ms);
        return ms;
    }

    fn queryWinVer() RtlOsVersionInfoW {
        var info: RtlOsVersionInfoW = std.mem.zeroes(RtlOsVersionInfoW);
        info.dwOSVersionInfoSize = @sizeOf(RtlOsVersionInfoW);
        _ = WinOs.RtlGetVersion(&info);
        return info;
    }

    fn readMeminfoBytes(key: []const u8) u64 {
        var buf: [2048]u8 = undefined;
        const data = std.Io.Dir.cwd().readFile(global_io, "/proc/meminfo", &buf) catch return 0;
        var it = std.mem.splitScalar(u8, data, '\n');
        while (it.next()) |line| {
            if (!std.mem.startsWith(u8, line, key)) continue;
            const rest = std.mem.trimStart(u8, line[key.len..], " \t");
            var end: usize = 0;
            while (end < rest.len and std.ascii.isDigit(rest[end])) : (end += 1) {}
            if (end == 0) return 0;
            const kb = std.fmt.parseInt(u64, rest[0..end], 10) catch return 0;
            return kb * 1024;
        }
        return 0;
    }

    fn queryLinuxSysinfo() struct { total: u64, free: u64 } {
        var si: std.os.linux.Sysinfo = undefined;
        if (std.os.linux.syscall1(.sysinfo, @intFromPtr(&si)) != 0) return .{ .total = 0, .free = 0 };
        const unit: u64 = if (si.mem_unit > 0) @intCast(si.mem_unit) else 1;
        return .{ .total = @as(u64, si.totalram) * unit, .free = @as(u64, si.freeram) * unit };
    }

    fn totalmem(args: []const V) V {
        defer Builtins.release(args);
        if (builtin.os.tag == .windows) return num(@floatFromInt(queryWinMem().ullTotalPhys));
        if (comptime builtin.os.tag == .linux) {
            const t = queryLinuxSysinfo().total;
            if (t > 0) return num(@floatFromInt(t));
            return num(@floatFromInt(readMeminfoBytes("MemTotal:")));
        }
        return num(0);
    }

    fn freemem(args: []const V) V {
        defer Builtins.release(args);
        if (builtin.os.tag == .windows) return num(@floatFromInt(queryWinMem().ullAvailPhys));
        if (comptime builtin.os.tag == .linux) {
            const avail = readMeminfoBytes("MemAvailable:");
            if (avail > 0) return num(@floatFromInt(avail));
            return num(@floatFromInt(queryLinuxSysinfo().free));
        }
        return num(0);
    }

    fn uptime(args: []const V) V {
        defer Builtins.release(args);
        if (builtin.os.tag == .windows) {
            return num(@floatFromInt(WinOs.GetTickCount64() / 1000));
        }
        const ns = std.Io.Clock.awake.now(global_io).nanoseconds;
        const sec: i64 = if (ns > 0) @intCast(@divTrunc(ns, 1_000_000_000)) else 0;
        return num(@floatFromInt(sec));
    }

    fn release(args: []const V) V {
        defer Builtins.release(args);
        if (builtin.os.tag == .windows) {
            const info = queryWinVer();
            const out = std.fmt.allocPrint(allocator, "{d}.{d}.{d}", .{
                info.dwMajorVersion,
                info.dwMinorVersion,
                info.dwBuildNumber,
            }) catch @panic("out of memory");
            return String.adopt(out);
        } else {
            const uts = std.posix.uname();
            const rel = std.mem.sliceTo(&uts.release, 0);
            return String.adopt(allocator.dupe(u8, rel) catch @panic("out of memory"));
        }
    }

    fn version(args: []const V) V {
        defer Builtins.release(args);
        if (builtin.os.tag == .windows) {
            const info = queryWinVer();
            if (info.dwMajorVersion == 10) {
                if (info.dwBuildNumber >= 22000) return str("Windows 11");
                return str("Windows 10");
            }
            const out = std.fmt.allocPrint(allocator, "Windows NT {d}.{d}", .{
                info.dwMajorVersion,
                info.dwMinorVersion,
            }) catch @panic("out of memory");
            return String.adopt(out);
        } else {
            const uts = std.posix.uname();
            const ver = std.mem.sliceTo(&uts.version, 0);
            return String.adopt(allocator.dupe(u8, ver) catch @panic("out of memory"));
        }
    }

    fn wantsBuffer(opt: V) bool {
        if (!opt.isCol() or opt.asCol().kind != .object) return false;
        const slot = opt.asCol().lookup("encoding") orelse return false;
        return slot.isStr() and std.mem.eql(u8, slot.asStr().bytes, "buffer");
    }

    fn strOrBuf(bytes: []u8, as_buf: bool) V {
        if (as_buf) {
            if (comptime feat.binary) return BufferBuiltin.makeFromRaw(bytes, true);
        }
        return String.adopt(bytes);
    }

    fn userInfo(args: []const V) V {
        defer Builtins.release(args);
        const as_buf = wantsBuffer(Builtins.arg(args, 0));
        const home_v = strOrBuf(homedirOwned(), as_buf);
        if (builtin.os.tag == .windows) {
            const uname = ProcessBuiltin.envMap().get("USERNAME") orelse "user";
            const uname_v = strOrBuf(allocator.dupe(u8, uname) catch @panic("out of memory"), as_buf);
            return Collection.make(false, &.{
                str("uid"),      num(-1),
                str("gid"),      num(-1),
                str("username"), uname_v,
                str("homedir"),  home_v,
                str("shell"),    V.nil,
            });
        } else {
            const uname = ProcessBuiltin.envMap().get("USER") orelse
                ProcessBuiltin.envMap().get("LOGNAME") orelse "";
            const uname_v = strOrBuf(allocator.dupe(u8, uname) catch @panic("out of memory"), as_buf);
            const shell_v: V = if (ProcessBuiltin.envMap().get("SHELL")) |sh|
                strOrBuf(allocator.dupe(u8, sh) catch @panic("out of memory"), as_buf)
            else
                V.nil;
            return Collection.make(false, &.{
                str("uid"),      num(@floatFromInt(std.c.getuid())),
                str("gid"),      num(@floatFromInt(std.c.getgid())),
                str("username"), uname_v,
                str("homedir"),  home_v,
                str("shell"),    shell_v,
            });
        }
    }
};
