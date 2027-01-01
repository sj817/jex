// Native node:child_process POSIX fork/exec spawn helpers (CpSpawnPosix).
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const CpSpawnExtra = _zls.CpSpawnExtra;
const ProcessBuiltin = _zls.ProcessBuiltin;
var allocator: std.mem.Allocator = undefined;
var global_io: std.Io = undefined;
// @jex-zls:end

pub const CpSpawnPosix = struct {
    const builtin = @import("builtin");
    const is_posix = CpSpawnExtra.is_posix;
    const max_stdio = CpSpawnExtra.max_stdio;
    const StdioMode = CpSpawnExtra.StdioMode;
    const SpawnResult = CpSpawnExtra.SpawnResult;

    fn closeFd(fd: std.posix.fd_t) void {
        if (comptime !is_posix) unreachable;
        if (fd >= 0) _ = std.posix.system.close(fd);
    }

    fn posixChildBail(err_fd: std.posix.fd_t, e: std.posix.E) noreturn {
        if (comptime !is_posix) unreachable;
        var code: [4]u8 = undefined;
        std.mem.writeInt(u32, &code, @intFromEnum(e), .little);
        _ = std.posix.system.write(err_fd, &code, 4);
        if (comptime builtin.os.tag == .linux and !builtin.link_libc) {
            std.os.linux.exit_group(127);
        } else {
            std.c._exit(127);
        }
    }

    fn posixChildRun(
        p_fds: *[max_stdio]std.posix.fd_t,
        c_fds: *[max_stdio]std.posix.fd_t,
        modes: *const [max_stdio]StdioMode,
        stdio_len: usize,
        err_fd_in: std.posix.fd_t,
        detached: bool,
        cwd_z: ?[:0]u8,
        argv_z: [*:null]const ?[*:0]const u8,
        envp: [*:null]const ?[*:0]const u8,
        prog: []const u8,
        path_env: []const u8,
    ) noreturn {
        if (comptime !is_posix) unreachable;
        if (detached) {
            if (comptime builtin.os.tag == .linux and !builtin.link_libc) {
                _ = std.os.linux.setsid();
            } else {
                _ = std.c.setsid();
            }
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

        const devnull = std.posix.system.open(
            "/dev/null",
            .{ .ACCMODE = .RDWR },
            @as(std.posix.mode_t, 0),
        );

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
        if (cwd_z) |cz| {
            const ce = std.posix.errno(std.posix.system.chdir(cz.ptr));
            if (ce != .SUCCESS) posixChildBail(err_fd, ce);
        }

        if (std.mem.indexOfScalar(u8, prog, '/') != null) {
            posixChildBail(err_fd, std.posix.errno(std.posix.system.execve(argv_z[0].?, argv_z, envp)));
        }

        var buf: [std.fs.max_path_bytes]u8 = undefined;
        var it = std.mem.splitScalar(u8, path_env, ':');
        var last_err: std.posix.E = .NOENT;

        while (it.next()) |dir| {
            const d = if (dir.len == 0) "." else dir;
            const full = std.fmt.bufPrintZ(&buf, "{s}/{s}", .{ d, prog }) catch continue;
            const e = std.posix.errno(std.posix.system.execve(full.ptr, argv_z, envp));
            if (e != .NOENT and e != .NOTDIR) last_err = e;
        }
        posixChildBail(err_fd, last_err);
    }

    fn spawnPosix(
        argv_list: []const []const u8,
        cwd: std.process.Child.Cwd,
        env_ptr: *const std.process.Environ.Map,
        modes: *const [max_stdio]StdioMode,
        stdio_len: usize,
        detached: bool,
    ) std.process.SpawnError!SpawnResult {
        if (comptime !is_posix) unreachable;
        var arena_st = std.heap.ArenaAllocator.init(allocator);
        defer arena_st.deinit();
        const arena = arena_st.allocator();
        const argv_z = try arena.allocSentinel(?[*:0]const u8, argv_list.len, null);
        for (argv_list, 0..) |a, i| argv_z[i] = try arena.dupeZ(u8, a);
        const env_block = try env_ptr.createPosixBlock(arena, .{});
        const cwd_z: ?[:0]u8 = if (cwd == .path)
            try arena.dupeZ(u8, cwd.path)
        else
            null;
        var err_pipe: [2]std.posix.fd_t = undefined;

        if (std.posix.errno(std.posix.system.pipe(&err_pipe)) != .SUCCESS) {
            return error.SystemResources;
        }

        inline for (err_pipe) |fd| {
            _ = std.posix.system.fcntl(fd, std.posix.F.SETFD, @as(u32, std.posix.FD_CLOEXEC));
        }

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
            const rc = if (i < 3)
                std.posix.system.pipe(&pair)
            else
                std.posix.system.socketpair(std.posix.AF.UNIX, std.posix.SOCK.STREAM, 0, &pair);
            if (std.posix.errno(rc) != .SUCCESS) return error.SystemResources;
            p_fds[i] = if (i == 0) pair[1] else pair[0];
            c_fds[i] = if (i == 0) pair[0] else pair[1];
            _ = std.posix.system.fcntl(p_fds[i], std.posix.F.SETFD, @as(u32, std.posix.FD_CLOEXEC));
        };

        const path_env = env_ptr.get("PATH") orelse ProcessBuiltin.envMap().get("PATH") orelse "/usr/local/bin:/usr/bin:/bin";
        const frc = std.posix.system.fork();

        if (std.posix.errno(frc) != .SUCCESS) return error.SystemResources;
        if (frc == 0) {
            posixChildRun(
                &p_fds,
                &c_fds,
                modes,
                stdio_len,
                err_pipe[1],
                detached,
                cwd_z,
                argv_z.ptr,
                @ptrCast(env_block.slice.ptr),
                argv_list[0],
                path_env,
            );
        }

        const pid: std.posix.pid_t = @intCast(frc);
        closeFd(err_pipe[1]);
        for (0..stdio_len) |i| {
            closeFd(c_fds[i]);
            c_fds[i] = -1;
        }

        var ebuf: [4]u8 = undefined;
        var epos: usize = 0;
        while (epos < ebuf.len) {
            const rn = std.posix.system.read(err_pipe[0], ebuf[epos..].ptr, ebuf.len - epos);
            const rerr = std.posix.errno(rn);
            if (rerr == .INTR) continue;
            if (rerr != .SUCCESS or rn == 0) break;
            epos += @intCast(rn);
        }
        closeFd(err_pipe[0]);

        if (epos == 4) {
            for (0..stdio_len) |i| closeFd(p_fds[i]);
            var ch = std.process.Child{
                .id = pid,
                .thread_handle = {},
                .stdin = null,
                .stdout = null,
                .stderr = null,
                .request_resource_usage_statistics = false,
            };
            _ = ch.wait(global_io) catch {};
            return switch (@as(std.posix.E, @enumFromInt(std.mem.readInt(u32, &ebuf, .little)))) {
                .ACCES, .PERM => error.AccessDenied,
                .NOMEM, .AGAIN => error.SystemResources,
                else => error.FileNotFound,
            };
        }

        const f_in: ?std.Io.File = if (p_fds[0] >= 0)
            .{ .handle = p_fds[0], .flags = .{ .nonblocking = false } }
        else
            null;
        const f_out: ?std.Io.File = if (p_fds[1] >= 0)
            .{ .handle = p_fds[1], .flags = .{ .nonblocking = false } }
        else
            null;
        const f_err: ?std.Io.File = if (p_fds[2] >= 0)
            .{ .handle = p_fds[2], .flags = .{ .nonblocking = false } }
        else
            null;
        var res = SpawnResult{
            .child = .{
                .id = pid,
                .thread_handle = {},
                .stdin = f_in,
                .stdout = f_out,
                .stderr = f_err,
                .request_resource_usage_statistics = false,
            },
        };

        for (3..stdio_len) |i| if (p_fds[i] >= 0) {
            res.extras[i] = p_fds[i];
        };

        return res;
    }
};
