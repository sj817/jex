// Native Node.js-compatible process global and stdio helpers.
const ProcessBuiltin = struct {
    const builtin = @import("builtin");

    const WinProc = if (builtin.os.tag == .windows) struct {
        extern "kernel32" fn GetCurrentProcessId() callconv(.winapi) u32;
    } else struct {};

    var environ_map: *std.process.Environ.Map = undefined;

    fn init(env_map: *std.process.Environ.Map) void {
        environ_map = env_map;
    }

    fn platformName() []const u8 {
        return switch (builtin.os.tag) {
            .windows => "win32",
            .macos => "darwin",
            .linux => "linux",
            .freebsd => "freebsd",
            else => @tagName(builtin.os.tag),
        };
    }

    fn archName() []const u8 {
        return switch (builtin.cpu.arch) {
            .x86_64 => "x64",
            .aarch64 => "arm64",
            .x86 => "ia32",
            .arm => "arm",
            else => @tagName(builtin.cpu.arch),
        };
    }

    fn getPid() V {
        const pid: u64 = if (builtin.os.tag == .windows)
            WinProc.GetCurrentProcessId()
        else
            @intCast(std.c.getpid());
        return num(@floatFromInt(pid));
    }

    fn getArgv() V {
        const total = if (argv.len == 0) 2 else argv.len + 1;
        const arr = Collection.make(true, &.{});
        arr.collection.items = allocator.alloc(V, total) catch @panic("out of memory");
        const exe: V = if (argv.len > 0) str(argv[0]) else str("");
        arr.collection.items[0] = exe;
        arr.collection.items[1] = exe;
        if (argv.len > 1) {
            for (argv[1..], 2..) |a, i| arr.collection.items[i] = str(a);
        }
        return arr;
    }

    fn getEnvObject() V {
        var pack: Pack = .{};
        defer pack.free();
        var it = environ_map.iterator();
        while (it.next()) |pair| {
            const k = String.adopt(allocator.dupe(u8, pair.key_ptr.*) catch @panic("out of memory"));
            const v = String.adopt(allocator.dupe(u8, pair.value_ptr.*) catch @panic("out of memory"));
            pack.add(k);
            pack.add(v);
        }
        return Collection.make(false, pack.values.items);
    }

    fn envGet(args: []const V) V {
        defer Builtins.release(args);
        var buf: [64]u8 = undefined;
        const key = Collection.property(Builtins.arg(args, 0), &buf);
        const found = environ_map.get(key) orelse return .undef;
        return String.adopt(allocator.dupe(u8, found) catch @panic("out of memory"));
    }

    fn envSet(args: []const V) V {
        if (!use_arc) fail("process.env writes require ARC");
        defer Builtins.release(args);
        var kbuf: [64]u8 = undefined;
        var vbuf: [64]u8 = undefined;
        const key = Collection.property(Builtins.arg(args, 0), &kbuf);
        const val = Builtins.asText(Builtins.arg(args, 1), &vbuf);
        environ_map.put(key, val) catch @panic("out of memory");
        return String.adopt(allocator.dupe(u8, val) catch @panic("out of memory"));
    }

    fn cwd(args: []const V) V {
        defer Builtins.release(args);
        var buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
        const n = std.process.currentPath(global_io, &buf) catch
            return Flow.throwError("Error", "failed to read current working directory");
        return String.adopt(allocator.dupe(u8, buf[0..n]) catch @panic("out of memory"));
    }

    fn chdir(args: []const V) V {
        defer Builtins.release(args);
        const target = Builtins.arg(args, 0);
        if (target != .str) return Flow.throwError("TypeError", "process.chdir path must be a string");
        std.process.setCurrentPath(global_io, target.str.bytes) catch |err|
            return NodeFs.throwFsError(err, "chdir", target.str.bytes);
        return .undef;
    }

    fn exit(args: []const V) V {
        defer Builtins.release(args);
        const code_arg = Builtins.arg(args, 0);
        const code: u8 = if (code_arg == .undef) 0 else @truncate(NumberBuiltin.toUint32(NumberBuiltin.toNumber(code_arg)));
        output.flush() catch {};
        std.process.exit(code);
    }

    fn writeStream(args: []const V, is_stderr: bool) V {
        defer Builtins.release(args);
        const data = Builtins.arg(args, 0);
        var tmp: [64]u8 = undefined;
        const bytes: []const u8 = if (data == .collection and data.collection.kind == .bytes)
            data.collection.bytes.?.slice()
        else
            Builtins.asText(data, &tmp);
        if (is_stderr) {
            var sbuf: [1024]u8 = undefined;
            var err_w = std.Io.File.Writer.init(.stderr(), global_io, &sbuf);
            err_w.interface.writeAll(bytes) catch @panic("stderr");
            err_w.interface.flush() catch @panic("stderr");
        } else {
            output.writeAll(bytes) catch @panic("stdout");
            output.flush() catch @panic("stdout");
        }
        return boolean(true);
    }
};
