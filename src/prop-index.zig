// O(1) open-addressing property hash index for large JS objects (> 12 props),
// ArrayExtras, Collection kinds/payloads, and bump-first CollectionPool slabs.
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
    fn SlabClass(comptime tail_len: usize, comptime max_mag: usize) type {
        return struct {
            const Self = @This();
            const Node = if (tail_len == 0) struct { col: Collection, slab: *Slab, slot_idx: u8 } else struct { col: Collection, tail: [tail_len]V, slab: *Slab, slot_idx: u8 };
            const Slab = struct { free_mask: u64 = ~@as(u64, 0), bump: u8 = 0, partial_next: ?*Slab = null, all_next: ?*Slab = null, slots: [64]Node = undefined };
            head: ?*Collection = null,
            count: usize = 0,
            bump_slab: ?*Slab = null,
            partial: ?*Slab = null,
            all_slabs: ?*Slab = null,

            inline fn initSlot(s: *Slab, idx: u6) *Node {
                const node = &s.slots[idx];
                node.slab = s;
                node.slot_idx = idx;
                return node;
            }
            inline fn activateBump(self: *Self, s: *Slab) *Node {
                s.bump = 1;
                s.free_mask = ~@as(u64, 1);
                self.bump_slab = s;
                return initSlot(s, 0);
            }
            inline fn unlinkPartial(self: *Self, s: *Slab) void {
                self.partial = s.partial_next;
                s.partial_next = null;
            }
            inline fn pop(self: *Self) *Node {
                if (self.head) |c| {
                    self.head = c.props;
                    self.count -= 1;
                    return @fieldParentPtr("col", c);
                }
                if (self.bump_slab) |s| {
                    const idx: u6 = @intCast(s.bump);
                    s.bump += 1;
                    s.free_mask &= ~(@as(u64, 1) << idx);
                    if (s.bump == 64) {
                        self.bump_slab = null;
                        if (s.free_mask != 0) {
                            s.partial_next = self.partial;
                            self.partial = s;
                        }
                    }
                    return initSlot(s, idx);
                }
                return @call(.never_inline, popSlow, .{self});
            }
            fn popSlow(self: *Self) *Node {
                if (self.partial) |s| {
                    if (s.bump == 0) {
                        self.unlinkPartial(s);
                        return self.activateBump(s);
                    }
                    const bit: u6 = @intCast(@ctz(s.free_mask));
                    s.free_mask &= s.free_mask - 1;
                    if (s.free_mask == 0) self.unlinkPartial(s);
                    return initSlot(s, bit);
                }
                const s = allocator.create(Slab) catch @panic("out of memory");
                s.* = .{ .all_next = self.all_slabs };
                self.all_slabs = s;
                return self.activateBump(s);
            }
            inline fn push(self: *Self, col: *Collection) void {
                const node: *Node = @fieldParentPtr("col", col);
                const s = node.slab;
                if (s == self.bump_slab and node.slot_idx + 1 == s.bump) {
                    s.bump -= 1;
                    s.free_mask |= @as(u64, 1) << @intCast(node.slot_idx);
                    return;
                }
                if (self.count < max_mag) {
                    col.props = self.head;
                    self.head = col;
                    self.count += 1;
                    return;
                }
                const was_full = s.free_mask == 0;
                s.free_mask |= @as(u64, 1) << @intCast(node.slot_idx);
                if (s.free_mask == ~@as(u64, 0)) s.bump = 0;
                if (was_full and s != self.bump_slab) {
                    s.partial_next = self.partial;
                    self.partial = s;
                }
            }
            fn drain(self: *Self) void {
                var cur = self.all_slabs;
                while (cur) |s| {
                    const next = s.all_next;
                    allocator.destroy(s);
                    cur = next;
                }
                self.* = .{};
            }
        };
    }

    var pool0: SlabClass(0, 64) = .{};
    var pool4: SlabClass(4, 64) = .{};
    var pool8: SlabClass(8, 64) = .{};
    var pool16: SlabClass(16, 64) = .{};
    inline fn initPayload(kind: CollectionKind) CollectionPayload {
        return if (kind == .object) .{ .prop_index = null } else if (kind == .array) .{ .array_extra = null } else if (kind == .date) .{ .time_ms = std.math.nan(f64) } else .{ .none = {} };
    }
    fn allocCap(kind: CollectionKind, len: usize, min_cap: usize, id: u64) *Collection {
        const is_seq = kind == .array or kind == .object;
        const need_items: usize = if (is_seq) len else 0;
        const want_cap: usize = if (is_seq) @max(len, min_cap) else 0;
        const init_data = initPayload(kind);
        if (want_cap == 0) {
            const node = pool0.pop();
            node.col = .{ .kind = kind, .id = id, .items = &.{}, .cap = 0, .inline_bucket = 1, .inline_attached = false, .data = init_data };
            return &node.col;
        }
        inline for (.{ .{ &pool4, 4, 2 }, .{ &pool8, 8, 3 }, .{ &pool16, 16, 4 } }) |spec| {
            if (want_cap <= spec[1]) {
                const node = spec[0].pop();
                node.col = .{ .kind = kind, .id = id, .items = node.tail[0..need_items], .cap = spec[1], .inline_bucket = spec[2], .inline_attached = true, .data = init_data };
                return &node.col;
            }
        }
        const self = allocator.create(Collection) catch @panic("out of memory");
        const items = allocator.alloc(V, want_cap) catch @panic("out of memory");
        self.* = .{ .kind = kind, .id = id, .items = items[0..need_items], .cap = @intCast(want_cap), .inline_bucket = 0, .inline_attached = false, .data = init_data };
        return self;
    }
    fn release(self: *Collection) void {
        switch (self.inline_bucket) {
            1 => pool0.push(self),
            2 => pool4.push(self),
            3 => pool8.push(self),
            4 => pool16.push(self),
            else => allocator.destroy(self),
        }
    }
    fn cleanup() void {
        inline for (.{ &pool0, &pool4, &pool8, &pool16 }) |p| p.drain();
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
                const existing = items[@as(usize, (sl & idx_mask) - 1) * 2].str.bytes;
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
        const h = hashKey(key);
        const tag = hashTag(h);
        var pos = @as(usize, h) & mask;
        while (true) {
            const sl = self.slots[pos];
            if (sl == 0) return null;
            if ((sl & tag_mask) == tag) {
                const idx = @as(usize, (sl & idx_mask) - 1) * 2;
                const existing = items[idx].str.bytes;
                if (existing.len == key.len and (existing.ptr == key.ptr or std.mem.eql(u8, existing, key)))
                    return &items[idx + 1];
            }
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
    from_shape2: u32 = empty,
    to_shape2: u32 = 0,
    slot_idx2: u32 = 0,
    const Mega = struct { from: u32 = empty, to: u32 = 0, slot: u32 = 0, own: bool = false, key: []const u8 = &.{} };
    var mega: [256]Mega = @splat(.{});
    inline fn megaIdx(s: u32, key: []const u8) usize {
        return ((s *% 2654435761) ^ PropIndex.hashKey(key)) & 255;
    }
    inline fn checkFast(c: *Collection, comptime key: []const u8, value: V) void {
        if (value == .collection and !(use_arc and c.refs == 1 and !c.has_weak and value.collection.id != c.id)) CollectionOps.checkCycleNamed(c, key, value);
    }
    inline fn tryApply(c: *Collection, from_s: u32, to_s: u32, slot_i: u32, comptime key: []const u8, value: V) bool {
        if (to_s == from_s) {
            checkFast(c, key, value);
            c.items[slot_i].replace(value);
            return true;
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
        if (base == .collection) {
            const c = base.collection;
            if (!c.is_frozen and value != .callable) {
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
        if (base == .collection) {
            const c = base.collection;
            prev_shape = c.shape_id;
            prev_len = c.items.len;
            const cls_ok = own or (if (c.class_id) |cid| Class.canCacheSet(cid) else true);
            can_cache = c.kind == .object and prev_shape != 0 and prev_shape != ic.from_shape and prev_shape != ic.from_shape2 and !c.has_accessor and !c.has_proto and prev_len + 2 < PropIndex.threshold_items and cls_ok and !ShapeTable.isUnsafeSpecialKey(key) and !std.mem.eql(u8, key, "__proto__") and !std.mem.eql(u8, key, "constructor");
        }
        if (comptime own) LangOps.defineOwn(base, str(key), value) else CollectionOps.define(base, str(key), value);
        if (pending == null and can_cache) {
            const c = base.collection;
            const hit: ?[2]u32 = if (c.items.len == prev_len + 2 and c.shape_id != 0 and c.data.prop_index == null)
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
