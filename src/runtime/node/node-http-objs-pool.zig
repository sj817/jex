// Native node:http object pool and WsServerConn.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const BufferBuiltin = _zls.BufferBuiltin;
const Collection = _zls.Collection;
const HttpHdrSpan = _zls.HttpHdrSpan;
const HttpHeaderPair = _zls.HttpHeaderPair;
const HttpIncoming = _zls.HttpIncoming;
const HttpNbConn = _zls.HttpNbConn;
const HttpNbIo = _zls.HttpNbIo;
const HttpServer = _zls.HttpServer;
const HttpServerRes = _zls.HttpServerRes;
const HttpSwar = _zls.HttpSwar;
const Microtasks = _zls.Microtasks;
const NetEventList = _zls.NetEventList;
const NodeEvents = _zls.NodeEvents;
const NodeHttpClient = _zls.NodeHttpClient;
const NodeHttpServer = _zls.NodeHttpServer;
const RtHelpers = _zls.RtHelpers;
const String = _zls.String;
const V = _zls.V;
const WsServerHub = _zls.WsServerHub;
const boolean = _zls.boolean;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var pending: ?V = null;
// @jex-zls:end

const HttpServerPair = struct { inc: *HttpIncoming, res: *HttpServerRes };

pub const HttpObjPool = struct {
    const max_pool: usize = 128;
    const max_scratch_cap: usize = 4096;
    const max_hdr_cap: usize = 64;

    fn BitmapPool(comptime T: type) type {
        return struct {
            slots: [max_pool]?*T = @splat(null),
            shells: [max_pool]?*Collection = @splat(null),
            free_mask: [2]u64 = .{ ~@as(u64, 0), ~@as(u64, 0) },
            inline fn popFreeIdx(self: *@This()) ?u8 {
                if (self.free_mask[0] != 0) {
                    const bit: u64 = @ctz(self.free_mask[0]);
                    self.free_mask[0] &= self.free_mask[0] - 1;
                    return @intCast(bit);
                }
                if (self.free_mask[1] != 0) {
                    const bit: u64 = @ctz(self.free_mask[1]);
                    self.free_mask[1] &= self.free_mask[1] - 1;
                    return @intCast(64 + bit);
                }
                return null;
            }

            inline fn markFree(self: *@This(), idx: u8) void {
                self.free_mask[idx >> 6] |= (@as(u64, 1) << @intCast(idx & 63));
            }
            inline fn objOf(col: *Collection) *T {
                if (T == HttpIncoming) return col.data.http_incoming.?;
                return col.data.http_server_res.?;
            }

            inline fn wrapObj(obj: *T) V {
                if (T == HttpIncoming) return Collection.makeHttpIncoming(obj);
                return Collection.makeHttpServerRes(obj);
            }

            fn acquire(self: *@This()) *T {
                const idx = self.popFreeIdx() orelse {
                    const obj = allocator.create(T) catch @panic("out of memory");
                    obj.* = .{ .pool_idx = 255 };
                    return obj;
                };
                if (self.shells[idx]) |col| {
                    self.shells[idx] = null;
                    const obj = objOf(col);
                    col.drop();
                    self.free_mask[idx >> 6] &= ~(@as(u64, 1) << @intCast(idx & 63));
                    self.slots[idx] = null;
                    obj.pool_idx = idx;
                    return obj;
                }
                if (self.slots[idx]) |obj| {
                    self.slots[idx] = null;
                    return obj;
                }
                const obj = allocator.create(T) catch @panic("out of memory");
                obj.* = .{ .pool_idx = idx };
                return obj;
            }

            fn acquireWithShell(self: *@This()) struct { obj: *T, v: V } {
                if (comptime use_arc) {
                    if (self.popFreeIdx()) |idx| {
                        if (self.shells[idx]) |col| {
                            self.shells[idx] = null;
                            return .{ .obj = objOf(col), .v = V.makeCol(col) };
                        }
                        const obj = self.slots[idx] orelse blk: {
                            const n = allocator.create(T) catch @panic("out of memory");
                            n.* = .{ .pool_idx = idx };
                            break :blk n;
                        };
                        self.slots[idx] = null;
                        return .{ .obj = obj, .v = wrapObj(obj) };
                    }
                }
                const obj = if (comptime use_arc)
                    allocator.create(T) catch @panic("out of memory")
                else
                    self.acquire();
                if (comptime use_arc) obj.* = .{ .pool_idx = 255 };
                return .{ .obj = obj, .v = wrapObj(obj) };
            }

            fn releaseWithShell(self: *@This(), obj: *T, v: V, allow_reuse: bool) void {
                if (comptime use_arc) {
                    const col = v.asCol();
                    const idx = obj.pool_idx;
                    const clean = col.items.len == 0 and col.props == null and col.shape_id == 0 and
                        !col.has_weak and !col.has_accessor;
                    if (allow_reuse and idx < max_pool and col.refs == 1 and clean) {
                        obj.resetFields(true);
                        self.shells[idx] = col;
                        self.markFree(idx);
                        return;
                    }
                    if (idx < max_pool and col.refs > 1) {
                        obj.pool_idx = 255;
                        self.markFree(idx);
                    }
                    col.drop();
                    return;
                }
                v.drop();
            }

            fn release(self: *@This(), obj: *T) void {
                const idx = obj.pool_idx;
                if (idx < max_pool) {
                    obj.resetFields(true);
                    self.slots[idx] = obj;
                    self.markFree(idx);
                    return;
                }
                obj.resetFields(false);
                allocator.destroy(obj);
            }

            fn cleanup(self: *@This()) void {
                for (&self.shells) |*sh| if (sh.*) |col| {
                    sh.* = null;
                    objOf(col).pool_idx = 255;
                    col.drop();
                };
                for (&self.slots) |*slot| if (slot.*) |obj| {
                    obj.resetFields(false);
                    allocator.destroy(obj);
                    slot.* = null;
                };
                self.free_mask = .{ ~@as(u64, 0), ~@as(u64, 0) };
            }
        };
    }
    var inc_pool: BitmapPool(HttpIncoming) = .{};
    var res_pool: BitmapPool(HttpServerRes) = .{};

    fn acquireIncoming() *HttpIncoming {
        return inc_pool.acquire();
    }

    fn acquireRes() *HttpServerRes {
        return res_pool.acquire();
    }

    fn releaseIncoming(inc: *HttpIncoming) void {
        inc_pool.release(inc);
    }

    fn releaseRes(res: *HttpServerRes) void {
        res_pool.release(res);
    }

    fn buildReqHeadersObj(pairs: []const HttpHeaderPair) V {
        const obj = Collection.make(false, &.{});
        if (pairs.len > 0) obj.asCol().reserveItems(pairs.len * 2);
        for (pairs) |p| {
            var stack_low: [128]u8 = undefined;
            var heap_low: ?[]u8 = null;
            defer if (heap_low) |hl| allocator.free(hl);
            const static_k = HttpSwar.matchStaticLower(p.name);
            const low_k: []const u8 = static_k orelse blk: {
                var dst = stack_low[0..@min(p.name.len, stack_low.len)];
                if (p.name.len > stack_low.len) {
                    heap_low = allocator.alloc(u8, p.name.len) catch @panic("out of memory");
                    dst = heap_low.?;
                }
                for (p.name, 0..) |c, i| dst[i] = std.ascii.toLower(c);
                break :blk dst;
            };
            const val_v = if (!p.value_owned)
                str(p.value)
            else
                NodeHttpClient.makeHeaderVal(p.value);
            if (HttpSwar.eqlLower(low_k, "set-cookie")) {
                if (obj.asCol().lookup("set-cookie")) |slot| {
                    slot.asCol().pushItem(val_v);
                } else {
                    obj.asCol().appendPair(str("set-cookie"), Collection.make(true, &.{val_v}));
                }
            } else if (obj.asCol().lookup(low_k)) |slot| {
                val_v.drop();
                const is_ck = HttpSwar.eqlLower(low_k, "cookie");
                const sep: []const u8 = if (is_ck) "; " else ", ";
                const joined = std.mem.concat(allocator, u8, &.{ slot.asStr().bytes, sep, p.value });
                slot.replace(String.adopt(joined catch @panic("out of memory")));
            } else {
                const key_v = if (static_k) |sk| str(sk) else blk2: {
                    if (heap_low) |hl| {
                        heap_low = null;
                        break :blk2 String.adopt(hl);
                    }
                    break :blk2 String.copy(low_k);
                };
                obj.asCol().appendPair(key_v, val_v);
            }
        }

        return obj;
    }

    const RawReq = struct {
        conn: *HttpNbConn,
        head: []const u8,
        method: []const u8,
        url_off: usize,
        url_len: usize,
        is_http10: bool,
        spans: []const HttpHdrSpan,
        body: []u8,
    };

    fn fillServerPair(inc: *HttpIncoming, res: *HttpServerRes, buf: []const u8, r: RawReq) void {
        inc.method = NodeHttpServer.internStaticMethod(r.method) orelse buf[0..r.method.len];
        inc.method_owned, inc.url_owned, inc.http_ver_owned = .{ false, false, false };
        inc.url = buf[r.url_off .. r.url_off + r.url_len];
        inc.http_version = if (r.is_http10) "1.0" else "1.1";
        inc.slices_on_work_alloc = false;
        inc.raw_headers.clearRetainingCapacity();
        inc.raw_headers.ensureTotalCapacity(allocator, r.spans.len) catch @panic("out of memory");
        for (r.spans) |sp| inc.raw_headers.appendAssumeCapacity(.{
            .name = buf[sp.name_off .. sp.name_off + sp.name_len],
            .value = buf[sp.val_off .. sp.val_off + sp.val_len],
            .name_owned = false,
            .value_owned = false,
        });
        inc.body = r.body;
        r.conn.retain();
        res.direct_conn = r.conn;
        res.wire_head_flushed, res.stream_chunked, res.scratch_used = .{ false, false, 0 };
    }

    fn acquireServerPair(
        conn: *HttpNbConn,
        raw_head: []const u8,
        method_raw: []const u8,
        url_off: usize,
        url_len: usize,
        is_http10: bool,
        spans: []const HttpHdrSpan,
        body_owned_main: []u8,
    ) HttpServerPair {
        const inc, const res = .{ acquireIncoming(), acquireRes() };
        inc.scratch.clearRetainingCapacity();
        inc.scratch.appendSlice(allocator, raw_head) catch @panic("out of memory");
        fillServerPair(inc, res, inc.scratch.items, .{
            .conn = conn,
            .head = raw_head,
            .method = method_raw,
            .url_off = url_off,
            .url_len = url_len,
            .is_http10 = is_http10,
            .spans = spans,
            .body = body_owned_main,
        });
        return .{ .inc = inc, .res = res };
    }

    const BorrowedPair = struct { inc: *HttpIncoming, res: *HttpServerRes, inc_v: V, res_v: V };

    fn acquireServerPairBorrowed(r: RawReq) BorrowedPair {
        const ip, const rp = .{ inc_pool.acquireWithShell(), res_pool.acquireWithShell() };
        ip.obj.borrowed_raw_head = r.head;
        ip.obj.borrowed_method_len, ip.obj.borrowed_url_off, ip.obj.borrowed_url_len =
            .{ @intCast(r.method.len), @intCast(r.url_off), @intCast(r.url_len) };
        fillServerPair(ip.obj, rp.obj, r.head, r);
        return .{ .inc = ip.obj, .res = rp.obj, .inc_v = ip.v, .res_v = rp.v };
    }

    fn releaseServerPairBorrowed(pair: BorrowedPair, allow_reuse: bool) void {
        inc_pool.releaseWithShell(pair.inc, pair.inc_v, allow_reuse);
        res_pool.releaseWithShell(pair.res, pair.res_v, allow_reuse);
    }

    fn cleanup() void {
        inc_pool.cleanup();
        res_pool.cleanup();
    }
};

