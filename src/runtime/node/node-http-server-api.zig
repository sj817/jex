// Native node:http server JS-facing APIs (NodeHttpServer) and WsServerHub.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const feat = _zls.feat;
const BinaryViews = _zls.BinaryViews;
const BufferBuiltin = _zls.BufferBuiltin;
const Builtins = _zls.Builtins;
const Callable = _zls.Callable;
const Collection = _zls.Collection;
const Flow = _zls.Flow;
const Frame = _zls.Frame;
const HttpNbConn = _zls.HttpNbConn;
const HttpNbIo = _zls.HttpNbIo;
const HttpObjPool = _zls.HttpObjPool;
const HttpServer = _zls.HttpServer;
const HttpServerRuntime = _zls.HttpServerRuntime;
const Microtasks = _zls.Microtasks;
const NodeHttpAgent = _zls.NodeHttpAgent;
const RtHelpers = _zls.RtHelpers;
const V = _zls.V;
const WsServerConn = _zls.WsServerConn;
const boolean = _zls.boolean;
const fail = _zls.fail;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var pending: ?V = null;
// @jex-zls:end

pub const NodeHttpServer = struct {
    const eq = std.mem.eql;
    const static_methods = std.StaticStringMap(void).initComptime(.{ .{"GET"}, .{"POST"}, .{"PUT"}, .{"DELETE"}, .{"PATCH"}, .{"HEAD"}, .{"OPTIONS"}, .{"CONNECT"}, .{"TRACE"} });

    fn internStaticMethod(s: []const u8) ?[]const u8 {
        return if (static_methods.getIndex(s)) |idx| static_methods.keys()[idx] else null;
    }

    fn statusPhrase(code: u16) []const u8 {
        if (code == 300) return "Multiple Choices";
        if (code == 418) return "I'm a Teapot";
        return if (code <= 1023) (@as(std.http.Status, @enumFromInt(@as(u10, @intCast(code)))).phrase() orelse "unknown") else "unknown";
    }

    fn createServer(args: []const V) V {
        if (!use_arc) fail("node:http requires ARC");
        defer Builtins.release(args);
        const srv = allocator.create(HttpServer) catch @panic("out of memory");
        srv.* = .{};
        HttpServerRuntime.all_servers.append(allocator, srv) catch @panic("out of memory");
        const cb = if (Builtins.arg(args, 0).isCall()) Builtins.arg(args, 0) else Builtins.arg(args, 1);
        if (cb.isCall()) {
            srv.request_listeners.append(allocator, cb.read()) catch @panic("out of memory");
        }
        return Collection.makeHttpServer(srv);
    }

    fn serverGetProperty(s: *const HttpServer, name: []const u8) V {
        if (eq(u8, name, "listening")) return boolean(s.listening);
        if (eq(u8, name, "listen") or eq(u8, name, "close") or eq(u8, name, "address") or eq(u8, name, "on")) {
            fail("http.Server methods require direct calls");
        }
        return .undef;
    }

    fn serverListen(base: V, args: []const V) V {
        const srv = base.asCol().data.http_server.?;
        const spec = RtHelpers.parseListenArgs(args) orelse return .undef;
        const addr = if (std.ascii.eqlIgnoreCase(spec.host, "localhost")) std.Io.net.IpAddress{ .ip4 = .loopback(spec.port) } else std.Io.net.IpAddress.parse(spec.host, spec.port) catch return RtHelpers.throwCodeError("Error", "EADDRNOTAVAIL", "Invalid listen host");
        const bound = HttpNbIo.nbListen(addr) catch |err| {
            const code: []const u8 = if (err == error.AddressInUse) "EADDRINUSE" else "EADDRNOTAVAIL";
            if (srv.error_listeners.items.len == 0) {
                return RtHelpers.throwCodeError("Error", code, "Failed to listen on address");
            }
            const ev = Collection.make(false, &.{ str("name"), str("Error"), str("message"), str("Failed to listen on address"), str("code"), str(code) });
            ev.asCol().is_error = true;
            defer ev.drop();
            for (srv.error_listeners.items) |ecb| RtHelpers.scheduleCallback(ecb, ev);
            return base.read();
        };
        srv.listen_sock, srv.bound_addr, srv.bound_port = .{ bound.sock, bound.bound, bound.bound.getPort() };
        RtHelpers.adoptStr(&srv.bound_host, switch (srv.bound_addr) {
            .ip4 => |ip4| std.fmt.allocPrint(allocator, "{d}.{d}.{d}.{d}", .{ ip4.bytes[0], ip4.bytes[1], ip4.bytes[2], ip4.bytes[3] }) catch @panic("out of memory"),
            .ip6 => |ip6| std.fmt.allocPrint(allocator, "{f}", .{std.Io.net.Ip6Address.Unresolved{ .bytes = ip6.bytes, .interface_name = null }}) catch @panic("out of memory"),
        });
        srv.stopping, srv.listening, srv.closed, srv.has_ready_pipeline = .{ false, true, false, false };

        if (std.mem.indexOfScalar(*Collection, HttpServerRuntime.active_servers.items, base.asCol()) == null) {
            HttpServerRuntime.active_servers.append(allocator, base.read().asCol()) catch @panic("out of memory");
        }
        if (spec.cb) |f| RtHelpers.scheduleCallback(f, null);
        for (srv.listening_listeners.items) |f| RtHelpers.scheduleCallback(f, null);
        RtHelpers.dropList(&srv.listening_listeners);
        return base.read();
    }

    fn serverMethod(comptime name: []const u8, base: V, args: []const V) V {
        const srv = base.asCol().data.http_server.?;
        if (comptime eq(u8, name, "listen")) return serverListen(base, args);
        if (comptime eq(u8, name, "close")) {
            srv.listening, srv.closed = .{ false, true };
            srv.stopListen();
            _ = srv.checkIdle();
            if (Builtins.arg(args, 0).isCall()) if (std.mem.indexOfScalar(*Collection, HttpServerRuntime.active_servers.items, base.asCol()) != null) srv.close_listeners.append(allocator, args[0].read()) catch @panic("out of memory") else RtHelpers.scheduleCallback(args[0], null);
            return base.read();
        }
        if (comptime eq(u8, name, "address")) return if (!srv.listening) .nil else Collection.make(false, &.{ str("address"), RtHelpers.makeStr(srv.bound_host), str("family"), str(if (srv.bound_addr == .ip4) "IPv4" else "IPv6"), str("port"), num(@floatFromInt(srv.bound_port)) });
        if (comptime eq(u8, name, "on") or eq(u8, name, "once") or eq(u8, name, "addListener")) {
            if (!Builtins.arg(args, 0).isStr() or !Builtins.arg(args, 1).isCall()) {
                return Flow.throwError("TypeError", "Server.on requires event name and callback");
            }
            inline for (.{ .{ "request", &srv.request_listeners }, .{ "listening", &srv.listening_listeners }, .{ "close", &srv.close_listeners }, .{ "error", &srv.error_listeners }, .{ "upgrade", &srv.upgrade_listeners } }) |p| if (eq(u8, args[0].asStr().bytes, p[0])) p[1].append(allocator, args[1].read()) catch @panic("out of memory");
            return base.read();
        }
        if (comptime eq(u8, name, "off") or eq(u8, name, "removeListener")) return base.read();
        fail("unsupported http.Server method");
    }
    const incomingGetProperty = NodeHttpAgent.incomingGetProperty;
    const incomingMethod = NodeHttpAgent.incomingMethod;
    const incomingSetProperty = NodeHttpAgent.incomingSetProperty;
    const emitResEvent = NodeHttpAgent.emitResEvent;
    const resGetProperty = NodeHttpAgent.resGetProperty;
    const resSetProperty = NodeHttpAgent.resSetProperty;
    const resMethod = NodeHttpAgent.resMethod;

    fn isResEnded(res_col: *const Collection) bool {
        return res_col.data.http_server_res.?.writable_ended or res_col.data.http_server_res.?.destroyed;
    }
};

