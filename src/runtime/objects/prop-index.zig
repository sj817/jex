// O(1) open-addressing property hash index for large JS objects (> 12 props),
// ArrayExtras, Collection kinds/payloads, and bump-first CollectionPool slabs.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const AbortControllerObj = _zls.AbortControllerObj;
const AbortSignalObj = _zls.AbortSignalObj;
const ArrayBufferObj = _zls.ArrayBufferObj;
const AsyncFrame = _zls.AsyncFrame;
const AsyncLocalObj = _zls.AsyncLocalObj;
const BigIntObj = _zls.BigIntObj;
const BlobObj = _zls.BlobObj;
const BroadcastChannelObj = _zls.BroadcastChannelObj;
const ByteView = _zls.ByteView;
const ChildProcessObj = _zls.ChildProcessObj;
const ChildStreamObj = _zls.ChildStreamObj;
const Class = _zls.Class;
const Collection = _zls.Collection;
const CollectionOps = _zls.CollectionOps;
const ConsoleObj = _zls.ConsoleObj;
const CryptoCipherObj = _zls.CryptoCipherObj;
const CryptoDhObj = _zls.CryptoDhObj;
const CryptoEcdhObj = _zls.CryptoEcdhObj;
const CryptoHasher = _zls.CryptoHasher;
const CryptoKeyObj = _zls.CryptoKeyObj;
const CryptoSignObj = _zls.CryptoSignObj;
const DataViewObj = _zls.DataViewObj;
const DgramSocketObj = _zls.DgramSocketObj;
const DiagChannelObj = _zls.DiagChannelObj;
const EventEmitterObj = _zls.EventEmitterObj;
const EventObj = _zls.EventObj;
const EventTargetObj = _zls.EventTargetObj;
const FormDataObj = _zls.FormDataObj;
const FsDirObj = _zls.FsDirObj;
const FsFileHandleObj = _zls.FsFileHandleObj;
const HeadersObject = _zls.HeadersObject;
const HttpClientReq = _zls.HttpClientReq;
const HttpIncoming = _zls.HttpIncoming;
const HttpServer = _zls.HttpServer;
const HttpServerRes = _zls.HttpServerRes;
const IterState = _zls.IterState;
const LangOps = _zls.LangOps;
const MapTable = _zls.MapTable;
const MessageChannelObj = _zls.MessageChannelObj;
const MessagePortObj = _zls.MessagePortObj;
const MimeParamsObj = _zls.MimeParamsObj;
const MimeTypeObj = _zls.MimeTypeObj;
const NetBlockListObj = _zls.NetBlockListObj;
const NetServerObj = _zls.NetServerObj;
const NetSocketAddrObj = _zls.NetSocketAddrObj;
const NetSocketObj = _zls.NetSocketObj;
const NodeStreamObj = _zls.NodeStreamObj;
const PromiseState = _zls.PromiseState;
const ProxyObj = _zls.ProxyObj;
const ReadlineObj = _zls.ReadlineObj;
const RegexObject = _zls.RegexObject;
const RequestObject = _zls.RequestObject;
const ResponseObject = _zls.ResponseObject;
const SearchParams = _zls.SearchParams;
const ShapeTable = _zls.ShapeTable;
const StringDecoderObj = _zls.StringDecoderObj;
const SymbolObj = _zls.SymbolObj;
const TestCtxObj = _zls.TestCtxObj;
const TestMockObj = _zls.TestMockObj;
const TextCodec = _zls.TextCodec;
const TlsSocketObj = _zls.TlsSocketObj;
const TypedArrayObj = _zls.TypedArrayObj;
const UrlObject = _zls.UrlObject;
const V = _zls.V;
const WeakTable = _zls.WeakTable;
const WebSocketObj = _zls.WebSocketObj;
const WebStreamObj = _zls.WebStreamObj;
const X509CertObj = _zls.X509CertObj;
const fail = _zls.fail;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var pending: ?V = null;
// @jex-zls:end
pub const CollectionKind = enum { array, object, map, set, weak_map, weak_set, bigint, symbol, iterator, date, regexp, promise, async_frame, bytes, url, search_params, text_codec, crypto_hash, headers, http_request, http_response, http_server, http_incoming, http_server_res, http_client_req, event_emitter, web_event, event_target, abort_signal, abort_controller, array_buffer, typed_array, data_view, blob, string_decoder, child_process, child_stream, node_stream, net_server, net_socket, net_blocklist, net_sockaddr, dgram_socket, readline, web_stream, form_data, crypto_cipher, console_obj, crypto_key, crypto_sign, crypto_ecdh, crypto_dh, x509_cert, diag_channel, async_local, web_socket, message_channel, message_port, broadcast_channel, tls_socket, test_ctx, test_mock, fs_dir, fs_handle, mime_type, mime_params, proxy };