pub const WsServerConn = struct {
    const max_msg: usize = 64 * 1024 * 1024;
    const guid = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11";
    id: u32 = 0,
    srv: *HttpServer,
    conn: *HttpNbConn,
    js_obj: ?*Collection = null,
    ready_state: u8 = 1,
    close_sent: bool = false,
    recv_buf: std.ArrayList(u8) = .empty,
    recv_pos: usize = 0,
    frag_op: u8 = 0,
    frag_buf: std.ArrayList(u8) = .empty,
    listeners: [4]NetEventList = .{ .{}, .{}, .{}, .{} },
    fn clearListeners(self: *WsServerConn) void {
        NetEventList.clearAll(&self.listeners);
        const o = self.js_obj orelse return;
        inline for (.{ "onmessage", "onclose", "onpong", "onerror", "onopen" }) |k|
            if (o.lookup(k)) |sl| sl.replace(.nil);
        o.drop();
        self.js_obj = null;
    }

    fn emitOn(
        self: *WsServerConn,
        idx: usize,
        ev_name: []const u8,
        ev_args: []const V,
        ev_type: []const u8,
        code: ?u16,
        clean: bool,
    ) void {
        if (pending == null)
            if (self.js_obj) |o|
                if (o.lookup(ev_name)) |s|
                    if (s.*.isCall()) {
                        const h = s.read();
                        defer h.drop();
                        const ev = if_blk_2: {
                            if (code) |c| {
                                break :if_blk_2 Collection.make(
                                    false,
                                    &.{
                                        str("type"),
                                        str(ev_type),
                                        str("code"),
                                        num(@floatFromInt(c)),
                                        str("reason"),
                                        ev_args[1].read(),
                                        str("wasClean"),
                                        boolean(clean),
                                    },
                                );
                            }
                            if (idx == 0) {
                                break :if_blk_2 Collection.make(
                                    false,
                                    &.{
                                        str("type"),
                                        str(ev_type),
                                        str("data"),
                                        ev_args[0].read(),
                                        str("isBinary"),
                                        ev_args[1],
                                    },
                                );
                            }
                            break :if_blk_2 Collection.make(
                                false,
                                &.{
                                    str("type"),
                                    str(ev_type),
                                    str("data"),
                                    ev_args[0].read(),
                                },
                            );
                        };
                        defer ev.drop();
                        NodeEvents.callBorrowed(h.asCall(), &.{ev}).drop();
                        if (pending == null) Microtasks.drainTick();
                    };
        if (pending == null) self.listeners[idx].emit(ev_args);
    }

    fn findKey(raw_head: []const u8, spans: []const HttpHdrSpan) ?[]const u8 {
        var is_ws, var key: ?[]const u8 = .{ false, null };
        for (spans) |sp| {
            const nm, const vl = .{
                raw_head[sp.name_off .. sp.name_off + sp.name_len],
                raw_head[sp.val_off .. sp.val_off + sp.val_len],
            };
            if (HttpSwar.eqlLower(nm, "upgrade") and HttpNbIo.hasConnToken(vl, "websocket")) {
                is_ws = true;
            } else if (std.ascii.eqlIgnoreCase(nm, "sec-websocket-key") and vl.len > 0) {
                key = vl;
            }
        }
        if (is_ws) {
            return key;
        } else {
            return null;
        }
    }

    fn sendFrame(self: *WsServerConn, op: u8, payload: []const u8) void {
        if (self.conn.closed or self.ready_state >= 3) return;
        var h: [10]u8 = undefined;
        h[0] = 0x80 | (op & 0x0F);
        var hl: usize = 2;
        if (payload.len <= 125)
            h[1] = @intCast(payload.len)
        else if (payload.len <= 65535) {
            h[1] = 126;
            std.mem.writeInt(u16, h[2..4], @intCast(payload.len), .big);
            hl = 4;
        } else {
            h[1] = 127;
            std.mem.writeInt(u64, h[2..10], @intCast(payload.len), .big);
            hl = 10;
        }
        self.conn.sendPair(h[0..hl], payload);
    }

    fn sendClose(self: *WsServerConn, payload: []const u8) void {
        if (self.close_sent) return;
        self.close_sent = true;
        if (self.ready_state < 2) {
            self.ready_state = 2;
            if (self.js_obj) |obj| {
                if (obj.lookup("readyState")) |rs| {
                    rs.replace(num(2));
                }
            }
        }
        if (!self.conn.closed) self.sendFrame(0x8, payload);
    }

    fn failProto(self: *WsServerConn) void {
        self.sendClose(&.{ 0x03, 0xEA });
        self.finalize(1002, "Protocol error", false);
    }

    fn finalize(self: *WsServerConn, code: u16, reason: []const u8, was_clean: bool) void {
        if (self.ready_state == 3) return;
        self.ready_state = 3;
        if (self.js_obj) |o| {
            if (o.lookup("readyState")) |rs| {
                rs.replace(num(3));
            }
        }
        if (!self.conn.closed) self.conn.finishGracefulClose();
        const rv = RtHelpers.makeStr(reason);
        defer rv.drop();
        self.emitOn(1, "onclose", &.{ num(@floatFromInt(code)), rv }, "close", code, was_clean);
        WsServerHub.remove(self);
    }

    fn dispatchFrame(self: *WsServerConn, fin: bool, op: u8, payload: []const u8) bool {
        if (op == 0x8) {
            const code: u16 = if (payload.len >= 2) std.mem.readInt(
                u16,
                payload[0..2],
                .big,
            ) else if (payload.len == 1) 1002 else 1005;
            self.sendClose(if (payload.len == 1)
                &.{ 0x03, 0xEA }
            else if (payload.len >= 2) payload[0..2] else &.{});
            self.finalize(code, if (payload.len > 2)
                payload[2..]
            else
                &.{}, payload.len != 1);
            return false;
        }
        if (op == 0x9) {
            self.sendFrame(0xA, payload);
            return true;
        }

        if (op == 0xA) {
            const b = BufferBuiltin.makeFromRaw(
                allocator.dupe(u8, payload) catch @panic("out of memory"),
                true,
            );
            defer b.drop();
            self.emitOn(2, "onpong", &.{b}, "pong", null, false);
            return true;
        }
        const is_c = op == 0x0;
        if ((op != 0x1 and op != 0x2 and !is_c) or (is_c and (self.frag_op == 0 or
            self.frag_buf.items.len + payload.len > max_msg)) or (!is_c and self.frag_op != 0))
        {
            self.sendClose(&.{ 0x03, 0xEA });
            self.finalize(1002, "Protocol error", false);
            return false;
        }

        if (!is_c) self.frag_op = op;
        const mb: []const u8 = if (!is_c and fin) payload else blk: {
            self.frag_buf.appendSlice(allocator, payload) catch @panic("out of memory");
            if (!fin) return true;
            break :blk self.frag_buf.items;
        };
        const is_bin = self.frag_op == 0x2;
        self.frag_op = 0;

        defer if (is_c or !fin) self.frag_buf.clearRetainingCapacity();
        const dv = if (is_bin)
            BufferBuiltin.makeFromRaw(allocator.dupe(u8, mb) catch @panic("out of memory"), true)
        else
            BufferBuiltin.decodeBytes(mb, .utf8);
        defer dv.drop();
        self.emitOn(0, "onmessage", &.{ dv, boolean(is_bin) }, "message", null, false);
        return true;
    }
};
