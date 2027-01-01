// Native node:http keep-alive connection pool (HttpAgentPool).
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const HttpSys = _zls.HttpSys;
var global_io: std.Io = undefined;
// @jex-zls:end

pub const HttpAgentPool = struct {
    const work_alloc = std.heap.smp_allocator;
    const max_total_idle: usize = 512;
    const max_idle_ns: i96 = 60 * std.time.ns_per_s;

    const IdleEntry = struct {
        agent_id: u64,
        host: []u8,
        port: u16,
        stream: std.Io.net.Stream,
        idle_since_ns: i96,
    };

    const ActiveSlot = struct { agent_id: u64, host: []u8, port: u16, count: usize };

    var mutex: std.Io.Mutex = .init;
    var cond: std.Io.Condition = .init;
    var idle: std.ArrayList(IdleEntry) = .empty;
    var active: std.ArrayList(ActiveSlot) = .empty;
    var idle_count: std.atomic.Value(usize) = .init(0);
    var shutting_down: bool = false;

    fn keyEq(a_id: u64, a_h: []const u8, a_p: u16, b_id: u64, b_h: []const u8, b_p: u16) bool {
        return a_id == b_id and a_p == b_p and std.ascii.eqlIgnoreCase(a_h, b_h);
    }

    fn closeStreamQuiet(s: std.Io.net.Stream) void {
        s.shutdown(global_io, .both) catch {};
        s.close(global_io);
    }

    fn dropIdle(ent: IdleEntry) void {
        closeStreamQuiet(ent.stream);
        work_alloc.free(ent.host);
    }

    fn isSocketDead(s: std.Io.net.Stream) bool {
        if (comptime @import("builtin").os.tag == .windows) {
            const w = std.os.windows;

            const PollHandle = extern struct { handle: w.HANDLE, events: u32, status: i32 };

            const PollInfo = extern struct { timeout: i64, count: u32, unique: u32, handles: [1]PollHandle };
            var ev: w.HANDLE = undefined;
            const ev_access: w.ACCESS_MASK = @bitCast(@as(u32, 0x1F0003));
            if (w.ntdll.NtCreateEvent(&ev, ev_access, null, .Synchronization, .FALSE) != .SUCCESS) {
                return false;
            }
            defer _ = w.ntdll.NtClose(ev);
            var pi: PollInfo = .{
                .timeout = 0,
                .count = 1,
                .unique = 0,
                .handles = .{.{ .handle = s.socket.handle, .events = 0x119, .status = 0 }},
            };
            var iosb: w.IO_STATUS_BLOCK = std.mem.zeroes(w.IO_STATUS_BLOCK);
            var pst = w.ntdll.NtDeviceIoControlFile(
                s.socket.handle,
                ev,
                null,
                null,
                &iosb,
                w.IOCTL.AFD.POLL,
                &pi,
                @sizeOf(PollInfo),
                &pi,
                @sizeOf(PollInfo),
            );
            if (pst == .PENDING) {
                _ = w.ntdll.NtWaitForSingleObject(ev, .FALSE, null);
                pst = iosb.u.Status;
            }
            if (pst == .TIMEOUT) return false;
            return pst != .SUCCESS or (pi.count > 0 and (pi.handles[0].events & 0x119) != 0);
        }
        var pfd = [1]std.posix.pollfd{.{ .fd = s.socket.handle, .events = std.posix.POLL.IN, .revents = 0 }};
        const n = std.posix.poll(&pfd, 0) catch return true;
        const mask = std.posix.POLL.IN | std.posix.POLL.HUP | std.posix.POLL.ERR | std.posix.POLL.NVAL;
        return n > 0 and (pfd[0].revents & mask) != 0;
    }

    fn findActiveLocked(id: u64, host: []const u8, port: u16) ?usize {
        for (active.items, 0..) |it, i| if (keyEq(it.agent_id, it.host, it.port, id, host, port)) return i;
        return null;
    }

    fn acquireSlot(id: u64, host: []const u8, port: u16, max_sockets: usize) !void {
        if (max_sockets == std.math.maxInt(usize)) return;
        mutex.lockUncancelable(global_io);
        defer mutex.unlock(global_io);
        while (!shutting_down) {
            const idx_opt = findActiveLocked(id, host, port);
            const cur_cnt: usize = if (idx_opt) |idx| active.items[idx].count else 0;
            if (cur_cnt < max_sockets) {
                if (idx_opt) |idx| {
                    active.items[idx].count += 1;
                } else {
                    active.append(work_alloc, .{
                        .agent_id = id,
                        .host = work_alloc.dupe(u8, host) catch @panic("out of memory"),
                        .port = port,
                        .count = 1,
                    }) catch @panic("out of memory");
                }
                return;
            }
            cond.waitUncancelable(global_io, &mutex);
        }
        return error.ConnectionResetByPeer;
    }

    fn releaseSlot(id: u64, host: []const u8, port: u16, max_sockets: usize) void {
        if (max_sockets == std.math.maxInt(usize)) return;
        mutex.lockUncancelable(global_io);
        if (findActiveLocked(id, host, port)) |idx| {
            if (active.items[idx].count <= 1) {
                work_alloc.free(active.swapRemove(idx).host);
            } else {
                active.items[idx].count -= 1;
            }
        }
        cond.broadcast(global_io);
        mutex.unlock(global_io);
    }

    fn pruneIdleLocked(now: i96) void {
        var i: usize = 0;
        while (i < idle.items.len) {
            if (now - idle.items[i].idle_since_ns > max_idle_ns or isSocketDead(idle.items[i].stream)) {
                dropIdle(idle.orderedRemove(i));
            } else {
                i += 1;
            }
        }
        idle_count.store(idle.items.len, .release);
    }

    fn reapDead() void {
        if (idle_count.load(.acquire) == 0) return;
        mutex.lockUncancelable(global_io);
        pruneIdleLocked(std.Io.Clock.awake.now(global_io).nanoseconds);
        mutex.unlock(global_io);
    }

    fn acquire(id: u64, host: []const u8, port: u16, fifo: bool) ?std.Io.net.Stream {
        mutex.lockUncancelable(global_io);
        defer mutex.unlock(global_io);
        if (shutting_down) return null;
        pruneIdleLocked(std.Io.Clock.awake.now(global_io).nanoseconds);
        var found: ?usize = null;
        for (idle.items, 0..) |it, i| {
            if (keyEq(it.agent_id, it.host, it.port, id, host, port) and (found == null or !fifo)) {
                found = i;
            }
        }
        const ent = idle.orderedRemove(found orelse return null);
        idle_count.store(idle.items.len, .release);
        work_alloc.free(ent.host);
        return ent.stream;
    }

    fn release(id: u64, host: []const u8, port: u16, stream: std.Io.net.Stream, max_free: usize) void {
        if (max_free == 0) return closeStreamQuiet(stream);
        var close_now = false;
        mutex.lockUncancelable(global_io);
        if (shutting_down or idle.items.len >= max_total_idle) {
            close_now = true;
        } else {
            var count: usize = 0;
            for (idle.items) |it| count += @intFromBool(keyEq(it.agent_id, it.host, it.port, id, host, port));
            if (count >= max_free) {
                close_now = true;
            } else {
                idle.append(work_alloc, .{
                    .agent_id = id,
                    .host = work_alloc.dupe(u8, host) catch @panic("out of memory"),
                    .port = port,
                    .stream = stream,
                    .idle_since_ns = std.Io.Clock.awake.now(global_io).nanoseconds,
                }) catch @panic("out of memory");
                idle_count.store(idle.items.len, .release);
            }
        }
        mutex.unlock(global_io);
        if (close_now) closeStreamQuiet(stream);
    }

    fn destroyAgent(id: u64) void {
        mutex.lockUncancelable(global_io);
        var i: usize = 0;
        while (i < idle.items.len) {
            if (idle.items[i].agent_id == id) {
                dropIdle(idle.orderedRemove(i));
            } else {
                i += 1;
            }
        }
        idle_count.store(idle.items.len, .release);
        mutex.unlock(global_io);
    }

    fn beginShutdown() void {
        mutex.lockUncancelable(global_io);
        shutting_down = true;
        cond.broadcast(global_io);
        mutex.unlock(global_io);
    }

    fn cleanup() void {
        mutex.lockUncancelable(global_io);
        var saved_idle = idle;
        idle = .empty;
        idle_count.store(0, .release);
        var saved_active = active;
        active = .empty;
        shutting_down = false;
        cond.broadcast(global_io);
        mutex.unlock(global_io);
        for (saved_idle.items) |ent| dropIdle(ent);
        saved_idle.deinit(work_alloc);
        for (saved_active.items) |slot| work_alloc.free(slot.host);
        saved_active.deinit(work_alloc);
    }

    fn resolveHost(host: []const u8, port: u16) !std.Io.net.IpAddress {
        if (std.Io.net.IpAddress.parse(host, port)) |parsed| {
            return parsed;
        } else |_| {}
        if (std.ascii.eqlIgnoreCase(host, "localhost")) return .{ .ip4 = .loopback(port) };
        const hn = try std.Io.net.HostName.init(host);
        var res_buf: [16]std.Io.net.HostName.LookupResult = undefined;
        var q = std.Io.Queue(std.Io.net.HostName.LookupResult).init(&res_buf);
        var canon_buf: [std.Io.net.HostName.max_len]u8 = undefined;
        const lookup_res = hn.lookup(global_io, &q, .{ .port = port, .canonical_name_buffer = &canon_buf });
        var found: ?std.Io.net.IpAddress = null;
        while (q.getOneUncancelable(global_io)) |item| {
            if (item == .address and found == null) found = item.address;
        } else |_| {}
        if (found) |a| return a;
        try lookup_res;
        return error.UnknownHostName;
    }

    fn connectTcp(host: []const u8, port: u16) !std.Io.net.Stream {
        const addr = try resolveHost(host, port);
        const stream = try addr.connect(global_io, .{ .mode = .stream, .protocol = .tcp });
        if (comptime @import("builtin").os.tag != .windows) {
            HttpSys.setTcpNoDelay(stream.socket.handle);
        }
        return stream;
    }
};
