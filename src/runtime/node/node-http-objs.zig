// Pooled HTTP server/client message objects with single-copy head scratch buffers.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const feat = _zls.feat;
const BinaryViews = _zls.BinaryViews;
const BufferBuiltin = _zls.BufferBuiltin;
const BufferEncoding = _zls.BufferEncoding;
const Builtins = _zls.Builtins;
const Collection = _zls.Collection;
const ExchangePool = _zls.ExchangePool;
const HttpHdrSpan = _zls.HttpHdrSpan;
const HttpHeaderPair = _zls.HttpHeaderPair;
const HttpNbConn = _zls.HttpNbConn;
const HttpNbIo = _zls.HttpNbIo;
const HttpServer = _zls.HttpServer;
const HttpSwar = _zls.HttpSwar;
const Microtasks = _zls.Microtasks;
const NetEventList = _zls.NetEventList;
const NodeEvents = _zls.NodeEvents;
const NodeHttpAgent = _zls.NodeHttpAgent;
const NodeHttpClient = _zls.NodeHttpClient;
const NodeHttpServer = _zls.NodeHttpServer;
const NumberBuiltin = _zls.NumberBuiltin;
const Objects = _zls.Objects;
const PendingExchange = _zls.PendingExchange;
const RtHelpers = _zls.RtHelpers;
const ShapeTable = _zls.ShapeTable;
const String = _zls.String;
const V = _zls.V;
const WsServerHub = _zls.WsServerHub;
const boolean = _zls.boolean;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var global_io: std.Io = undefined;
var pending: ?V = null;
// @jex-zls:end
pub const HttpIncoming = struct {
    const work_alloc = std.heap.smp_allocator;
    // 0=data, 1=end, 2=close, 3=error, 4=aborted
    method: []const u8 = &.{},
    url: []const u8 = &.{},
    http_version: []const u8 = &.{},
    method_owned: bool = true,
    url_owned: bool = true,
    http_ver_owned: bool = true,
    slices_on_work_alloc: bool = false,
    pool_idx: u8 = 255,
    status_code: ?u16 = null,
    status_message: ?[]u8 = null,
    url_v: V = .undef,
    headers_obj: V = .undef,
    raw_headers: std.ArrayList(HttpHeaderPair) = .empty,
    scratch: std.ArrayList(u8) = .empty,
    body: []u8 = &.{},
    delivered: bool = false,
    destroyed: bool = false,
    paused: bool = false,
    resumed: bool = false,
    in_dispatch: bool = false,
    flush_scheduled: bool = false,
    encoding: ?BufferEncoding = null,
    listeners: [5]NetEventList = .{ .{}, .{}, .{}, .{}, .{} },

    fn sliceAlloc(self: *const HttpIncoming) std.mem.Allocator {
        return if (self.slices_on_work_alloc) work_alloc else allocator;
    }
    fn ensureHeaders(self: *HttpIncoming) V {
        if (self.headers_obj.isUndef()) self.headers_obj = HttpObjPool.buildReqHeadersObj(self.raw_headers.items);
        return self.headers_obj;
    }
    fn clearListeners(self: *HttpIncoming) void {
        NetEventList.clearAll(&self.listeners);
    }
    fn resetFields(self: *HttpIncoming, retain: bool) void {
        self.clearListeners();
        const sa = self.sliceAlloc();
        if (self.method_owned) RtHelpers.freeConstBytes(sa, self.method);
        if (self.url_owned) RtHelpers.freeConstBytes(sa, self.url);
        if (self.http_ver_owned) RtHelpers.freeConstBytes(sa, self.http_version);
        RtHelpers.freeBytes(sa, self.body);
        if (self.status_message) |sm| RtHelpers.freeBytes(sa, sm);
        if (self.slices_on_work_alloc) {
            ExchangePool.recycleHdrBuf(&self.raw_headers);
        } else if (retain) {
            NodeHttpClient.resetPairs(allocator, &self.raw_headers, HttpObjPool.max_hdr_cap);
        } else {
            NodeHttpClient.freePairs(allocator, &self.raw_headers);
        }
        if (retain and self.scratch.capacity <= HttpObjPool.max_scratch_cap) {
            self.scratch.clearRetainingCapacity();
        } else {
            self.scratch.deinit(allocator);
            self.scratch = .empty;
        }
        self.url_v.drop();
        self.headers_obj.drop();
        self.method, self.url, self.http_version = .{ &.{}, &.{}, &.{} };
        self.method_owned, self.url_owned, self.http_ver_owned = .{ true, true, true };
        self.slices_on_work_alloc = false;
        self.status_code = null;
        self.status_message = null;
        self.url_v = .undef;
        self.headers_obj = .undef;
        self.body = &.{};
        self.delivered, self.destroyed, self.paused, self.resumed = .{ false, false, false, false };
        self.in_dispatch, self.flush_scheduled, self.encoding = .{ false, false, null };
    }
    fn deinit(self: *HttpIncoming) void {
        if (self.pool_idx < HttpObjPool.max_pool) return HttpObjPool.releaseIncoming(self);
        self.resetFields(false);
        allocator.destroy(self);
    }
    fn reaches(self: *const HttpIncoming, target: *Collection) bool {
        return (if (self.headers_obj.storage()) |n| n.reaches(target) else false) or NetEventList.reachesAll(&self.listeners, target);
    }
    fn hasFlowTrigger(self: *const HttpIncoming) bool {
        return self.resumed or self.listeners[0].items.items.len > 0 or self.listeners[1].items.items.len > 0;
    }
    fn flushStreamEvents(self: *HttpIncoming) void {
        if (self.hasFlowTrigger() and !self.paused) NodeHttpAgent.flushIncoming(self, .undef);
    }
};