pub const CollectionPayload = union {
    none: void,
    prop_index: ?*PropIndex,
    array_extra: ?*ArrayExtras,
    time_ms: f64,
    table: ?*MapTable,
    weak_table: ?*WeakTable,
    bigint: ?*BigIntObj,
    symbol: ?*SymbolObj,
    iter: ?*IterState,
    regex: ?*RegexObject,
    promise: ?*PromiseState,
    async_frame: ?*AsyncFrame,
    bytes: ?*ByteView,
    url: ?*UrlObject,
    search_params: ?*SearchParams,
    text_codec: ?*TextCodec,
    crypto_hash: ?*CryptoHasher,
    headers: ?*HeadersObject,
    http_request: ?*RequestObject,
    http_response: ?*ResponseObject,
    http_server: ?*HttpServer,
    http_incoming: ?*HttpIncoming,
    http_server_res: ?*HttpServerRes,
    http_client_req: ?*HttpClientReq,
    event_emitter: ?*EventEmitterObj,
    web_event: ?*EventObj,
    event_target: ?*EventTargetObj,
    abort_signal: ?*AbortSignalObj,
    abort_controller: ?*AbortControllerObj,
    array_buffer: ?*ArrayBufferObj,
    typed_array: ?*TypedArrayObj,
    data_view: ?*DataViewObj,
    blob: ?*BlobObj,
    string_decoder: ?*StringDecoderObj,
    child_process: ?*ChildProcessObj,
    child_stream: ?*ChildStreamObj,
    node_stream: ?*NodeStreamObj,
    net_server: ?*NetServerObj,
    net_socket: ?*NetSocketObj,
    net_blocklist: ?*NetBlockListObj,
    net_sockaddr: ?*NetSocketAddrObj,
    dgram_socket: ?*DgramSocketObj,
    readline: ?*ReadlineObj,
    web_stream: ?*WebStreamObj,
    form_data: ?*FormDataObj,
    crypto_cipher: ?*CryptoCipherObj,
    console_obj: ?*ConsoleObj,
    crypto_key: ?*CryptoKeyObj,
    crypto_sign: ?*CryptoSignObj,
    crypto_ecdh: ?*CryptoEcdhObj,
    crypto_dh: ?*CryptoDhObj,
    x509_cert: ?*X509CertObj,
    diag_channel: ?*DiagChannelObj,
    async_local: ?*AsyncLocalObj,
    web_socket: ?*WebSocketObj,
    message_channel: ?*MessageChannelObj,
    message_port: ?*MessagePortObj,
    broadcast_channel: ?*BroadcastChannelObj,
    tls_socket: ?*TlsSocketObj,
    test_ctx: ?*TestCtxObj,
    test_mock: ?*TestMockObj,
    fs_dir: ?*FsDirObj,
    fs_handle: ?*FsFileHandleObj,
    mime_type: ?*MimeTypeObj,
    mime_params: ?*MimeParamsObj,
    proxy: ?*ProxyObj,
};

pub const ArrayExtras = struct {
    match_index: ?usize = null,
    match_input: ?V = null,
    match_groups: ?V = null,
    template_raw: ?V = null,

    fn deinit(self: *ArrayExtras) void {
        if (self.match_input) |v| v.drop();
        if (self.match_groups) |v| v.drop();
        if (self.template_raw) |v| v.drop();
        allocator.destroy(self);
    }
    fn clone(self: *const ArrayExtras) *ArrayExtras {
        const copy = allocator.create(ArrayExtras) catch @panic("out of memory");
        copy.* = .{
            .match_index = self.match_index,
            .match_input = if (self.match_input) |v| v.read() else null,
            .match_groups = if (self.match_groups) |v| v.read() else null,
            .template_raw = if (self.template_raw) |v| v.read() else null,
        };
        return copy;
    }
};

