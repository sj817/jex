// Native node:child_process IPC handle adoption (NodeCpHandleAdopt).
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const feat = _zls.feat;
const Collection = _zls.Collection;
const JsonBuiltin = _zls.JsonBuiltin;
const NetRuntime = _zls.NetRuntime;
const NetServerObj = _zls.NetServerObj;
const NetSocketObj = _zls.NetSocketObj;
const NodeCpHandle = _zls.NodeCpHandle;
const RtHelpers = _zls.RtHelpers;
const V = _zls.V;
const fail = _zls.fail;
var allocator: std.mem.Allocator = undefined;
var pending: ?V = null;
// @jex-zls:end

pub const NodeCpHandleAdopt = struct {
    const kind_server = NodeCpHandle.kind_server;
    const kind_socket = NodeCpHandle.kind_socket;
    const closeRawHandle = NodeCpHandle.closeRawHandle;
    const is_windows = NodeCpHandle.is_windows;
    const DecodedMeta = NodeCpHandle.DecodedMeta;
    const decodeWire = NodeCpHandle.decodeWire;
    const Adopted = NodeCpHandle.Adopted;
    const WinHandle = NodeCpHandle.WinHandle;
    pub fn adoptSocket(dup_h: WinHandle, meta: DecodedMeta) V {
        if (comptime !is_windows or !feat.net) unreachable;
        const stream: std.Io.net.Stream = .{
            .socket = .{
                .handle = dup_h,
                .address = meta.addr1 orelse .{ .ip4 = .loopback(0) },
            },
        };

        const sock = allocator.create(NetSocketObj) catch @panic("out of memory");
        sock.* = .{
            .f = .{
                .half_open = meta.half_open,
                .has_conn = true,
                .readable = true,
                .writable = true,
                .is_unix = meta.is_unix,
            },
            .remote_addr = meta.addr1,
            .local_addr = meta.addr0,
            .stream = stream,
            .connected = true,
        };
        NetRuntime.all_sockets.append(allocator, sock) catch @panic("out of memory");
        const sock_v = Collection.makeNetSocket(sock);
        NetRuntime.addActive(&NetRuntime.active_sockets, sock_v.asCol());
        return sock_v;
    }

    pub fn adoptServer(dup_h: WinHandle, meta: DecodedMeta) V {
        if (comptime !is_windows or !feat.net) unreachable;
        const bound: std.Io.net.IpAddress = meta.addr0 orelse .{ .ip4 = .loopback(0) };
        const net_srv: std.Io.net.Server = .{
            .socket = .{ .handle = dup_h, .address = bound },
            .options = if (std.Io.net.Server.AcceptOptions != void)
                .{ .mode = .stream, .protocol = if (meta.is_unix) null else .tcp }
            else {},
        };

        const srv = allocator.create(NetServerObj) catch @panic("out of memory");
        srv.* = .{
            .f = .{ .half_open = meta.half_open, .listening = true },
            .bound_addr = bound,
            .unix_path = RtHelpers.dupeBytes(allocator, meta.unix_path),
            .unix_fs_path = RtHelpers.dupeBytes(NetServerObj.work_alloc, meta.unix_fs_path),
            .net_server = net_srv,
        };
        NetRuntime.all_servers.append(allocator, srv) catch @panic("out of memory");
        const srv_v = Collection.makeNetServer(srv);
        NetRuntime.addActive(&NetRuntime.active_servers, srv_v.asCol());
        return srv_v;
    }

    pub fn decodeAndAdopt(raw: []const u8) ?Adopted {
        const meta = decodeWire(raw) orelse return null;
        if (comptime !is_windows or !feat.net) {
            closeRawHandle(meta.raw_h);
            return null;
        }

        if (comptime !feat.json) fail("child_process IPC requires JSON runtime");
        if (meta.raw_h == 0) return null;
        const msg_v = JsonBuiltin.parse(&.{RtHelpers.makeStr(meta.json_bytes)});
        if (pending != null) {
            msg_v.drop();
            closeRawHandle(meta.raw_h);
            return null;
        }

        const dup_h: std.os.windows.HANDLE = @ptrFromInt(@as(usize, @intCast(meta.raw_h)));
        const handle_v = if (meta.kind == kind_socket)
            adoptSocket(dup_h, meta)
        else if (meta.kind == kind_server)
            adoptServer(dup_h, meta)
        else {
            msg_v.drop();
            closeRawHandle(meta.raw_h);
            return null;
        };

        return .{ .msg = msg_v, .handle = handle_v };
    }

    pub fn startAdopted(handle_v: V) void {
        if (comptime feat.net) {
            if (!handle_v.isCol()) return;
            if (handle_v.asCol().kind == .net_socket) {
                const sock = handle_v.asCol().data.net_socket.?;
                if (pending != null or sock.f.destroyed or sock.stream == null) {
                    sock.reader_done.store(true, .release);
                } else if (sock.worker_thread == null) {
                    sock.worker_thread = std.Thread.spawn(
                        .{},
                        NetSocketObj.socketWorker,
                        .{sock},
                    ) catch @panic("thread spawn failed");
                }
            } else if (handle_v.asCol().kind == .net_server) {
                const srv = handle_v.asCol().data.net_server.?;
                const can_spawn = pending == null and srv.f.listening and !srv.f.closed;
                if (can_spawn and srv.net_server != null and srv.accept_thread == null) {
                    srv.accept_thread = std.Thread.spawn(
                        .{},
                        NetServerObj.acceptWorker,
                        .{srv},
                    ) catch @panic("thread spawn failed");
                }
            }
        }
    }
};