pub const HttpServerRes = struct {
    // 0=finish, 1=close, 2=drain, 3=pipe, 4=error
    const work_alloc = std.heap.smp_allocator;
    const scratch_cap: usize = 512;
    status_code: u16 = 200,
    status_message: []u8 = &.{},
    headers: std.ArrayList(HttpHeaderPair) = .empty,
    body: std.ArrayList(u8) = .empty,
    scratch_buf: [scratch_cap]u8 = undefined,
    scratch_used: usize = 0,
    headers_sent: bool = false,
    wire_head_flushed: bool = false,
    stream_chunked: bool = false,
    writable_ended: bool = false,
    writable_finished: bool = false,
    destroyed: bool = false,
    pool_idx: u8 = 255,
    direct_conn: ?*HttpNbConn = null,
    exchange: ?*PendingExchange = null,
    finished_ex: ?*PendingExchange = null,
    listeners: [5]NetEventList = .{ .{}, .{}, .{}, .{}, .{} },

    const Interned = struct { ptr: []const u8, owned: bool };
    fn internOrCopy(self: *HttpServerRes, src: []const u8, comptime is_name: bool) Interned {
        if (comptime is_name) {
            if (NodeHttpClient.static_raw_headers.getIndex(src)) |i| return .{ .ptr = NodeHttpClient.static_raw_headers.keys()[i], .owned = false };
        } else {
            if (NodeHttpClient.common_hdr_vals.getIndex(src)) |i| return .{ .ptr = NodeHttpClient.common_hdr_vals.keys()[i], .owned = false };
        }
        if (self.scratch_used + src.len <= scratch_cap) {
            const dst = self.scratch_buf[self.scratch_used .. self.scratch_used + src.len];
            @memcpy(dst, src);
            self.scratch_used += src.len;
            return .{ .ptr = dst, .owned = false };
        }
        return .{ .ptr = RtHelpers.dupeBytes(work_alloc, src), .owned = true };
    }
    fn appendResHeaderVal(self: *HttpServerRes, name: []const u8, val: V) bool {
        if (val.isUndef() or val.isCol() or val.isCall()) return !RtHelpers.throwCodeError("TypeError", "ERR_HTTP_INVALID_HEADER_VALUE", "Invalid header value").isUndef();
        var buf: [64]u8 = undefined;
        const txt = Builtins.asText(val, &buf);
        if (!NodeHttpClient.validateHeader(name, txt)) return false;
        const kn = self.internOrCopy(name, true);
        const kv = self.internOrCopy(txt, false);
        self.headers.append(work_alloc, .{ .name = kn.ptr, .value = kv.ptr, .name_owned = kn.owned, .value_owned = kv.owned }) catch @panic("out of memory");
        return true;
    }
    fn setResHeader(self: *HttpServerRes, name: []const u8, value: V) bool {
        if (!NodeHttpClient.validateHeader(name, "")) return false;
        if (value.isCol() and value.asCol().kind == .array) {
            NodeHttpClient.removeHeaderInList(work_alloc, &self.headers, name);
            for (value.asCol().items) |item| if (!self.appendResHeaderVal(name, item)) return false;
            return true;
        }
        if (value.isUndef() or value.isCol() or value.isCall()) return !RtHelpers.throwCodeError("TypeError", "ERR_HTTP_INVALID_HEADER_VALUE", "Invalid header value").isUndef();
        var buf: [64]u8 = undefined;
        const txt = Builtins.asText(value, &buf);
        if (!NodeHttpClient.validateHeader(name, txt)) return false;
        var found: ?usize = null;
        var i: usize = 0;
        while (i < self.headers.items.len) {
            if (std.ascii.eqlIgnoreCase(self.headers.items[i].name, name)) {
                if (found == null) {
                    const slot = &self.headers.items[i];
                    if (slot.value_owned) RtHelpers.freeConstBytes(work_alloc, slot.value);
                    const kv = self.internOrCopy(txt, false);
                    slot.value = kv.ptr;
                    slot.value_owned = kv.owned;
                    found = i;
                    i += 1;
                } else {
                    const p = self.headers.orderedRemove(i);
                    if (p.name_owned) RtHelpers.freeConstBytes(work_alloc, p.name);
                    if (p.value_owned) RtHelpers.freeConstBytes(work_alloc, p.value);
                }
            } else i += 1;
        }
        if (found != null) return true;
        const kn = self.internOrCopy(name, true);
        const kv = self.internOrCopy(txt, false);
        self.headers.append(work_alloc, .{ .name = kn.ptr, .value = kv.ptr, .name_owned = kn.owned, .value_owned = kv.owned }) catch @panic("out of memory");
        return true;
    }
    fn applyResHeaderObject(self: *HttpServerRes, hc: *Collection) bool {
        var pbuf: [ShapeTable.max_dense_props * 2]V = undefined;
        const pairs: []const V = if (hc.isDense()) blk: {
            var kbuf: [ShapeTable.max_dense_props]V = undefined;
            const n = ShapeTable.fillKeys(hc.shape_id, kbuf[0..hc.items.len]);
            for (0..n) |j| {
                pbuf[j * 2] = kbuf[j];
                pbuf[j * 2 + 1] = hc.items[j];
            }
            break :blk pbuf[0 .. n * 2];
        } else hc.items;
        var has_index = false;
        var i: usize = 0;
        while (i < pairs.len) : (i += 2) {
            if (!pairs[i].isStr()) continue;
            const k = pairs[i].asStr().bytes;
            if (k.len > 0 and k[0] == 0) continue;
            if (k.len > 0 and k[0] >= '0' and k[0] <= '9' and Objects.arrayIndex(k) != null) {
                has_index = true;
                break;
            }
        }
        if (!has_index) {
            i = 0;
            while (i + 1 < pairs.len) : (i += 2) {
                if (!pairs[i].isStr()) continue;
                const k = pairs[i].asStr().bytes;
                if (k.len > 0 and k[0] == 0) continue;
                if (!pairs[i + 1].isUndef() and !self.setResHeader(k, pairs[i + 1])) return false;
            }
            return true;
        }
        const order = Objects.ownIndices(pairs);
        defer allocator.free(order);
        for (order) |pos| if (!pairs[pos + 1].isUndef() and !self.setResHeader(pairs[pos].asStr().bytes, pairs[pos + 1])) return false;
        return true;
    }
    fn isUtf8Encoding(enc_arg: V) bool {
        if (enc_arg.isUndef()) return true;
        return enc_arg.isStr() and (std.ascii.eqlIgnoreCase(enc_arg.asStr().bytes, "utf8") or std.ascii.eqlIgnoreCase(enc_arg.asStr().bytes, "utf-8"));
    }
    fn writeDirectChunk(self: *HttpServerRes, conn: *HttpNbConn, bytes: []const u8, is_end: bool) void {
        if (!self.wire_head_flushed) {
            self.stream_chunked = conn.writeHeadAndChunk(self.status_code, self.status_message, self.headers.items, bytes, is_end);
            self.wire_head_flushed = true;
        } else conn.writeMoreChunk(bytes, is_end, self.stream_chunked);
    }
    fn borrowChunkBytes(chunk: V, enc_arg: V, tmp: *std.ArrayList(u8)) ?[]const u8 {
        if (chunk.isUndef()) return &.{};
        if (chunk.isStr() and isUtf8Encoding(enc_arg)) return chunk.asStr().bytes;
        if (chunk.isCol() and (chunk.asCol().kind == .typed_array or chunk.asCol().kind == .data_view)) if (BinaryViews.extractBytes(chunk)) |b| return b;
        return if (RtHelpers.appendChunkAlloc(allocator, tmp, chunk, enc_arg)) tmp.items else null;
    }
    fn finishExchange(self: *HttpServerRes) void {
        const ex = self.exchange orelse return;
        self.exchange = null;
        self.finished_ex = ex;
        if (!ex.fast_wait) ex.mutex.lockUncancelable(global_io);
        ex.status_code = self.status_code;
        ex.status_message = self.status_message;
        self.status_message = &.{};
        if (ex.res_headers.capacity > 0) NodeHttpClient.freePairs(work_alloc, &ex.res_headers);
        ex.res_headers = self.headers;
        self.headers = .empty;
        ex.res_body = self.body.toOwnedSlice(work_alloc) catch @panic("out of memory");
        if (ex.fast_wait) return ex.signalFast(2);
        ex.res_ready = true;
        ex.cond.signal(global_io);
        ex.mutex.unlock(global_io);
    }
    fn writeChunk(self: *HttpServerRes, chunk: V, enc_arg: V) bool {
        if (self.direct_conn) |conn| {
            var tmp: std.ArrayList(u8) = .empty;
            defer tmp.deinit(allocator);
            const bytes = borrowChunkBytes(chunk, enc_arg, &tmp) orelse return false;
            self.headers_sent = true;
            self.writeDirectChunk(conn, bytes, false);
            return true;
        }
        if (!NodeHttpAgent.appendBodyChunk(work_alloc, &self.body, chunk, enc_arg)) return false;
        self.headers_sent = true;
        return true;
    }
    fn endBody(self: *HttpServerRes, chunk: V, enc_arg: V) bool {
        if (self.direct_conn) |conn| {
            var tmp: std.ArrayList(u8) = .empty;
            defer tmp.deinit(allocator);
            const bytes = borrowChunkBytes(chunk, enc_arg, &tmp) orelse return false;
            self.headers_sent = true;
            self.writable_ended = true;
            self.writable_finished = true;
            self.writeDirectChunk(conn, bytes, true);
            self.direct_conn = null;
            conn.release();
            return true;
        }
        const fast_str = (comptime feat.binary) and self.body.items.len == 0 and chunk.isStr() and enc_arg.isUndef();
        if (fast_str and chunk.asStr().bytes.len > 0) {
            self.body.ensureTotalCapacityPrecise(work_alloc, chunk.asStr().bytes.len) catch @panic("out of memory");
            self.body.appendSliceAssumeCapacity(chunk.asStr().bytes);
        } else if (!fast_str and !NodeHttpAgent.appendBodyChunk(work_alloc, &self.body, chunk, enc_arg)) return false;
        self.headers_sent = true;
        self.writable_ended = true;
        self.writable_finished = true;
        self.finishExchange();
        return true;
    }
    fn closeHandles(self: *HttpServerRes) void {
        if (self.direct_conn) |conn| {
            if (!self.writable_ended) conn.abortResponse();
            self.direct_conn = null;
            conn.release();
        }
        if (self.exchange) |ex| {
            if (!self.writable_ended) ex.abort();
            self.exchange = null;
            ex.release();
        }
    }
    fn setProp(self: *HttpServerRes, name: []const u8, value: V) bool {
        if (std.mem.eql(u8, name, "statusCode")) {
            const n = NumberBuiltin.toNumber(value);
            if (!std.math.isFinite(n) or n < 100 or n > 999) _ = RtHelpers.throwCodeError("RangeError", "ERR_HTTP_INVALID_STATUS_CODE", "Invalid status code") else self.status_code = @intFromFloat(@trunc(n));
            return true;
        }
        if (std.mem.eql(u8, name, "statusMessage")) {
            RtHelpers.freeBytes(work_alloc, self.status_message);
            self.status_message = RtHelpers.toWebStringAlloc(work_alloc, value);
            return true;
        }
        return false;
    }
    fn resetFields(self: *HttpServerRes, retain: bool) void {
        NetEventList.clearAll(&self.listeners);
        self.closeHandles();
        if (self.finished_ex) |ex| {
            ex.release();
            self.finished_ex = null;
        }
        RtHelpers.freeBytes(work_alloc, self.status_message);
        self.status_message = &.{};
        if (retain) {
            NodeHttpClient.resetPairs(work_alloc, &self.headers, HttpObjPool.max_hdr_cap);
        } else {
            ExchangePool.recycleHdrBuf(&self.headers);
        }
        if (retain and self.body.capacity <= HttpObjPool.max_scratch_cap) {
            self.body.clearRetainingCapacity();
        } else {
            self.body.deinit(work_alloc);
            self.body = .empty;
        }
        self.status_code, self.scratch_used = .{ 200, 0 };
        self.headers_sent, self.wire_head_flushed, self.stream_chunked = .{ false, false, false };
        self.writable_ended, self.writable_finished, self.destroyed = .{ false, false, false };
    }
    fn deinit(self: *HttpServerRes) void {
        if (self.pool_idx < HttpObjPool.max_pool) return HttpObjPool.releaseRes(self);
        self.resetFields(false);
        allocator.destroy(self);
    }
};
const HttpServerPair = struct { inc: *HttpIncoming, res: *HttpServerRes };
pub const HttpObjPool = struct {
    const max_pool: usize = 128;
    const max_scratch_cap: usize = 4096;
    const max_hdr_cap: usize = 64;
    fn BitmapPool(comptime T: type) type {
        return struct {
            slots: [max_pool]?*T = @splat(null),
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
            fn acquire(self: *@This()) *T {
                if (self.popFreeIdx()) |idx| {
                    if (self.slots[idx]) |obj| {
                        self.slots[idx] = null;
                        return obj;
                    }
                    const obj = allocator.create(T) catch @panic("out of memory");
                    obj.* = .{ .pool_idx = idx };
                    return obj;
                }
                const obj = allocator.create(T) catch @panic("out of memory");
                obj.* = .{ .pool_idx = 255 };
                return obj;
            }
            fn release(self: *@This(), obj: *T) void {
                const idx = obj.pool_idx;
                if (idx < max_pool) {
                    obj.resetFields(true);
                    self.slots[idx] = obj;
                    self.free_mask[idx >> 6] |= (@as(u64, 1) << @intCast(idx & 63));
                    return;
                }
                obj.resetFields(false);
                allocator.destroy(obj);
            }
            fn cleanup(self: *@This()) void {
                for (&self.slots) |*slot| {
                    if (slot.*) |obj| {
                        obj.resetFields(false);
                        allocator.destroy(obj);
                        slot.* = null;
                    }
                }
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
                const dst = if (p.name.len <= stack_low.len) stack_low[0..p.name.len] else inner: {
                    heap_low = allocator.alloc(u8, p.name.len) catch @panic("out of memory");
                    break :inner heap_low.?;
                };
                for (p.name, 0..) |c, i| dst[i] = std.ascii.toLower(c);
                break :blk dst;
            };
            const val_v = if (!p.value_owned) str(p.value) else NodeHttpClient.makeHeaderVal(p.value);
            if (HttpSwar.eqlLower(low_k, "set-cookie")) {
                if (obj.asCol().lookup("set-cookie")) |slot| slot.asCol().pushItem(val_v) else obj.asCol().appendPair(str("set-cookie"), Collection.make(true, &.{val_v}));
            } else if (obj.asCol().lookup(low_k)) |slot| {
                val_v.drop();
                const sep: []const u8 = if (HttpSwar.eqlLower(low_k, "cookie")) "; " else ", ";
                slot.replace(String.adopt(std.mem.concat(allocator, u8, &.{ slot.asStr().bytes, sep, p.value }) catch @panic("out of memory")));
            } else {
                const key_v = if (static_k) |sk| str(sk) else if (heap_low) |hl| blk2: {
                    heap_low = null;
                    break :blk2 String.adopt(hl);
                } else String.copy(low_k);
                obj.asCol().appendPair(key_v, val_v);
            }
        }
        return obj;
    }
    fn acquireServerPair(conn: *HttpNbConn, raw_head: []const u8, method_raw: []const u8, url_off: usize, url_len: usize, is_http10: bool, spans: []const HttpHdrSpan, body_owned_main: []u8) HttpServerPair {
        const inc = acquireIncoming();
        inc.scratch.clearRetainingCapacity();
        inc.scratch.appendSlice(allocator, raw_head) catch @panic("out of memory");
        const buf = inc.scratch.items;
        inc.method = NodeHttpServer.internStaticMethod(method_raw) orelse buf[0..method_raw.len];
        inc.method_owned = false;
        inc.url = buf[url_off .. url_off + url_len];
        inc.url_owned = false;
        inc.http_version = if (is_http10) "1.0" else "1.1";
        inc.http_ver_owned = false;
        inc.slices_on_work_alloc = false;
        inc.raw_headers.clearRetainingCapacity();
        inc.raw_headers.ensureTotalCapacity(allocator, spans.len) catch @panic("out of memory");
        for (spans) |sp| {
            inc.raw_headers.appendAssumeCapacity(.{
                .name = buf[sp.name_off .. sp.name_off + sp.name_len],
                .value = buf[sp.val_off .. sp.val_off + sp.val_len],
                .name_owned = false,
                .value_owned = false,
            });
        }
        inc.body = body_owned_main;
        const res = acquireRes();
        conn.retain();
        res.direct_conn = conn;
        res.wire_head_flushed = false;
        res.stream_chunked = false;
        res.scratch_used = 0;
        return .{ .inc = inc, .res = res };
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
        if (self.js_obj) |o| {
            inline for (.{ "onmessage", "onclose", "onpong", "onerror", "onopen" }) |k| if (o.lookup(k)) |s| s.replace(.nil);
            o.drop();
            self.js_obj = null;
        }
    }
    fn emitOn(self: *WsServerConn, idx: usize, ev_name: []const u8, ev_args: []const V, ev_type: []const u8, code: ?u16, clean: bool) void {
        if (pending == null) if (self.js_obj) |o| if (o.lookup(ev_name)) |s| if (s.*.isCall()) {
            const h = s.read();
            defer h.drop();
            const ev = if (code) |c| Collection.make(false, &.{ str("type"), str(ev_type), str("code"), num(@floatFromInt(c)), str("reason"), ev_args[1].read(), str("wasClean"), boolean(clean) }) else if (idx == 0) Collection.make(false, &.{ str("type"), str(ev_type), str("data"), ev_args[0].read(), str("isBinary"), ev_args[1] }) else Collection.make(false, &.{ str("type"), str(ev_type), str("data"), ev_args[0].read() });
            defer ev.drop();
            NodeEvents.callBorrowed(h.asCall(), &.{ev}).drop();
            if (pending == null) Microtasks.drainTick();
        };
        if (pending == null) self.listeners[idx].emit(ev_args);
    }
    fn findKey(raw_head: []const u8, spans: []const HttpHdrSpan) ?[]const u8 {
        var is_ws, var key: ?[]const u8 = .{ false, null };
        for (spans) |sp| {
            const nm, const vl = .{ raw_head[sp.name_off .. sp.name_off + sp.name_len], raw_head[sp.val_off .. sp.val_off + sp.val_len] };
            if (HttpSwar.eqlLower(nm, "upgrade") and HttpNbIo.hasConnToken(vl, "websocket")) is_ws = true else if (std.ascii.eqlIgnoreCase(nm, "sec-websocket-key") and vl.len > 0) key = vl;
        }
        return if (is_ws) key else null;
    }
    fn sendFrame(self: *WsServerConn, op: u8, payload: []const u8) void {
        if (self.conn.closed or self.ready_state >= 3) return;
        var h: [10]u8 = undefined;
        h[0] = 0x80 | (op & 0x0F);
        var hl: usize = 2;
        if (payload.len <= 125) h[1] = @intCast(payload.len) else if (payload.len <= 65535) {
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
            if (self.js_obj) |obj| if (obj.lookup("readyState")) |rs| rs.replace(num(2));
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
        if (self.js_obj) |o| if (o.lookup("readyState")) |rs| rs.replace(num(3));
        if (!self.conn.closed) self.conn.finishGracefulClose();
        const rv = RtHelpers.makeStr(reason);
        defer rv.drop();
        self.emitOn(1, "onclose", &.{ num(@floatFromInt(code)), rv }, "close", code, was_clean);
        WsServerHub.remove(self);
    }
    fn dispatchFrame(self: *WsServerConn, fin: bool, op: u8, payload: []const u8) bool {
        if (op == 0x8) {
            const code: u16 = if (payload.len >= 2) std.mem.readInt(u16, payload[0..2], .big) else if (payload.len == 1) 1002 else 1005;
            self.sendClose(if (payload.len == 1) &.{ 0x03, 0xEA } else if (payload.len >= 2) payload[0..2] else &.{});
            self.finalize(code, if (payload.len > 2) payload[2..] else &.{}, payload.len != 1);
            return false;
        }
        if (op == 0x9) {
            self.sendFrame(0xA, payload);
            return true;
        }
        if (op == 0xA) {
            const b = BufferBuiltin.makeFromRaw(allocator.dupe(u8, payload) catch @panic("out of memory"), true);
            defer b.drop();
            self.emitOn(2, "onpong", &.{b}, "pong", null, false);
            return true;
        }
        const is_c = op == 0x0;
        if ((op != 0x1 and op != 0x2 and !is_c) or (is_c and (self.frag_op == 0 or self.frag_buf.items.len + payload.len > max_msg)) or (!is_c and self.frag_op != 0)) {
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
        const dv = if (is_bin) BufferBuiltin.makeFromRaw(allocator.dupe(u8, mb) catch @panic("out of memory"), true) else BufferBuiltin.decodeBytes(mb, .utf8);
        defer dv.drop();
        self.emitOn(0, "onmessage", &.{ dv, boolean(is_bin) }, "message", null, false);
        return true;
    }
};
