// Native node:net TCP/Unix Socket object, background I/O worker, and event-loop runtime.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const feat = _zls.feat;
const BufferBuiltin = _zls.BufferBuiltin;
const BufferEncoding = _zls.BufferEncoding;
const Collection = _zls.Collection;
const NetEventList = _zls.NetEventList;
const NetServerObj = _zls.NetServerObj;
const NetUnix = _zls.NetUnix;
const RtHelpers = _zls.RtHelpers;
const V = _zls.V;
const boolean = _zls.boolean;
const effectiveLocalAddr = _zls.effectiveLocalAddr;
const makeNetErr = _zls.makeNetErr;
const mapNetErr = _zls.mapNetErr;
const netWakeLoop = _zls.netWakeLoop;
const readUnixStreamWindows = _zls.readUnixStreamWindows;
const resolveHostIp = _zls.resolveHostIp;
const writeTcpStream = _zls.writeTcpStream;
var allocator: std.mem.Allocator = undefined;
var global_io: std.Io = undefined;
var pending: ?V = null;
// @jex-zls:end
pub const NetSocketObj = struct {
    const work_alloc = std.heap.smp_allocator;
    const ev_names = [_][]const u8{ "connect", "data", "end", "close", "error" };

    const Flags = packed struct {
        half_open: bool = false,
        has_conn: bool = false,
        connecting: bool = false,
        readable: bool = false,
        writable: bool = false,
        write_ended: bool = false,
        destroyed: bool = false,
        end_emitted: bool = false,
        had_err: bool = false,
        is_unix: bool = false,
    };

    listeners: [5]NetEventList = @splat(.{}),
    f: Flags = .{},
    pending_err: V = .undef,
    encoding: ?BufferEncoding = null,
    remote_addr: ?std.Io.net.IpAddress = null,
    local_addr: ?std.Io.net.IpAddress = null,
    bytes_read: usize = 0,
    bytes_written: usize = 0,
    buffered_in: std.ArrayList([]u8) = .empty,
    worker_thread: ?std.Thread = null,
    target_host: []u8 = &.{},
    target_unix_path: []u8 = &.{},
    target_port: u16 = 0,
    io_mutex: std.Io.Mutex = .init,
    stream: ?std.Io.net.Stream = null,
    connected: bool = false,
    pending_end: bool = false,
    out_queue: std.ArrayList(u8) = .empty,
    ev_mutex: std.Io.Mutex = .init,
    in_chunks: std.ArrayList([]u8) = .empty,
    connect_ok: std.atomic.Value(bool) = .init(false),
    stopping: std.atomic.Value(bool) = .init(false),
    reader_done: std.atomic.Value(bool) = .init(false),
    eof: bool = false,
    err_code: ?[]const u8 = null,
    err_syscall: []const u8 = "read",
    err_msg: []u8 = &.{},

    fn clearListeners(self: *NetSocketObj) void {
        NetEventList.clearAll(&self.listeners);
        self.pending_err.replace(.undef);
    }

    fn reaches(self: *const NetSocketObj, target: *Collection) bool {
        return (if (self.pending_err.storage()) |n| n.reaches(target) else false) or
            NetEventList.reachesAll(&self.listeners, target);
    }

    fn readyStateStr(self: *const NetSocketObj) []const u8 {
        if (self.f.connecting) {
            return "opening";
        } else if (self.f.readable and self.f.writable) {
            return "open";
        } else if (self.f.readable) {
            return "readOnly";
        } else if (self.f.writable) {
            return "writeOnly";
        } else {
            return "closed";
        }
    }

    fn markClosed(self: *NetSocketObj) void {
        self.f = .{
            .half_open = self.f.half_open,
            .has_conn = self.f.has_conn,
            .write_ended = true,
            .destroyed = true,
            .end_emitted = self.f.end_emitted,
            .had_err = self.f.had_err,
            .is_unix = self.f.is_unix,
        };
    }

    fn setErrCode(self: *NetSocketObj, syscall: []const u8, code: []const u8) bool {
        self.ev_mutex.lockUncancelable(global_io);
        defer self.ev_mutex.unlock(global_io);
        if (self.err_code == null) {
            self.err_code = code;
            self.err_syscall = syscall;
            self.err_msg = std.fmt.allocPrint(work_alloc, "{s} {s}", .{ syscall, code }) catch
                @panic("out of memory");
        }

        return false;
    }

    fn setError(self: *NetSocketObj, syscall: []const u8, err: anyerror) bool {
        return self.setErrCode(syscall, mapNetErr(err));
    }

    fn requestStop(self: *NetSocketObj) void {
        self.stopping.store(true, .release);
        self.io_mutex.lockUncancelable(global_io);
        defer self.io_mutex.unlock(global_io);
        if (self.stream) |s| s.shutdown(global_io, .both) catch {};
    }

    fn stop(self: *NetSocketObj, _: bool) void {
        self.requestStop();
        if (self.worker_thread) |t| t.join();
        if (self.stream) |s| s.close(global_io);
        self.worker_thread = null;
        self.stream = null;
        self.f.has_conn = false;
        self.connected = false;
        inline for (.{ &self.target_host, &self.target_unix_path, &self.err_msg }) |p| {
            RtHelpers.freeBytes(work_alloc, p.*);
            p.* = &.{};
        }

        self.out_queue.clearAndFree(work_alloc);
        for (self.in_chunks.items) |c| work_alloc.free(c);
        self.in_chunks.clearAndFree(work_alloc);
    }

    fn deinit(self: *NetSocketObj) void {
        if (std.mem.indexOfScalar(*NetSocketObj, NetRuntime.all_sockets.items, self)) |i| {
            _ = NetRuntime.all_sockets.swapRemove(i);
        }

        self.stop(true);
        self.clearListeners();
        for (self.buffered_in.items) |c| allocator.free(c);
        self.buffered_in.deinit(allocator);
        allocator.destroy(self);
    }

    fn flushBuffered(self: *NetSocketObj) void {
        while (self.buffered_in.items.len > 0 and pending == null and self.listeners[1].items.items.len > 0) {
            const raw = self.buffered_in.orderedRemove(0);
            const v = b152: {
                if (self.encoding) |e| {
                    break :b152 BufferBuiltin.decodeBytes(raw, e);
                } else {
                    break :b152 BufferBuiltin.makeFromRaw(raw, true);
                }
            };
            if (self.encoding != null) allocator.free(raw);
            defer v.drop();
            self.listeners[1].emit(&.{v});
        }
    }

    fn connectPhase(self: *NetSocketObj) bool {
        var remote_ip: ?std.Io.net.IpAddress = null;
        const stream = if (self.f.is_unix) NetUnix.connectUnix(self.target_unix_path) catch |err|
            return self.setErrCode("connect", NetUnix.mapConnectErr(err)) else blk: {
            remote_ip = resolveHostIp(self.target_host, self.target_port, null) catch |err|
                return self.setError("getaddrinfo", err);
            break :blk remote_ip.?.connect(global_io, .{ .mode = .stream, .protocol = .tcp }) catch |err|
                return self.setError("connect", err);
        };
        self.io_mutex.lockUncancelable(global_io);
        defer self.io_mutex.unlock(global_io);
        if (self.stopping.load(.acquire)) {
            stream.close(global_io);

            return false;
        }

        self.stream = stream;
        self.connected = true;
        self.remote_addr = remote_ip;
        self.local_addr = if (remote_ip) |addr| effectiveLocalAddr(
            stream.socket.address,
            addr,
        ) else null;
        self.connect_ok.store(true, .release);
        netWakeLoop();
        if (self.out_queue.items.len > 0) writeTcpStream(stream, self.out_queue.items) catch |err| {
            _ = self.setError("write", err);
        };
        self.out_queue.clearAndFree(work_alloc);
        if (self.pending_end) {
            self.pending_end = false;
            stream.shutdown(global_io, .send) catch {};
        }

        return true;
    }

    fn socketWorker(sock: *NetSocketObj) void {
        defer {
            sock.reader_done.store(true, .release);
            netWakeLoop();
        }
        if ((sock.target_host.len > 0 or sock.target_unix_path.len > 0) and !sock.connectPhase()) {
            return;
        }
        const s = sock.stream orelse return;
        var rbuf: [8192]u8 = undefined;
        if (comptime @import("builtin").os.tag == .windows) {
            if (sock.f.is_unix or comptime feat.cp_ipc) {
                return readUnixStreamWindows(sock, s, &rbuf);
            }
        }
        var sr = s.reader(global_io, &rbuf);
        while (!sock.stopping.load(.acquire)) {
            const chunk = sr.interface.peekGreedy(1) catch |err| {
                if (err == error.EndOfStream) {
                    sock.eof = true;
                } else if (!sock.stopping.load(.acquire)) _ =
                    sock.setError("read", sr.err orelse error.ConnectionResetByPeer);
                break;
            };
            const copy = work_alloc.dupe(u8, chunk) catch @panic("out of memory");
            sr.interface.toss(chunk.len);
            sock.ev_mutex.lockUncancelable(global_io);
            sock.in_chunks.append(work_alloc, copy) catch @panic("out of memory");
            sock.ev_mutex.unlock(global_io);
            netWakeLoop();
        }
    }
};