pub const PropIndex = struct {
    // Each slot packs `(hash_tag << 24) | (pair_index + 1)`, or 0 for empty.
    slots: []u32,
    count: u32,

    const threshold_items: usize = 24; // Build hash index once object has >= 12 properties.
    const idx_mask: u32 = 0x00ff_ffff;
    const tag_mask: u32 = 0xff00_0000;

    inline fn hashKey(key: []const u8) u32 {
        var h: u32 = 2166136261 ^ @as(u32, @truncate(key.len));
        var i: usize = 0;
        while (i + 4 <= key.len) : (i += 4) {
            const w = std.mem.readInt(u32, key[i..][0..4], .little);
            h = (h ^ w) *% 0x85eb_ca6b;
            h = std.math.rotl(u32, h, 13);
        }
        while (i < key.len) : (i += 1) {
            h ^= key[i];
            h *%= 16777619;
        }
        h ^= h >> 16;
        h *%= 0x7feb_352d;
        h ^= h >> 15;
        return h;
    }
    inline fn hashTag(h: u32) u32 {
        return h & tag_mask;
    }
    fn createFor(items: []const V) *PropIndex {
        const pairs = items.len >> 1;
        var cap: usize = 32;
        while (cap < pairs * 2) cap <<= 1;
        const self = allocator.create(PropIndex) catch @panic("out of memory");
        const slots = allocator.alloc(u32, cap) catch @panic("out of memory");
        @memset(slots, 0);
        self.* = .{ .slots = slots, .count = 0 };
        var i: usize = 0;
        while (i < items.len) : (i += 2) {
            if (items[i].isStr()) self.insertNoGrow(items, items[i].asStr().bytes, @intCast(i >> 1));
        }
        return self;
    }
    fn deinit(self: *PropIndex) void {
        allocator.free(self.slots);
        allocator.destroy(self);
    }
    fn insertNoGrow(self: *PropIndex, items: []const V, key: []const u8, pair_idx: u32) void {
        const mask = self.slots.len - 1;
        const h = hashKey(key);
        const tag = hashTag(h);
        var pos = @as(usize, h) & mask;
        while (true) {
            const sl = self.slots[pos];
            if (sl == 0) {
                self.slots[pos] = tag | (pair_idx + 1);
                self.count += 1;
                return;
            }
            if ((sl & tag_mask) == tag) {
                const existing = items[@as(usize, (sl & idx_mask) - 1) * 2].asStr().bytes;
                if (existing.len == key.len and (existing.ptr == key.ptr or std.mem.eql(u8, existing, key))) return;
            }
            pos = (pos + 1) & mask;
        }
    }
    fn grow(self: *PropIndex, items: []const V) void {
        const old = self.slots;
        const new_slots = allocator.alloc(u32, old.len * 2) catch @panic("out of memory");
        @memset(new_slots, 0);
        self.slots = new_slots;
        self.count = 0;
        for (old) |sl| {
            if (sl == 0) continue;
            const pair_idx = (sl & idx_mask) - 1;
            self.insertNoGrow(items, items[@as(usize, pair_idx) * 2].asStr().bytes, pair_idx);
        }
        allocator.free(old);
    }
    fn put(self: *PropIndex, items: []const V, key: []const u8, pair_idx: u32) void {
        if ((@as(usize, self.count) + 1) * 10 >= self.slots.len * 7) self.grow(items);
        self.insertNoGrow(items, key, pair_idx);
    }
    inline fn lookup(self: *const PropIndex, items: []V, key: []const u8) ?*V {
        const mask = self.slots.len - 1;
        const h = hashKey(key);
        const tag = hashTag(h);
        var pos = @as(usize, h) & mask;
        while (true) {
            const sl = self.slots[pos];
            if (sl == 0) return null;
            if ((sl & tag_mask) == tag) {
                const idx = @as(usize, (sl & idx_mask) - 1) * 2;
                const existing = items[idx].asStr().bytes;
                if (existing.len == key.len and (existing.ptr == key.ptr or std.mem.eql(u8, existing, key)))
                    return &items[idx + 1];
            }
            pos = (pos + 1) & mask;
        }
    }
    fn callGetter(receiver: V, g: *const V) V {
        if (!g.isCall()) return .undef;
        const guard = receiver.read();
        defer guard.drop();
        const gf = g.read();
        defer gf.drop();
        return gf.asCall().callWithReceiver(receiver, &.{});
    }
    fn callSetter(receiver: V, s: *const V, value: V) void {
        if (!s.isCall()) {
            value.drop();
            return;
        }
        const guard = receiver.read();
        defer guard.drop();
        const sf = s.read();
        defer sf.drop();
        sf.asCall().callWithReceiver(receiver, &.{value}).drop();
    }
};

