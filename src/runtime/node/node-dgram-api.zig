// Native node:dgram JS-facing APIs (NodeDgram).
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const BinaryViews = _zls.BinaryViews;
const Builtins = _zls.Builtins;
const Collection = _zls.Collection;
const DgramRuntime = _zls.DgramRuntime;
const DgramSockOpt = _zls.DgramSockOpt;
const DgramSocketObj = _zls.DgramSocketObj;
const Flow = _zls.Flow;
const NetEventList = _zls.NetEventList;
const NodeDgramOpts = _zls.NodeDgramOpts;
const RtHelpers = _zls.RtHelpers;
const V = _zls.V;
const boolean = _zls.boolean;
const fail = _zls.fail;
const makeAddrObj = _zls.makeAddrObj;
const makeNetErr = _zls.makeNetErr;
const num = _zls.num;
const resolveHostIp = _zls.resolveHostIp;
var allocator: std.mem.Allocator = undefined;
var global_io: std.Io = undefined;
var pending: ?V = null;
// @jex-zls:end

pub const NodeDgram = struct {
    const eq = std.mem.eql;

    fn parseType(arg: V) ?std.Io.net.IpAddress.Family {
        const t_v: V = if (arg.isStr())
            arg
        else if (arg.isCol() and arg.asCol().kind == .object)
            if (arg.asCol().lookup("type")) |s| s.* else .undef
        else
            .undef;
        if (t_v.isStr()) {
            if (eq(u8, t_v.asStr().bytes, "udp4")) return .ip4;
            if (eq(u8, t_v.asStr().bytes, "udp6")) return .ip6;
        }
        _ = RtHelpers.throwCodeError(
            "TypeError",
            "ERR_SOCKET_BAD_TYPE",
            "Bad socket type specified. Valid types are: udp4, udp6",
        );
        return null;
    }

    fn createSocket(args: []const V) V {
        if (!use_arc) fail("node:dgram requires ARC");
        defer Builtins.release(args);
        const fam = parseType(Builtins.arg(args, 0)) orelse return .undef;
        const ds = allocator.create(DgramSocketObj) catch @panic("out of memory");
        ds.* = .{ .family = fam };
        DgramRuntime.all_sockets.append(allocator, ds) catch @panic("out of memory");
        if (Builtins.arg(args, 1).isCall()) ds.listeners[1].add(args[1], false);
        return Collection.makeDgramSocket(ds);
    }

    fn getProperty(ds: *const DgramSocketObj, name: []const u8) V {
        _ = ds;
        const m1 = [_][]const u8{ "bind", "address", "send", "close", "on", "once", "off" };
        const m2 = [_][]const u8{ "removeListener", "setBroadcast", "setTTL", "setMulticastTTL" };
        const m3 = [_][]const u8{ "setMulticastLoopback", "setMulticastInterface", "addMembership" };
        const m4 = [_][]const u8{ "dropMembership", "getRecvBufferSize", "setRecvBufferSize" };
        const m5 = [_][]const u8{ "getSendBufferSize", "setSendBufferSize" };
        for (m1) |m| if (eq(u8, name, m)) fail("dgram.Socket methods require direct calls");
        for (m2) |m| if (eq(u8, name, m)) fail("dgram.Socket methods require direct calls");
        for (m3) |m| if (eq(u8, name, m)) fail("dgram.Socket methods require direct calls");
        for (m4) |m| if (eq(u8, name, m)) fail("dgram.Socket methods require direct calls");
        for (m5) |m| if (eq(u8, name, m)) fail("dgram.Socket methods require direct calls");
        return .undef;
    }

    fn bindSocket(base: V, port: u16, host_opt: ?[]const u8, cb: ?V) bool {
        const ds = base.asCol().data.dgram_socket.?;
        const host = host_opt orelse if (ds.family == .ip4) "0.0.0.0" else "::";
        const addr = resolveHostIp(host, port, ds.family) catch {
            _ = RtHelpers.throwCodeError("Error", "EADDRNOTAVAIL", "Invalid bind address");
            return false;
        };
        const sock = addr.bind(global_io, .{ .mode = .dgram, .protocol = .udp }) catch |err| {
            const code: []const u8 = if (err == error.AddressInUse)
                "EADDRINUSE"
            else
                "EADDRNOTAVAIL";
            if (ds.listeners[3].items.items.len == 0) {
                _ = RtHelpers.throwCodeError("Error", code, "Failed to bind UDP socket");
                return false;
            }
            const ev = makeNetErr(code, "bind", "Failed to bind UDP socket");
            defer ev.drop();
            for (ds.listeners[3].items.items) |it| DgramRuntime.schedule(it.cb, ev, null, 1);
            return false;
        };
        ds.socket = sock;
        ds.bound_addr = sock.address;
        ds.bound = true;
        ds.closed = false;
        ds.emit_listening = true;
        ds.stopping.store(false, .release);
        ds.recv_thread = std.Thread.spawn(
            .{},
            DgramSocketObj.recvWorker,
            .{ds},
        ) catch @panic("thread spawn failed");

        if (std.mem.indexOfScalar(*Collection, DgramRuntime.active_sockets.items, base.asCol()) == null) {
            DgramRuntime.active_sockets.append(
                allocator,
                base.read().asCol(),
            ) catch @panic("out of memory");
        }
        if (cb) |f| ds.listeners[0].add(f, true);
        return true;
    }

    fn handleBind(base: V, args: []const V) V {
        const ds = base.asCol().data.dgram_socket.?;
        if (ds.bound) {
            return RtHelpers.throwCodeError("Error", "ERR_SOCKET_ALREADY_BOUND", "Socket is already bound");
        }
        var port: u16 = 0;
        var host: ?[]const u8 = null;
        var cb: ?V = null;
        const a0 = Builtins.arg(args, 0);
        const a1 = Builtins.arg(args, 1);

        if (a0.isCall()) {
            cb = a0;
        } else if (a0.isCol() and a0.asCol().kind == .object) {
            if (a0.asCol().lookup("port")) |ps| {
                port = RtHelpers.parsePortOrThrow(ps.*) orelse return .undef;
            }
            if (a0.asCol().lookup("address")) |as| {
                if (as.isStr() and as.asStr().bytes.len > 0) {
                    host = as.asStr().bytes;
                }
            }
            if (a1.isCall()) cb = a1;
        } else {
            if (!a0.isUndef() and !a0.isNil()) {
                port = RtHelpers.parsePortOrThrow(a0) orelse return .undef;
            }
            if (a1.isCall()) cb = a1 else {
                if (a1.isStr() and a1.asStr().bytes.len > 0) host = a1.asStr().bytes;
                if (Builtins.arg(args, 2).isCall()) cb = args[2];
            }
        }

        if (bindSocket(base, port, host, cb) or pending == null) {
            return base.read();
        }
        return .undef;
    }

    fn failSend(ds: *DgramSocketObj, cb: ?V, code: []const u8, msg: []const u8) V {
        const ev = makeNetErr(code, "send", msg);
        if (cb) |f| {
            defer ev.drop();
            DgramRuntime.schedule(f, ev, null, 1);
            return .undef;
        }
        if (ds.listeners[3].items.items.len > 0) {
            defer ev.drop();
            for (ds.listeners[3].items.items) |it| DgramRuntime.schedule(it.cb, ev, null, 1);
            return .undef;
        }
        pending = ev;
        return .undef;
    }

    fn handleSend(base: V, args: []const V) V {
        const ds = base.asCol().data.dgram_socket.?;
        if (ds.closed) {
            return RtHelpers.throwCodeError("Error", "ERR_SOCKET_DGRAM_NOT_RUNNING", "Not running");
        }
        const msg_v = Builtins.arg(args, 0);
        const raw: []const u8 = if_blk_1: {
            if (msg_v.isStr()) {
                break :if_blk_1 msg_v.asStr().bytes;
            }
            break :if_blk_1 BinaryViews.extractBytes(msg_v) orelse return Flow.throwError(
                "TypeError",
                "First argument must be a Buffer, TypedArray, DataView, or string",
            );
        };
        var slice = raw;
        var port_v: V = Builtins.arg(args, 1);
        var addr_arg: V = Builtins.arg(args, 2);
        var cb_arg: V = Builtins.arg(args, 3);

        if (args.len >= 4 and args[2].isNum()) {
            const off = BinaryViews.parseNonNegInt(
                args[1],
                raw.len,
                "Offset is out of range",
            ) orelse return .undef;
            const len = BinaryViews.parseNonNegInt(
                args[2],
                raw.len - off,
                "Length is out of range",
            ) orelse return .undef;
            slice = raw[off .. off + len];
            port_v = args[3];
            addr_arg = Builtins.arg(args, 4);
            cb_arg = Builtins.arg(args, 5);
        }
        const port = RtHelpers.parsePortOrThrow(port_v) orelse return .undef;

        if (port == 0) {
            return RtHelpers.throwCodeError(
                "RangeError",
                "ERR_SOCKET_BAD_PORT",
                "Port should be > 0 and < 65536",
            );
        }
        var host: []const u8 = if (ds.family == .ip4) "127.0.0.1" else "::1";
        var cb: ?V = null;
        if (addr_arg.isCall()) cb = addr_arg else {
            if (addr_arg.isStr() and addr_arg.asStr().bytes.len > 0) {
                host = addr_arg.asStr().bytes;
            }
            if (cb_arg.isCall()) cb = cb_arg;
        }

        if (!ds.bound and !bindSocket(base, 0, null, null)) return .undef;
        const dest = resolveHostIp(host, port, ds.family) catch return failSend(
            ds,
            cb,
            "ENOTFOUND",
            "Failed to resolve destination host",
        );
        ds.socket.?.send(global_io, &dest, slice) catch |err| return failSend(
            ds,
            cb,
            if (err == error.MessageOversize) "EMSGSIZE" else "EHOSTUNREACH",
            "Failed to send datagram",
        );
        if (cb) |f| DgramRuntime.schedule(f, .nil, num(@floatFromInt(slice.len)), 2);
        return .undef;
    }

    const requireRunningHandle = NodeDgramOpts.requireRunningHandle;
    const throwSockErr = NodeDgramOpts.throwSockErr;
    const handleSetTtl = NodeDgramOpts.handleSetTtl;
    const handleMulticastIface = NodeDgramOpts.handleMulticastIface;
    const handleMembership = NodeDgramOpts.handleMembership;
    const handleBufSize = NodeDgramOpts.handleBufSize;

    fn method(comptime name: []const u8, base: V, args: []const V) V {
        const ds = base.asCol().data.dgram_socket.?;
        if (comptime eq(u8, name, "bind")) return handleBind(base, args);
        if (comptime eq(u8, name, "address")) {
            if (!ds.bound or ds.closed) {
                return RtHelpers.throwCodeError("Error", "EBADF", "getsockname EBADF");
            }
            return makeAddrObj(ds.bound_addr);
        }
        if (comptime eq(u8, name, "send")) return handleSend(base, args);
        if (comptime eq(u8, name, "setBroadcast")) {
            const handle = requireRunningHandle(ds) orelse return .undef;
            const on: u32 = if (Builtins.arg(args, 0).truthy()) 1 else 0;
            if (DgramSockOpt.setU32(handle, DgramSockOpt.sol_socket, DgramSockOpt.so_broadcast, on)) |code| {
                return throwSockErr(code, "setBroadcast");
            }
            return .undef;
        }

        if (comptime eq(u8, name, "setTTL")) return handleSetTtl(ds, args, false);
        if (comptime eq(u8, name, "setMulticastTTL")) return handleSetTtl(ds, args, true);
        if (comptime eq(u8, name, "setMulticastLoopback")) {
            const handle = requireRunningHandle(ds) orelse return .undef;
            const on = Builtins.arg(args, 0).truthy();
            const err = if (ds.family == .ip4)
                DgramSockOpt.setIpMcastByteOrInt(handle, DgramSockOpt.ip_mcast_loop, @intFromBool(on))
            else
                DgramSockOpt.setU32(
                    handle,
                    DgramSockOpt.ipproto_ipv6,
                    DgramSockOpt.ipv6_mcast_loop,
                    @intFromBool(on),
                );
            if (err) |code| return throwSockErr(code, "setMulticastLoopback");
            return boolean(on);
        }

        if (comptime eq(u8, name, "setMulticastInterface")) {
            return handleMulticastIface(ds, args);
        }
        if (comptime eq(u8, name, "addMembership")) return handleMembership(ds, args, true);
        if (comptime eq(u8, name, "dropMembership")) return handleMembership(ds, args, false);
        if (comptime eq(u8, name, "getRecvBufferSize")) {
            return handleBufSize(ds, args, true, false);
        }

        if (comptime eq(u8, name, "setRecvBufferSize")) {
            return handleBufSize(ds, args, true, true);
        }
        if (comptime eq(u8, name, "getSendBufferSize")) {
            return handleBufSize(ds, args, false, false);
        }
        if (comptime eq(u8, name, "setSendBufferSize")) {
            return handleBufSize(ds, args, false, true);
        }

        if (comptime eq(u8, name, "close")) {
            if (!ds.closed) {
                ds.closed = true;
                ds.bound = false;
                ds.stopRecv();
                const active = std.mem.indexOfScalar(
                    *Collection,
                    DgramRuntime.active_sockets.items,
                    base.asCol(),
                ) != null;
                if (Builtins.arg(args, 0).isCall()) {
                    if (active) {
                        ds.listeners[2].add(args[0], true);
                    } else {
                        DgramRuntime.schedule(args[0], null, null, 0);
                    }
                }
                if (!active) {
                    for (ds.listeners[2].items.items) |it| DgramRuntime.schedule(it.cb, null, null, 0);
                    ds.clearListeners();
                }
            }
            return base.read();
        }

        if (comptime eq(u8, name, "on") or eq(u8, name, "once") or
            eq(u8, name, "off") or eq(u8, name, "removeListener"))
        {
            return NetEventList.applyMethod(name, base, args, &DgramSocketObj.ev_names, &ds.listeners);
        }
        fail("unsupported dgram.Socket method");
    }
};