pub const NetRuntime = struct {
    const work_alloc = std.heap.smp_allocator;
    var active_servers: std.ArrayList(*Collection) = .empty;
    var active_sockets: std.ArrayList(*Collection) = .empty;
    var all_servers: std.ArrayList(*NetServerObj) = .empty;
    var all_sockets: std.ArrayList(*NetSocketObj) = .empty;

    fn hasActive() bool {
        return active_servers.items.len > 0 or active_sockets.items.len > 0;
    }

    fn addActive(list: *std.ArrayList(*Collection), col: *Collection) void {
        if (std.mem.indexOfScalar(*Collection, list.items, col) == null) {
            list.append(allocator, col.read().asCol()) catch @panic("out of memory");
        }
    }

    fn acceptStream(srv: *NetServerObj, stream: std.Io.net.Stream) void {
        const u = srv.unix_path.len > 0;
        const sock = allocator.create(NetSocketObj) catch @panic("out of memory");
        sock.* = .{
            .f = .{
                .half_open = srv.f.half_open,
                .has_conn = true,
                .readable = true,
                .writable = true,
                .is_unix = u,
            },
            .remote_addr = if (u) null else stream.socket.address,
            .local_addr = if (u) null else effectiveLocalAddr(
                srv.bound_addr,
                stream.socket.address,
            ),
            .stream = stream,
            .connected = true,
        };
        all_sockets.append(allocator, sock) catch @panic("out of memory");
        const sock_v = Collection.makeNetSocket(sock);
        defer sock_v.drop();
        addActive(&active_sockets, sock_v.asCol());
        srv.listeners[1].emit(&.{sock_v});
        if (pending != null or
            sock.f.destroyed)
        {
            sock.reader_done.store(true, .release);
        } else sock.worker_thread = std.Thread.spawn(
            .{},
            NetSocketObj.socketWorker,
            .{sock},
        ) catch
            @panic("thread spawn failed");
    }

    fn deliverPendingErr(err_slot: *V, list: *NetEventList) void {
        const ev = err_slot.*;
        err_slot.* = .undef;
        if (pending != null) {
            ev.drop();
        } else if (list.items.items.len == 0) {
            pending = ev;
        } else {
            defer ev.drop();
            list.emit(&.{ev});
        }
    }

    fn pollServer(srv_col: *Collection) bool {
        const srv = srv_col.data.net_server.?;
        if (!srv.pending_err.isUndef()) {
            deliverPendingErr(&srv.pending_err, &srv.listeners[3]);
            if (!srv.f.listening) {
                srv.clearListeners();
                if (std.mem.indexOfScalar(*Collection, active_servers.items, srv_col)) |i| {
                    active_servers.orderedRemove(i).drop();
                }
            }
            return true;
        }
        var did = srv.f.emit_listening;
        if (srv.f.emit_listening) {
            srv.f.emit_listening = false;
            srv.listeners[0].emit(&.{});
        }
        srv.queue_mutex.lockUncancelable(global_io);
        var batch = srv.accepted;
        srv.accepted = .empty;
        srv.queue_mutex.unlock(global_io);
        defer batch.deinit(work_alloc);
        if (batch.items.len > 0) did = true;
        for (batch.items) |stream| if (pending != null or
            srv.f.closed) stream.close(global_io) else acceptStream(srv, stream);
        if (pending == null and srv.f.closed) {
            srv.listeners[2].emit(&.{});
            srv.clearListeners();
            if (std.mem.indexOfScalar(*Collection, active_servers.items, srv_col)) |i| {
                active_servers.orderedRemove(i).drop();
            }
            return true;
        }
        return did;
    }

    fn finishSocketClose(sock_col: *Collection, sock: *NetSocketObj) void {
        sock.stop(true);
        sock.markClosed();
        if (!sock.pending_err.isUndef()) {
            sock.f.had_err = true;
            deliverPendingErr(&sock.pending_err, &sock.listeners[4]);
        }
        if (pending == null) sock.listeners[3].emit(&.{boolean(sock.f.had_err)});
        sock.clearListeners();
        if (std.mem.indexOfScalar(*Collection, active_sockets.items, sock_col)) |i| {
            active_sockets.orderedRemove(i).drop();
        }
    }

    fn pollSocket(sock_col: *Collection) bool {
        const sock = sock_col.data.net_socket.?;
        if (!sock.f.has_conn) {
            if (sock.f.destroyed) finishSocketClose(sock_col, sock);
            return sock.f.destroyed;
        }
        var did = false;
        if (sock.connect_ok.swap(false, .acq_rel) and !sock.f.destroyed) {
            sock.f.connecting = false;
            sock.f.readable = true;
            sock.f.writable = !sock.f.write_ended;
            sock.listeners[0].emit(&.{});
            did = true;
        }
        while (true) {
            const done = sock.reader_done.load(.acquire);
            sock.ev_mutex.lockUncancelable(global_io);
            var chunks = sock.in_chunks;
            sock.in_chunks = .empty;
            sock.ev_mutex.unlock(global_io);
            defer chunks.deinit(work_alloc);
            if (chunks.items.len == 0) {
                if (!done) return did;
                break;
            }
            for (chunks.items) |c| {
                defer work_alloc.free(c);
                if (pending == null and !sock.f.destroyed) {
                    sock.bytes_read += c.len;
                    sock.buffered_in.append(
                        allocator,
                        allocator.dupe(u8, c) catch @panic("out of memory"),
                    ) catch
                        @panic("out of memory");
                    sock.flushBuffered();
                    did = true;
                }
            }
        }
        if (sock.err_code) |code| {
            if (pending == null and sock.pending_err.isUndef()) {
                sock.pending_err = makeNetErr(code, sock.err_syscall, sock.err_msg);
            }
        } else {
            if (sock.eof and !sock.f.end_emitted and !sock.f.destroyed) {
                sock.f.readable = false;
                sock.f.end_emitted = true;
                if (pending == null) sock.flushBuffered();
                if (pending == null) sock.listeners[2].emit(&.{});
                did = true;
            }
            if (sock.f.half_open and sock.f.writable and !sock.f.destroyed) {
                if (sock.worker_thread) |t| t.join();
                sock.worker_thread = null;
                return did;
            }
            if (sock.stream) |s| {
                if (!sock.f.write_ended) s.shutdown(global_io, .send) catch {};
            }
        }
        finishSocketClose(sock_col, sock);
        return true;
    }

    fn poll() bool {
        var did = false;
        var snap: std.ArrayList(*Collection) = .empty;
        defer snap.deinit(allocator);
        inline for (.{ .{ &active_servers, pollServer }, .{ &active_sockets, pollSocket } }) |p| {
            snap.clearRetainingCapacity();
            for (p[0].items) |c| {
                snap.append(allocator, c.read().asCol()) catch @panic("out of memory");
            }
            for (snap.items) |c| {
                defer c.drop();
                if (pending == null and p[1](c)) did = true;
            }
        }
        return did;
    }

    fn cleanup() void {
        inline for (.{
            .{ &active_servers, &all_servers, "net_server" },
            .{ &active_sockets, &all_sockets, "net_socket" },
        }) |p| {
            var list = p[0].*;
            p[0].* = .empty;
            for (list.items) |c| {
                @field(c.data, p[2]).?.stop(true);
                @field(c.data, p[2]).?.clearListeners();
                c.drop();
            }
            list.deinit(allocator);
            while (p[1].items.len > 0) p[1].pop().?.clearListeners();
            p[1].clearAndFree(allocator);
        }
    }
};
