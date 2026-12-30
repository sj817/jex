// O(1) open-addressing property hash index for large JS objects (> 12 props),
// rare out-of-line ArrayExtras, Collection kind/payload definitions, and
// single-allocation inline-tail CollectionPool slab freelist.
const CollectionKind = enum { array, object, map, set, weak_map, weak_set, bigint, symbol, iterator, date, regexp, promise, async_frame, bytes, url, search_params, text_codec, crypto_hash, headers, http_request, http_response, http_server, http_incoming, http_server_res, http_client_req, event_emitter, web_event, event_target, abort_signal, abort_controller, array_buffer, typed_array, data_view, blob, string_decoder, child_process, child_stream, node_stream, net_server, net_socket, net_blocklist, net_sockaddr, dgram_socket, readline, web_stream, form_data, crypto_cipher, console_obj, crypto_key, crypto_sign, crypto_ecdh, crypto_dh, x509_cert, diag_channel, async_local, web_socket, message_channel, message_port, broadcast_channel, tls_socket, test_ctx, test_mock, fs_dir, fs_handle, mime_type, mime_params, proxy };

const CollectionPayload = union {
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

const CollectionPool = struct {
    const Block4 = struct { col: Collection, tail: [4]V };
    const Block8 = struct { col: Collection, tail: [8]V };
    const Block16 = struct { col: Collection, tail: [16]V };
    const Bucket = struct { head: ?*Collection = null, count: usize = 0 };
    var buckets: [4]Bucket = @splat(.{});

    inline fn initPayload(kind: CollectionKind) CollectionPayload {
        return switch (kind) {
            .object => .{ .prop_index = null },
            .array => .{ .array_extra = null },
            .date => .{ .time_ms = std.math.nan(f64) },
            else => .{ .none = {} },
        };
    }
    inline fn popBlock(comptime B: type, b: *Bucket) *B {
        if (b.head) |c| {
            b.head = c.props;
            b.count -= 1;
            return if (comptime B == Collection) c else @fieldParentPtr("col", c);
        }
        return allocator.create(B) catch @panic("out of memory");
    }
    inline fn pushBlock(comptime B: type, self: *Collection, b: *Bucket, comptime max_n: usize) void {
        if (b.count < max_n) {
            self.props = b.head;
            b.head = self;
            b.count += 1;
        } else allocator.destroy(if (comptime B == Collection) self else @as(*B, @fieldParentPtr("col", self)));
    }
    fn drainBlock(comptime B: type, b: *Bucket) void {
        while (b.head) |c| {
            b.head = c.props;
            allocator.destroy(if (comptime B == Collection) c else @as(*B, @fieldParentPtr("col", c)));
        }
        b.count = 0;
    }

    fn allocCap(kind: CollectionKind, len: usize, min_cap: usize, id: u64) *Collection {
        const is_seq = kind == .array or kind == .object;
        const need_items: usize = if (is_seq) len else 0;
        const want_cap: usize = if (is_seq) @max(len, min_cap) else 0;
        const init_data = initPayload(kind);
        if (want_cap == 0) {
            const self = popBlock(Collection, &buckets[0]);
            self.* = .{ .kind = kind, .id = id, .items = &.{}, .cap = 0, .inline_bucket = 1, .inline_attached = false, .data = init_data };
            return self;
        }
        inline for (.{ .{ Block4, 4, 2, 1 }, .{ Block8, 8, 3, 2 }, .{ Block16, 16, 4, 3 } }) |spec| {
            if (want_cap <= spec[1]) {
                const blk_ptr = popBlock(spec[0], &buckets[spec[3]]);
                blk_ptr.col = .{ .kind = kind, .id = id, .items = blk_ptr.tail[0..need_items], .cap = spec[1], .inline_bucket = spec[2], .inline_attached = true, .data = init_data };
                return &blk_ptr.col;
            }
        }
        const self = allocator.create(Collection) catch @panic("out of memory");
        const items = allocator.alloc(V, want_cap) catch @panic("out of memory");
        self.* = .{ .kind = kind, .id = id, .items = items[0..need_items], .cap = @intCast(want_cap), .inline_bucket = 0, .inline_attached = false, .data = init_data };
        return self;
    }

    fn release(self: *Collection) void {
        switch (self.inline_bucket) {
            1 => pushBlock(Collection, self, &buckets[0], 2048),
            2 => pushBlock(Block4, self, &buckets[1], 2048),
            3 => pushBlock(Block8, self, &buckets[2], 1024),
            4 => pushBlock(Block16, self, &buckets[3], 1024),
            else => allocator.destroy(self),
        }
    }

    fn cleanup() void {
        inline for (.{ Collection, Block4, Block8, Block16 }, 0..) |B, i| drainBlock(B, &buckets[i]);
    }

    fn cloneNoArc(self: *Collection) V {
        if (ShapeTable.cloneCoreNoArc(self)) |copy| return copy;
        if (NodeDispatch.readExtended(self)) |copy| return copy;
        const copy = Collection.create(self.kind, self.items.len, self.id);
        copy.class_id = self.class_id;
        copy.is_class = self.is_class;
        copy.is_error = self.is_error;
        copy.is_dom_exception = self.is_dom_exception;
        copy.is_frozen = self.is_frozen;
        copy.is_sealed = self.is_sealed;
        copy.is_extensible = self.is_extensible;
        copy.has_accessor = self.has_accessor;
        copy.has_proto = self.has_proto;
        copy.shape_id = self.shape_id;
        if (self.kind == .array) if (self.data.array_extra) |ex| {
            copy.data.array_extra = ex.clone();
        };
        if (self.props) |p| copy.props = p.read().collection;
        copy.owner_slots = self.owner_slots;
        for (self.items, 0..) |v, i| copy.items[i] = v.read();
        if (self.kind == .object and copy.items.len >= PropIndex.threshold_items) copy.data.prop_index = PropIndex.createFor(copy.items);
        return .{ .collection = copy };
    }

    fn dropPayload(self: *Collection) void {
        switch (self.kind) {
            .array => {
                if (self.data.array_extra) |ex| ex.deinit();
                for (self.items) |v| v.drop();
                self.freeItems();
            },
            .object => {
                if (self.data.prop_index) |pi| pi.deinit();
                for (self.items) |v| v.drop();
                self.freeItems();
            },
            .map, .set => if (self.data.table) |table| table.deinit(),
            .weak_map, .weak_set => if (comptime feat.weak) if (self.data.weak_table) |wt| wt.deinit(),
            .bigint => if (comptime feat.bigint) if (self.data.bigint) |bi| bi.deinit(),
            .symbol => if (comptime feat.symbol) if (self.data.symbol) |sy| sy.deinit(),
            .iterator => if (self.data.iter) |state| state.deinit(),
            .date => {},
            .regexp => if (comptime feat.regex) if (self.data.regex) |re| re.deinit(),
            .promise => if (comptime feat.async_rt) if (self.data.promise) |ps| ps.deinit(),
            .async_frame => if (comptime feat.async_rt) if (self.data.async_frame) |af| af.deinit(),
            .bytes => if (comptime feat.binary) if (self.data.bytes) |bv| bv.deinit(),
            .url => if (comptime feat.url) if (self.data.url) |u| u.deinit(),
            .search_params => if (comptime feat.url) if (self.data.search_params) |sp| sp.deinit(),
            .text_codec => if (comptime feat.binary) if (self.data.text_codec) |tc| tc.deinit(),
            .crypto_hash => if (comptime feat.crypto) if (self.data.crypto_hash) |h| h.deinit(),
            .proxy => if (comptime feat.proxy) if (self.data.proxy) |p| p.deinit(),
            .headers, .http_request, .http_response, .http_server, .http_incoming, .http_server_res, .http_client_req, .event_emitter, .web_event, .event_target, .abort_signal, .abort_controller, .array_buffer, .typed_array, .data_view, .blob, .string_decoder, .child_process, .child_stream, .node_stream, .net_server, .net_socket, .net_blocklist, .net_sockaddr, .dgram_socket, .readline, .web_stream, .form_data, .crypto_cipher, .console_obj, .crypto_key, .crypto_sign, .crypto_ecdh, .crypto_dh, .x509_cert, .diag_channel, .async_local, .web_socket, .message_channel, .message_port, .broadcast_channel, .tls_socket, .test_ctx, .test_mock, .fs_dir, .fs_handle, .mime_type, .mime_params => NodeDispatch.dropExtended(self),
        }
    }
};

const ArrayExtras = struct {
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

const PropIndex = struct {
    // Each slot stores `pair_index + 1` (where `items[pair_index * 2]` is key), or 0 for empty.
    slots: []u32,
    count: u32,

    const threshold_items: usize = 24; // Build hash index once object has >= 12 properties.

    inline fn hashKey(key: []const u8) u32 {
        var h: u32 = 2166136261;
        for (key) |b| {
            h ^= b;
            h *%= 16777619;
        }
        return h;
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
            if (items[i] == .str) self.insertNoGrow(items, items[i].str.bytes, @intCast(i >> 1));
        }
        return self;
    }
    fn deinit(self: *PropIndex) void {
        allocator.free(self.slots);
        allocator.destroy(self);
    }
    fn insertNoGrow(self: *PropIndex, items: []const V, key: []const u8, pair_idx: u32) void {
        const mask = self.slots.len - 1;
        var pos = @as(usize, hashKey(key)) & mask;
        while (true) {
            const sl = self.slots[pos];
            if (sl == 0) {
                self.slots[pos] = pair_idx + 1;
                self.count += 1;
                return;
            }
            const existing = items[@as(usize, sl - 1) * 2].str.bytes;
            if (existing.len == key.len and (existing.ptr == key.ptr or std.mem.eql(u8, existing, key))) return;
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
            const pair_idx = sl - 1;
            self.insertNoGrow(items, items[@as(usize, pair_idx) * 2].str.bytes, pair_idx);
        }
        allocator.free(old);
    }
    fn put(self: *PropIndex, items: []const V, key: []const u8, pair_idx: u32) void {
        if ((@as(usize, self.count) + 1) * 10 >= self.slots.len * 7) self.grow(items);
        self.insertNoGrow(items, key, pair_idx);
    }
    inline fn lookup(self: *const PropIndex, items: []V, key: []const u8) ?*V {
        const mask = self.slots.len - 1;
        var pos = @as(usize, hashKey(key)) & mask;
        while (true) {
            const sl = self.slots[pos];
            if (sl == 0) return null;
            const idx = @as(usize, sl - 1) * 2;
            const existing = items[idx].str.bytes;
            if (existing.len == key.len and (existing.ptr == key.ptr or std.mem.eql(u8, existing, key)))
                return &items[idx + 1];
            pos = (pos + 1) & mask;
        }
    }
    fn callGetter(receiver: V, g: *const V) V {
        if (g.* != .callable) return .undef;
        const guard = receiver.read();
        defer guard.drop();
        const gf = g.read();
        defer gf.drop();
        return gf.callable.callWithReceiver(receiver, &.{});
    }
    fn callSetter(receiver: V, s: *const V, value: V) void {
        if (s.* != .callable) {
            value.drop();
            return;
        }
        const guard = receiver.read();
        defer guard.drop();
        const sf = s.read();
        defer sf.drop();
        sf.callable.callWithReceiver(receiver, &.{value}).drop();
    }
};

const CycleDiag = struct {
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
            var i: usize = 0;
            while (i + 1 < obj.items.len) : (i += 2) {
                if (stepTo(obj.items[i + 1], target, seen)) |n| return .{ .edge = if (obj.items[i] == .str) obj.items[i].str.bytes else "[symbol]", .next = n, .is_fn = obj.items[i + 1] == .callable, .is_prop = true };
            }
        };
        if (cur.kind == .array) {
            for (cur.items, 0..) |val, idx| if (stepTo(val, target, seen)) |n| return .{ .edge = std.fmt.bufPrint(ibuf, "{d}", .{idx}) catch "[item]", .next = n, .is_fn = val == .callable, .is_prop = false };
            if (cur.data.array_extra) |ex| {
                if (ex.match_groups) |g| if (stepTo(g, target, seen)) |n| return .{ .edge = "groups", .next = n, .is_fn = false, .is_prop = true };
                if (ex.template_raw) |r| if (stepTo(r, target, seen)) |n| return .{ .edge = "raw", .next = n, .is_fn = false, .is_prop = true };
            }
        }
        if (cur.kind == .map or cur.kind == .set) for (cur.data.table.?.entries.items) |row| if (row.active) {
            for ([_]V{ row.key, row.value }) |v| if (stepTo(v, target, seen)) |n| return .{ .edge = "[entry]", .next = n, .is_fn = v == .callable, .is_prop = false };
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

const DefineIC = struct {
    const empty: u32 = std.math.maxInt(u32);
    from_shape: u32 = empty,
    to_shape: u32 = 0,
    slot_idx: u32 = 0,

    inline fn defineStr(comptime own: bool, base: V, comptime key: []const u8, value: V, ic: *DefineIC) void {
        if (base == .collection) {
            const c = base.collection;
            if (c.shape_id == ic.from_shape and !c.is_frozen and value != .callable) {
                if (ic.to_shape == ic.from_shape) {
                    if (value == .collection) CollectionOps.checkCycleNamed(c, key, value);
                    c.items[ic.slot_idx].replace(value);
                    return;
                }
                if (c.items.len == ic.slot_idx and c.cap >= ic.slot_idx + 2 and c.is_extensible) {
                    if (value == .collection) CollectionOps.checkCycleNamed(c, key, value);
                    const idx: usize = ic.slot_idx;
                    c.items = c.items.ptr[0 .. idx + 2];
                    c.items[idx] = str(key);
                    c.items[idx + 1] = value;
                    c.shape_id = ic.to_shape;
                    return;
                }
            }
        }
        @call(.never_inline, defineStrMiss, .{ own, base, key, value, ic });
    }
    fn defineStrMiss(comptime own: bool, base: V, key: []const u8, value: V, ic: *DefineIC) void {
        var can_cache = false;
        var prev_shape: u32 = 0;
        var prev_len: usize = 0;
        if (base == .collection and ic.from_shape == empty) {
            const c = base.collection;
            prev_shape = c.shape_id;
            prev_len = c.items.len;
            const cls_ok = own or (if (c.class_id) |cid| Class.canCacheSet(cid) else true);
            can_cache = c.kind == .object and prev_shape != 0 and !c.has_accessor and !c.has_proto and prev_len + 2 < PropIndex.threshold_items and cls_ok and !ShapeTable.isUnsafeSpecialKey(key) and !std.mem.eql(u8, key, "__proto__") and !std.mem.eql(u8, key, "constructor");
        }
        if (comptime own) LangOps.defineOwn(base, str(key), value) else CollectionOps.define(base, str(key), value);
        if (pending == null and can_cache) {
            const c = base.collection;
            if (c.items.len == prev_len + 2 and c.shape_id != 0 and c.data.prop_index == null) {
                ic.* = .{ .from_shape = prev_shape, .to_shape = c.shape_id, .slot_idx = @intCast(prev_len) };
            } else if (c.items.len == prev_len and c.shape_id == prev_shape and !c.is_frozen) {
                if (c.lookupIdx(key)) |vidx| ic.* = .{ .from_shape = prev_shape, .to_shape = prev_shape, .slot_idx = @intCast(vidx) };
            }
        }
    }
};