pub const WsServerHub = struct {
    var next_id: u32 = 1;
    var map: std.AutoHashMapUnmanaged(u32, *WsServerConn) = .empty;

    fn lookup(f: Frame) ?*WsServerConn {
        return if (f.env.len > 0 and f.env[0].isNum()) map.get(@intFromFloat(f.env[0].asNum())) else null;
    }

    fn remove(w: *WsServerConn) void {
        _ = map.remove(w.id);
        if (std.mem.indexOfScalar(*WsServerConn, w.srv.ws_conns.items, w)) |i| {
            _ = w.srv.ws_conns.swapRemove(i);
        }
        w.clearListeners();
        inline for (.{ &w.recv_buf, &w.frag_buf }) |b| b.deinit(allocator);
        w.conn.release();
        allocator.destroy(w);
    }

    fn cleanup() void {
        map.deinit(allocator);
        map = .empty;
    }

    fn sendOrPing(comptime is_ping: bool, f: Frame) V {
        defer Builtins.release(f.args);
        const w = lookup(f) orelse return .undef;
        if (!is_ping and (f.args.len == 0 or w.ready_state != 1)) return .undef;
        const bin: ?[]const u8 = if (f.args.len == 0) &.{} else BinaryViews.extractBytes(f.args[0]) orelse if (f.args[0].isCol() and f.args[0].asCol().kind == .blob) f.args[0].asCol().data.blob.?.data else null;
        var owned: ?[]u8 = null;
        defer if (owned) |t| allocator.free(t);
        const p = bin orelse if (f.args[0].isStr()) f.args[0].asStr().bytes else if (is_ping) &.{} else blk: {
            owned = RtHelpers.toWebString(f.args[0]);
            break :blk owned.?;
        };
        w.sendFrame(if (is_ping) 0x9 else if (bin != null) 0x2 else 0x1, p);
        return .undef;
    }

    fn closeFn(f: Frame) V {
        defer Builtins.release(f.args);
        const w = lookup(f) orelse return .undef;
        if (w.ready_state >= 2) return .undef;
        const code: u16 = if (f.args.len > 0 and f.args[0].isNum()) @intFromFloat(@trunc(f.args[0].asNum())) else 1000;
        const ro: ?[]u8 = if (f.args.len > 1 and !f.args[1].isUndef()) RtHelpers.toWebString(f.args[1]) else null;
        defer if (ro) |r| allocator.free(r);
        var buf: [125]u8 = undefined;
        std.mem.writeInt(u16, buf[0..2], code, .big);
        const r: []const u8, const n = .{ ro orelse "", if (ro) |x| @min(x.len, 123) else 0 };
        @memcpy(buf[2 .. 2 + n], r[0..n]);
        w.sendClose(buf[0 .. 2 + n]);
        return .undef;
    }

    fn reg(comptime m: u8) *const fn (Frame) V {
        return struct {
            fn f(fr: Frame) V {
                defer Builtins.release(fr.args);
                const w = lookup(fr) orelse return .undef;
                if (Builtins.arg(fr.args, 0).isStr() and Builtins.arg(fr.args, 1).isCall()) inline for (.{ "message", "close", "pong", "error" }, 0..) |e, i| if (std.mem.eql(u8, fr.args[0].asStr().bytes, e)) if (m == 2) w.listeners[i].remove(fr.args[1]) else w.listeners[i].add(fr.args[1], m == 1);
                return if (w.js_obj) |o| o.read() else .undef;
            }
        }.f;
    }

    fn act(comptime is_ping: bool) *const fn (Frame) V {
        return (struct {
            fn f(fr: Frame) V {
                return sendOrPing(is_ping, fr);
            }
        }).f;
    }

    fn drainFrames(w: *WsServerConn) bool {
        var did = false;
        while (w.ready_state < 3 and pending == null) {
            const avail = w.recv_buf.items[w.recv_pos..];
            if (avail.len < 2) break;
            if ((avail[0] & 0x70) != 0) {
                w.failProto();
                return did;
            }
            const fin, const op, const masked = .{ (avail[0] & 0x80) != 0, avail[0] & 0x0F, (avail[1] & 0x80) != 0 };
            var plen: u64, var off: usize = .{ avail[1] & 0x7F, 2 };
            if (plen == 126) {
                if (avail.len < 4) break;
                plen, off = .{ std.mem.readInt(u16, avail[2..4], .big), 4 };
            } else if (plen == 127) {
                if (avail.len < 10) break;
                if ((avail[2] & 0x80) != 0) {
                    w.failProto();
                    break;
                }
                plen, off = .{ std.mem.readInt(u64, avail[2..10], .big), 10 };
            }
            if ((op >= 8 and (!fin or plen > 125)) or plen > WsServerConn.max_msg) {
                w.failProto();
                break;
            }
            const moff = off;
            if (masked) off += 4;
            const len: usize = @intCast(plen);
            if (avail.len < off + len) break;
            const payload = allocator.alloc(u8, len) catch @panic("out of memory");
            defer allocator.free(payload);
            if (len > 0) @memcpy(payload, avail[off .. off + len]);
            if (masked) for (payload, 0..) |*b, i| {
                b.* ^= avail[moff + (i & 3)];
            };
            w.recv_pos, did = .{ w.recv_pos + off + len, true };
            if (!w.dispatchFrame(fin, op, payload)) break;
        }

        if (w.ready_state < 3 and w.recv_pos >= w.recv_buf.items.len) {
            w.recv_pos = 0;
            w.recv_buf.clearRetainingCapacity();
        } else if (w.ready_state < 3 and w.recv_pos > 4096) {
            const rem = w.recv_buf.items.len - w.recv_pos;
            std.mem.copyForwards(u8, w.recv_buf.items[0..rem], w.recv_buf.items[w.recv_pos..]);
            w.recv_buf.items.len, w.recv_pos = .{ rem, 0 };
        }

        return did;
    }

    fn handlePoll(w: *WsServerConn, rev: i16) bool {
        var did, const c = .{ false, w.conn };
        if (rev & HttpNbIo.ev_out != 0 and c.outLen() > 0) {
            c.flushOut();
            did = true;
        }
        if (!c.closed and (rev & HttpNbIo.ev_in != 0)) {
            var tmp: [16384]u8 = undefined;
            while (!c.closed and w.ready_state < 3) {
                const r = HttpNbIo.nbRecv(c.sock, &tmp);
                if (r.status == .ok and r.n > 0) {
                    w.recv_buf.appendSlice(allocator, tmp[0..r.n]) catch @panic("out of memory");
                    did = true;
                    continue;
                }
                if (r.status == .err or (r.status == .ok and r.n == 0)) {
                    _ = drainFrames(w);
                    if (w.ready_state < 3) w.finalize(1006, "", false);
                    return true;
                }
                break;
            }
        }

        if (w.ready_state < 3 and drainFrames(w)) did = true;
        if (w.ready_state < 3 and (rev & HttpNbIo.ev_err_hup != 0) and c.outLen() == 0) {
            w.finalize(1006, "", false);
            did = true;
        }
        return did;
    }

    fn upgrade(srv: *HttpServer, conn: *HttpNbConn, key: []const u8, raw_head: []const u8, method: []const u8, url_off: u32, url_len: u32, is_http10: bool) void {
        var digest: [20]u8, var accept: [28]u8, var resp: [160]u8, var h = .{ undefined, undefined, undefined, std.crypto.hash.Sha1.init(.{}) };
        for ([_][]const u8{ key, WsServerConn.guid }) |s| h.update(s);
        h.final(&digest);
        _ = std.base64.standard.Encoder.encode(&accept, &digest);
        conn.enqueueOut(std.fmt.bufPrint(&resp, "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: {s}\r\n\r\n", .{accept}) catch return conn.closeSocket());
        const w, const id = .{ allocator.create(WsServerConn) catch @panic("out of memory"), next_id };
        next_id, w.* = .{ id + 1, .{ .id = id, .srv = srv, .conn = conn } };
        conn.retain();

        if (conn.read_pos < conn.read_len) {
            w.recv_buf.appendSlice(allocator, conn.read_buf.items[conn.read_pos..conn.read_len]) catch @panic("out of memory");
        }
        conn.read_pos, conn.read_len = .{ 0, 0 };
        const iv = num(@floatFromInt(id));
        const ws_v = Collection.make(false, &.{ str("readyState"), num(1), str("send"), Callable.make(act(false), 1, 0, &.{iv}), str("ping"), Callable.make(act(true), 1, 0, &.{iv}), str("close"), Callable.make(closeFn, 2, 0, &.{iv}), str("on"), Callable.make(reg(0), 2, 0, &.{iv}), str("once"), Callable.make(reg(1), 2, 0, &.{iv}), str("addListener"), Callable.make(reg(0), 2, 0, &.{iv}), str("addEventListener"), Callable.make(reg(0), 2, 0, &.{iv}), str("off"), Callable.make(reg(2), 2, 0, &.{iv}), str("removeListener"), Callable.make(reg(2), 2, 0, &.{iv}), str("removeEventListener"), Callable.make(reg(2), 2, 0, &.{iv}), str("CONNECTING"), num(0), str("OPEN"), num(1), str("CLOSING"), num(2), str("CLOSED"), num(3) });
        w.js_obj, _ = .{ ws_v.read().asCol(), map.put(allocator, id, w) catch @panic("out of memory") };
        srv.ws_conns.append(allocator, w) catch @panic("out of memory");
        const pair = HttpObjPool.acquireServerPair(conn, raw_head, method, url_off, url_len, is_http10, conn.hdr_spans.items, &.{});
        const inc_v, const head_v = .{ Collection.makeHttpIncoming(pair.inc), BufferBuiltin.makeFromRaw(allocator.alloc(u8, 0) catch @panic("out of memory"), true) };
        pair.res.writable_ended = true;

        defer inline for (.{ inc_v, ws_v, head_v, Collection.makeHttpServerRes(pair.res) }) |v| v.drop();
        const ul = allocator.dupe(V, srv.upgrade_listeners.items) catch @panic("out of memory");
        defer allocator.free(ul);
        defer for (ul) |cb| cb.drop();
        for (ul) |cb| _ = cb.read();
        for (ul) |cb| {
            if (pending != null) break;
            var owned: [3]V = .{ inc_v.read(), ws_v.read(), head_v.read() };
            cb.asCall().call(&owned).drop();
            if (comptime feat.async_rt) {
                if (pending == null) {
                    Microtasks.drainTick();
                }
            }
        }

        if (w.ready_state < 3 and w.recv_buf.items.len > w.recv_pos) _ = drainFrames(w);
    }
};
