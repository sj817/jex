// Native node:http IncomingMessage and ServerResponse objects.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const feat = _zls.feat;
const BinaryViews = _zls.BinaryViews;
const BufferEncoding = _zls.BufferEncoding;
const Builtins = _zls.Builtins;
const Collection = _zls.Collection;
const ExchangePool = _zls.ExchangePool;
const HttpHdrSpan = _zls.HttpHdrSpan;
const HttpHeaderPair = _zls.HttpHeaderPair;
const HttpNbConn = _zls.HttpNbConn;
const HttpObjPool = _zls.HttpObjPool;
const NetEventList = _zls.NetEventList;
const NodeHttpAgent = _zls.NodeHttpAgent;
const NodeHttpClient = _zls.NodeHttpClient;
const NodeHttpServer = _zls.NodeHttpServer;
const NumberBuiltin = _zls.NumberBuiltin;
const Objects = _zls.Objects;
const PendingExchange = _zls.PendingExchange;
const RtHelpers = _zls.RtHelpers;
const ShapeTable = _zls.ShapeTable;
const V = _zls.V;
var allocator: std.mem.Allocator = undefined;
var global_io: std.Io = undefined;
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
    borrowed_raw_head: []const u8 = &.{},
    borrowed_url_off: u32 = 0,
    borrowed_url_len: u32 = 0,
    borrowed_method_len: u32 = 0,
    body: []u8 = &.{},
    delivered: bool = false,
    body_emitted: bool = false,
    destroyed: bool = false,
    paused: bool = false,
    resumed: bool = false,
    in_dispatch: bool = false,
    flush_scheduled: bool = false,
    encoding: ?BufferEncoding = null,
    listeners: [5]NetEventList = .{ .{}, .{}, .{}, .{}, .{} },

    fn sliceAlloc(self: *const HttpIncoming) std.mem.Allocator {
        if (self.slices_on_work_alloc) {
            return work_alloc;
        } else {
            return allocator;
        }
    }

    fn ensureHeaders(self: *HttpIncoming) V {
        if (self.headers_obj.isUndef()) {
            self.headers_obj = HttpObjPool.buildReqHeadersObj(self.raw_headers.items);
        }
        return self.headers_obj;
    }

    fn materializeToScratch(self: *HttpIncoming, spans: []const HttpHdrSpan) void {
        if (self.borrowed_raw_head.len == 0) return;
        self.scratch.clearRetainingCapacity();
        self.scratch.appendSlice(allocator, self.borrowed_raw_head) catch @panic("out of memory");
        const buf = self.scratch.items;
        const m = buf[0..self.borrowed_method_len];
        self.method = NodeHttpServer.internStaticMethod(m) orelse m;
        self.url = buf[self.borrowed_url_off .. self.borrowed_url_off + self.borrowed_url_len];
        for (spans, 0..) |sp, i| {
            self.raw_headers.items[i].name = buf[sp.name_off .. sp.name_off + sp.name_len];
            self.raw_headers.items[i].value = buf[sp.val_off .. sp.val_off + sp.val_len];
        }
        self.borrowed_raw_head = &.{};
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
        self.borrowed_raw_head = &.{};
        self.status_code = null;
        self.status_message = null;
        self.url_v = .undef;
        self.headers_obj = .undef;
        self.body = &.{};
        self.delivered, self.body_emitted, self.destroyed, self.paused, self.resumed = .{
            false,
            false,
            false,
            false,
            false,
        };
        self.in_dispatch, self.flush_scheduled, self.encoding = .{ false, false, null };
    }

    fn deinit(self: *HttpIncoming) void {
        if (self.pool_idx < HttpObjPool.max_pool) return HttpObjPool.releaseIncoming(self);
        self.resetFields(false);
        allocator.destroy(self);
    }

    fn reaches(self: *const HttpIncoming, target: *Collection) bool {
        return (if (self.headers_obj.storage()) |n|
            n.reaches(target)
        else
            false) or NetEventList.reachesAll(
            &self.listeners,
            target,
        );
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
    send_date: bool = true,
    pool_idx: u8 = 255,
    direct_conn: ?*HttpNbConn = null,
    exchange: ?*PendingExchange = null,
    finished_ex: ?*PendingExchange = null,
    listeners: [5]NetEventList = .{ .{}, .{}, .{}, .{}, .{} },

    const Interned = struct { ptr: []const u8, owned: bool };

    fn internOrCopy(self: *HttpServerRes, src: []const u8, comptime is_name: bool) Interned {
        if (comptime is_name) {
            if (NodeHttpClient.static_raw_headers.getIndex(src)) |i| {
                return .{ .ptr = NodeHttpClient.static_raw_headers.keys()[i], .owned = false };
            }
        } else {
            if (NodeHttpClient.common_hdr_vals.getIndex(src)) |i| {
                return .{ .ptr = NodeHttpClient.common_hdr_vals.keys()[i], .owned = false };
            }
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
        if (val.isUndef() or val.isCol() or val.isCall()) {
            return !RtHelpers.throwCodeError(
                "TypeError",
                "ERR_HTTP_INVALID_HEADER_VALUE",
                "Invalid header value",
            ).isUndef();
        }
        var buf: [64]u8 = undefined;
        const txt = Builtins.asText(val, &buf);
        if (!NodeHttpClient.validateHeader(name, txt)) return false;
        const kn = self.internOrCopy(name, true);
        const kv = self.internOrCopy(txt, false);
        self.headers.append(
            work_alloc,
            .{ .name = kn.ptr, .value = kv.ptr, .name_owned = kn.owned, .value_owned = kv.owned },
        ) catch @panic("out of memory");
        return true;
    }

    fn setResHeader(self: *HttpServerRes, name: []const u8, value: V) bool {
        if (!NodeHttpClient.validateHeader(name, "")) return false;
        if (value.isCol() and value.asCol().kind == .array) {
            NodeHttpClient.removeHeaderInList(work_alloc, &self.headers, name);
            for (value.asCol().items) |item| if (!self.appendResHeaderVal(name, item)) return false;
            return true;
        }
        if (value.isUndef() or value.isCol() or value.isCall()) {
            return !RtHelpers.throwCodeError(
                "TypeError",
                "ERR_HTTP_INVALID_HEADER_VALUE",
                "Invalid header value",
            ).isUndef();
        }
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
        self.headers.append(
            work_alloc,
            .{ .name = kn.ptr, .value = kv.ptr, .name_owned = kn.owned, .value_owned = kv.owned },
        ) catch @panic("out of memory");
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
                if (!pairs[i + 1].isUndef() and !self.setResHeader(k, pairs[i + 1])) {
                    return false;
                }
            }
            return true;
        }
        const order = Objects.ownIndices(pairs);

        defer allocator.free(order);
        for (order) |pos| if (!pairs[pos + 1].isUndef() and
            !self.setResHeader(pairs[pos].asStr().bytes, pairs[pos + 1]))
            return false;
        return true;
    }

    fn isUtf8Encoding(enc_arg: V) bool {
        if (enc_arg.isUndef()) return true;
        return enc_arg.isStr() and
            (std.ascii.eqlIgnoreCase(enc_arg.asStr().bytes, "utf8") or std.ascii.eqlIgnoreCase(
                enc_arg.asStr().bytes,
                "utf-8",
            ));
    }

    fn writeDirectChunk(self: *HttpServerRes, conn: *HttpNbConn, bytes: []const u8, is_end: bool) void {
        if (!self.wire_head_flushed) {
            self.stream_chunked = conn.writeHeadAndChunk(
                self.status_code,
                self.status_message,
                self.headers.items,
                bytes,
                is_end,
            );
            self.wire_head_flushed = true;
        } else conn.writeMoreChunk(bytes, is_end, self.stream_chunked);
    }

    fn borrowChunkBytes(chunk: V, enc_arg: V, tmp: *std.ArrayList(u8)) ?[]const u8 {
        if (chunk.isUndef()) return &.{};
        if (chunk.isStr() and isUtf8Encoding(enc_arg)) return chunk.asStr().bytes;
        if (chunk.isCol() and (chunk.asCol().kind == .typed_array or chunk.asCol().kind == .data_view)) {
            if (BinaryViews.extractBytes(chunk)) |b| {
                return b;
            }
        }
        if (RtHelpers.appendChunkAlloc(allocator, tmp, chunk, enc_arg)) {
            return tmp.items;
        }
        return null;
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
        if (!NodeHttpAgent.appendBodyChunk(work_alloc, &self.body, chunk, enc_arg)) {
            return false;
        }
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
        const fast_str =
            (comptime feat.binary) and self.body.items.len == 0 and chunk.isStr() and enc_arg.isUndef();
        if (fast_str and chunk.asStr().bytes.len > 0) {
            self.body.ensureTotalCapacityPrecise(
                work_alloc,
                chunk.asStr().bytes.len,
            ) catch @panic("out of memory");
            self.body.appendSliceAssumeCapacity(chunk.asStr().bytes);
        } else if (!fast_str and !NodeHttpAgent.appendBodyChunk(work_alloc, &self.body, chunk, enc_arg)) {
            return false;
        }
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
            if (!std.math.isFinite(n) or n < 100 or n > 999) {
                _ = RtHelpers.throwCodeError(
                    "RangeError",
                    "ERR_HTTP_INVALID_STATUS_CODE",
                    "Invalid status code",
                );
            } else {
                self.status_code = @intFromFloat(@trunc(n));
            }
            return true;
        }
        if (std.mem.eql(u8, name, "statusMessage")) {
            RtHelpers.freeBytes(work_alloc, self.status_message);
            self.status_message = RtHelpers.toWebStringAlloc(work_alloc, value);
            return true;
        }
        if (std.mem.eql(u8, name, "sendDate")) {
            self.send_date = value.truthy();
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
        self.send_date = true;
    }

    fn deinit(self: *HttpServerRes) void {
        if (self.pool_idx < HttpObjPool.max_pool) return HttpObjPool.releaseRes(self);
        self.resetFields(false);
        allocator.destroy(self);
    }
};