pub const CycleDiag = struct {
    const CycleHop = struct { edge: []const u8, next: *Collection, is_fn: bool, is_prop: bool };
    fn kindLabel(c: *const Collection) []const u8 {
        if (c.kind == .object) return if (c.is_class) "Class" else if (c.class_id != null) "Instance" else "Object";
        if (c.kind == .array) return if (c.owner_slots != 0 or c.props != null) "Closure" else "Array";
        return if (c.kind == .map) "Map" else if (c.kind == .set) "Set" else if (c.kind == .promise) "Promise" else @tagName(c.kind);
    }
    fn putFmt(buf: []u8, pos: usize, comptime fmt: []const u8, args: anytype) usize {
        const s = std.fmt.bufPrint(buf[pos..], fmt, args) catch fail("cyclic reference");
        return pos + s.len;
    }
    fn failFmt(buf: []u8, pos: usize, comptime fmt: []const u8, args: anytype) noreturn {
        const end = putFmt(buf, pos, fmt, args);
        fail(buf[0..end]);
    }
    fn putHop(buf: []u8, pos: usize, pre: []const u8, kind: []const u8, is_arr: bool, edge: []const u8) usize {
        if (edge.len == 0 or edge[0] == '[') return putFmt(buf, pos, "{s}{s}{s}", .{ pre, kind, edge });
        if (is_arr) return putFmt(buf, pos, "{s}{s}[{s}]", .{ pre, kind, edge });
        if (edge[0] != 0) return putFmt(buf, pos, "{s}{s}.{s}", .{ pre, kind, edge });
        if (edge.len >= 3 and (edge[1] == 'g' or edge[1] == 's') and edge[2] == ':') return putFmt(buf, pos, "{s}{s}.{s} {s}", .{ pre, kind, if (edge[1] == 'g') "get" else "set", edge[3..] });
        if (std.mem.indexOfScalar(u8, edge, ':')) |ci| if (std.mem.startsWith(u8, edge, "\x00#s") or std.mem.startsWith(u8, edge, "\x00p:")) return putFmt(buf, pos, "{s}{s}.#{s}", .{ pre, kind, edge[ci + 1 ..] });
        return putFmt(buf, pos, "{s}{s}.{s}", .{ pre, kind, if (std.mem.eql(u8, edge, "\x00proto")) "__proto__" else "[internal]" });
    }
    fn stepTo(v: V, target: *Collection, seen: []const u64) ?*Collection {
        const n = v.storage() orelse return null;
        if (n.id == target.id) return n;
        for (seen) |sid| if (sid == n.id) return null;
        Collection.epoch += 1;
        return if (n.reaches(target)) n else null;
    }
    fn findNextHop(cur: *Collection, target: *Collection, seen: []const u64, ibuf: *[24]u8) ?CycleHop {
        for ([_]?*Collection{ cur.props, if (cur.kind == .object) cur else null }) |mo| if (mo) |obj| {
            if (obj.id == target.id) return .{ .edge = "[props]", .next = obj, .is_fn = false, .is_prop = false };
            if (obj.isDense()) {
                var kbuf: [ShapeTable.max_dense_props]V = undefined;
                const kn = ShapeTable.fillKeys(obj.shape_id, kbuf[0..obj.items.len]);
                for (obj.items, 0..) |val, k| if (stepTo(val, target, seen)) |n| return .{ .edge = if (k < kn) kbuf[k].asStr().bytes else "[prop]", .next = n, .is_fn = val.isCall(), .is_prop = true };
            } else {
                var i: usize = 0;
                while (i + 1 < obj.items.len) : (i += 2) {
                    if (stepTo(obj.items[i + 1], target, seen)) |n| return .{ .edge = if (obj.items[i].isStr()) obj.items[i].asStr().bytes else "[symbol]", .next = n, .is_fn = obj.items[i + 1].isCall(), .is_prop = true };
                }
            }
        };
        if (cur.kind == .array) {
            for (cur.items, 0..) |val, idx| if (stepTo(val, target, seen)) |n| return .{ .edge = std.fmt.bufPrint(ibuf, "{d}", .{idx}) catch "[item]", .next = n, .is_fn = val.isCall(), .is_prop = false };
            if (cur.data.array_extra) |ex| {
                if (ex.match_groups) |g| if (stepTo(g, target, seen)) |n| return .{ .edge = "groups", .next = n, .is_fn = false, .is_prop = true };
                if (ex.template_raw) |r| if (stepTo(r, target, seen)) |n| return .{ .edge = "raw", .next = n, .is_fn = false, .is_prop = true };
            }
        }
        if (cur.kind == .map or cur.kind == .set) for (cur.data.table.?.entries.items) |row| if (row.active) {
            for ([_]V{ row.key, row.value }) |v| if (stepTo(v, target, seen)) |n| return .{ .edge = "[entry]", .next = n, .is_fn = v.isCall(), .is_prop = false };
        };
        return null;
    }
    fn failCycleImpl(owner_kind: []const u8, edge: []const u8, self: *Collection, node: *Collection, node_is_fn: bool) noreturn {
        var buf: [320]u8 = undefined;
        var pos = putHop(&buf, 0, "cyclic reference: ", owner_kind, self.kind == .array and !std.mem.eql(u8, owner_kind, "Function"), edge);
        if (node.id == self.id) failFmt(&buf, pos, " -> self", .{});
        var seen: [8]u64 = undefined;
        var cur = node;
        var cur_fn = node_is_fn or (cur.kind == .array and (cur.owner_slots != 0 or cur.props != null));
        for (0..seen.len) |d| {
            seen[d] = cur.id;
            const cur_kind = if (cur_fn) "Closure" else kindLabel(cur);
            var ibuf: [24]u8 = undefined;
            const hop = findNextHop(cur, self, seen[0 .. d + 1], &ibuf) orelse failFmt(&buf, pos, " -> {s} -> {s}", .{ cur_kind, owner_kind });
            pos = putHop(&buf, pos, " -> ", cur_kind, cur.kind == .array and !hop.is_prop, hop.edge);
            if (hop.next.id == self.id) fail(buf[0..pos]);
            cur = hop.next;
            cur_fn = hop.is_fn;
        }
        failFmt(&buf, pos, " -> {s}", .{owner_kind});
    }
    fn failCycleFrom(owner_kind: []const u8, edge: []const u8, self: *Collection, node: *Collection) noreturn {
        failCycleImpl(owner_kind, edge, self, node, false);
    }
    fn failCycle(self: *Collection, edge: []const u8, node: *Collection) noreturn {
        failCycleImpl(kindLabel(self), edge, self, node, false);
    }
    fn failCycleIdx(self: *Collection, idx: usize, node: *Collection, is_fn: bool) noreturn {
        var ibuf: [24]u8 = undefined;
        failCycleImpl(kindLabel(self), std.fmt.bufPrint(&ibuf, "{d}", .{idx}) catch "[item]", self, node, is_fn);
    }
};

