// Native node:os module built-in implementation.
const NodeOs = struct {
    const builtin = @import("builtin");

    fn eol() V {
        return str(if (builtin.os.tag == .windows) "\r\n" else "\n");
    }

    fn platform(args: []const V) V {
        defer Builtins.release(args);
        return str(ProcessBuiltin.platformName());
    }

    fn arch(args: []const V) V {
        defer Builtins.release(args);
        return str(ProcessBuiltin.archName());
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
            const raw = ProcessBuiltin.environ_map.get("TEMP") orelse
                ProcessBuiltin.environ_map.get("TMP") orelse blk: {
                if (ProcessBuiltin.environ_map.get("SystemRoot") orelse ProcessBuiltin.environ_map.get("windir")) |root| {
                    return String.concat(trimTrailingSep(root), "\\temp");
                }
                break :blk "C:\\Windows\\Temp";
            };
            return String.adopt(allocator.dupe(u8, trimTrailingSep(raw)) catch @panic("out of memory"));
        }
        const raw = ProcessBuiltin.environ_map.get("TMPDIR") orelse
            ProcessBuiltin.environ_map.get("TMP") orelse
            ProcessBuiltin.environ_map.get("TEMP") orelse "/tmp";
        return String.adopt(allocator.dupe(u8, trimTrailingSep(raw)) catch @panic("out of memory"));
    }

    fn homedir(args: []const V) V {
        defer Builtins.release(args);
        if (builtin.os.tag == .windows) {
            if (ProcessBuiltin.environ_map.get("USERPROFILE")) |p|
                return String.adopt(allocator.dupe(u8, p) catch @panic("out of memory"));
            const drv = ProcessBuiltin.environ_map.get("HOMEDRIVE") orelse "";
            const hp = ProcessBuiltin.environ_map.get("HOMEPATH") orelse "";
            if (drv.len + hp.len > 0) return String.concat(drv, hp);
            return str("");
        }
        const raw = ProcessBuiltin.environ_map.get("HOME") orelse "";
        return String.adopt(allocator.dupe(u8, raw) catch @panic("out of memory"));
    }

    fn hostname(args: []const V) V {
        defer Builtins.release(args);
        if (builtin.os.tag == .windows) {
            const raw = ProcessBuiltin.environ_map.get("COMPUTERNAME") orelse "localhost";
            return String.adopt(allocator.dupe(u8, raw) catch @panic("out of memory"));
        }
        var buf: [256]u8 = undefined;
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
};