pub const DefineIC = struct {
    const empty: u32 = std.math.maxInt(u32);
    from_shape: u32 = empty,
    to_shape: u32 = 0,
    slot_idx: u32 = 0,
    from_shape2: u32 = empty,
    to_shape2: u32 = 0,
    slot_idx2: u32 = 0,
    const Mega = struct { from: u32 = empty, to: u32 = 0, slot: u32 = 0, own: bool = false, key: []const u8 = &.{} };
    var mega: [256]Mega = @splat(.{});
    inline fn megaIdx(s: u32, key: []const u8) usize {
        return ((s *% 2654435761) ^ PropIndex.hashKey(key)) & 255;
    }
    inline fn checkFast(c: *Collection, comptime key: []const u8, value: V) void {
        @setEvalBranchQuota(100_000);
        if (value.isCol() and !(use_arc and c.refs == 1 and !c.has_weak and value.asCol().id != c.id)) CollectionOps.checkCycleNamed(c, key, value);
    }
    inline fn tryApply(c: *Collection, from_s: u32, to_s: u32, slot_i: u32, comptime key: []const u8, value: V) bool {
        @setEvalBranchQuota(100_000);
        if (to_s == from_s) {
            checkFast(c, key, value);
            c.items[slot_i].replace(value);
            return true;
        }
        if (Collection.use_dense_vals) {
            if (c.isDense() and c.items.len == slot_i and c.cap >= slot_i + 1 and c.is_extensible) {
                checkFast(c, key, value);
                const idx: usize = slot_i;
                c.items = c.items.ptr[0 .. idx + 1];
                c.items[idx] = value;
                c.shape_id = to_s;
                return true;
            }
            return false;
        }
        if (c.items.len == slot_i and c.cap >= slot_i + 2 and c.is_extensible) {
            checkFast(c, key, value);
            const idx: usize = slot_i;
            c.items = c.items.ptr[0 .. idx + 2];
            c.items[idx] = str(key);
            c.items[idx + 1] = value;
            c.shape_id = to_s;
            return true;
        }
        return false;
    }
    inline fn defineStr(comptime own: bool, base: V, comptime key: []const u8, value: V, ic: *DefineIC) void {
        @setEvalBranchQuota(100_000);
        if (base.isCol()) {
            const c = base.asCol();
            if (!c.is_frozen and !value.isCall()) {
                const s = c.shape_id;
                if (s == ic.from_shape) {
                    if (tryApply(c, ic.from_shape, ic.to_shape, ic.slot_idx, key, value)) return;
                } else if (s == ic.from_shape2) {
                    if (tryApply(c, ic.from_shape2, ic.to_shape2, ic.slot_idx2, key, value)) return;
                } else if (s != 0) {
                    const m = mega[megaIdx(s, key)];
                    if (m.from == s and m.own == own and m.key.len == key.len and (m.key.ptr == key.ptr or std.mem.eql(u8, m.key, key))) {
                        if (tryApply(c, m.from, m.to, m.slot, key, value)) return;
                    }
                }
            }
        }
        @call(.never_inline, defineStrMiss, .{ own, base, key, value, ic });
    }
    fn defineStrMiss(comptime own: bool, base: V, key: []const u8, value: V, ic: *DefineIC) void {
        var can_cache = false;
        var prev_shape: u32 = 0;
        var prev_len: usize = 0;
        if (base.isCol()) {
            const c = base.asCol();
            prev_shape = c.shape_id;
            prev_len = c.items.len;
            const cls_ok = own or (if (c.class_id) |cid| Class.canCacheSet(cid) else true);
            can_cache = c.kind == .object and prev_shape != 0 and (!Collection.use_dense_vals or c.isDense() or prev_len == 0) and prev_shape != ic.from_shape and prev_shape != ic.from_shape2 and !c.has_accessor and !c.has_proto and prev_len + 2 < (if (Collection.use_dense_vals) ShapeTable.max_dense_props + 2 else PropIndex.threshold_items) and cls_ok and !ShapeTable.isUnsafeSpecialKey(key) and !std.mem.eql(u8, key, "__proto__") and !std.mem.eql(u8, key, "constructor");
        }
        if (comptime own) LangOps.defineOwn(base, str(key), value) else CollectionOps.define(base, str(key), value);
        if (pending == null and can_cache) {
            const c = base.asCol();
            const step_n: usize = if (Collection.use_dense_vals and c.isDense()) 1 else 2;
            const hit: ?[2]u32 = if (c.items.len == prev_len + step_n and c.shape_id != 0 and c.data.prop_index == null)
                .{ c.shape_id, @intCast(prev_len) }
            else if (c.items.len == prev_len and c.shape_id == prev_shape and !c.is_frozen)
                if (c.lookupIdx(key)) |vidx| .{ prev_shape, @intCast(vidx) } else null
            else
                null;
            if (hit) |h| {
                if (ic.from_shape == empty) {
                    ic.from_shape = prev_shape;
                    ic.to_shape = h[0];
                    ic.slot_idx = h[1];
                } else if (ic.from_shape2 == empty) {
                    ic.from_shape2 = prev_shape;
                    ic.to_shape2 = h[0];
                    ic.slot_idx2 = h[1];
                } else {
                    mega[megaIdx(prev_shape, key)] = .{ .from = prev_shape, .to = h[0], .slot = h[1], .own = own, .key = key };
                }
            }
        }
    }
};
