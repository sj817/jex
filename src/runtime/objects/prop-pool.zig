// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const feat = _zls.feat;
const Collection = _zls.Collection;
const CollectionKind = _zls.CollectionKind;
const CollectionPayload = _zls.CollectionPayload;
const CycleGc = _zls.CycleGc;
const NodeDispatch = _zls.NodeDispatch;
const PropIndex = _zls.PropIndex;
const ShapeTable = _zls.ShapeTable;
const V = _zls.V;
var allocator: std.mem.Allocator = undefined;
// @jex-zls:end
pub const CollectionPool = struct {
    fn SlabClass(comptime tail_len: usize, comptime max_mag: usize) type {
        return struct {
            const Self = @This();
            const Node = if (tail_len == 0)
                struct { col: Collection, slab: *Slab, slot_idx: u8 }
            else
                struct { col: Collection, tail: [tail_len]V, slab: *Slab, slot_idx: u8 };
            const Slab = struct {
                free_mask: u64 = ~@as(u64, 0),
                bump: u8 = 0,
                partial_next: ?*Slab = null,
                all_next: ?*Slab = null,
                slots: [64]Node = undefined,
            };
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

    var pool0: SlabClass(0, 4096) = .{};
    var pool4: SlabClass(4, 4096) = .{};
    var pool8: SlabClass(8, 4096) = .{};
    var pool16: SlabClass(16, 4096) = .{};
    var pool32: SlabClass(32, 1024) = .{};
    var pool64: SlabClass(64, 512) = .{};

    inline fn initPayload(kind: CollectionKind) CollectionPayload {
        if (kind == .object) return .{ .prop_index = null };
        if (kind == .array) return .{ .array_extra = null };
        if (kind == .date) return .{ .time_ms = std.math.nan(f64) };
        return .{ .none = {} };
    }

    fn allocCap(kind: CollectionKind, len: usize, min_cap: usize, id: u64) *Collection {
        const is_seq = kind == .array or kind == .object;
        const need_items: usize = if (is_seq) len else 0;
        const want_cap: usize = if (is_seq) @max(len, min_cap) else 0;
        const init_data = initPayload(kind);
        if (want_cap == 0) {
            const node = pool0.pop();
            node.col = .{
                .kind = kind,
                .id = id,
                .items = &.{},
                .cap = 0,
                .inline_bucket = 1,
                .inline_attached = false,
                .data = init_data,
            };
            return &node.col;
        }
        const seq_data: CollectionPayload = if (kind == .object)
            .{ .prop_index = null }
        else
            .{ .array_extra = null };
        const pool_specs = .{
            .{ &pool4, 4, 2 },
            .{ &pool8, 8, 3 },
            .{ &pool16, 16, 4 },
            .{ &pool32, 32, 5 },
            .{ &pool64, 64, 6 },
        };
        inline for (pool_specs) |spec| {
            if (want_cap <= spec[1]) {
                const node = spec[0].pop();
                node.col = .{
                    .kind = kind,
                    .id = id,
                    .items = node.tail[0..need_items],
                    .cap = spec[1],
                    .inline_bucket = spec[2],
                    .inline_attached = true,
                    .data = seq_data,
                };
                return &node.col;
            }
        }

        const self = allocator.create(Collection) catch @panic("out of memory");
        const items = allocator.alloc(V, want_cap) catch @panic("out of memory");
        self.* = .{
            .kind = kind,
            .id = id,
            .items = items[0..need_items],
            .cap = @intCast(want_cap),
            .inline_bucket = 0,
            .inline_attached = false,
            .data = init_data,
        };
        return self;
    }

    pub fn allocCtorDense(cap: u8, proto_flag: bool) *Collection {
        const id = Collection.next_id + 1;
        Collection.next_id = id;
        const pool_specs = .{
            .{ &pool8, 8, 3 },
            .{ &pool16, 16, 4 },
            .{ &pool32, 32, 5 },
            .{ &pool64, 64, 6 },
        };
        inline for (pool_specs) |spec| {
            if (cap <= spec[1]) {
                const node = spec[0].pop();
                node.col = .{
                    .kind = .object,
                    .id = id,
                    .items = node.tail[0..0],
                    .cap = spec[1],
                    .inline_bucket = spec[2],
                    .inline_attached = true,
                    .has_proto = proto_flag,
                    .data = .{ .prop_index = null },
                };
                node.col.setDense(true);
                return &node.col;
            }
        }
        const want_cap: usize = cap;
        const self = allocator.create(Collection) catch @panic("out of memory");
        const items = allocator.alloc(V, want_cap) catch @panic("out of memory");
        self.* = .{
            .kind = .object,
            .id = id,
            .items = items[0..0],
            .cap = @intCast(want_cap),
            .inline_bucket = 0,
            .inline_attached = false,
            .has_proto = proto_flag,
            .data = .{ .prop_index = null },
        };
        self.setDense(true);
        return self;
    }

    pub const bucket_mask: u8 = 0x07;

    // Fast path for pure inline pool4..pool64 objects & arrays whose refs hit 0.
    // Skips dropZero dispatch, Weak/FnOwner/ArrayExtras checks, and dead field resets
    // since allocCap overwrites the entire Collection header on the next pop().
    pub inline fn fastDropInline(self: *Collection) bool {
        const b = self.inline_bucket & bucket_mask;
        if (b == 1) {
            if (self.cap != 0 or self.items.len != 0 or self.props != null or self.has_weak) return false;
            const k = self.kind;
            if (k == .object) {
                if (self.data.prop_index != null) return false;
            } else if (k == .array) {
                if (self.data.array_extra != null) return false;
            } else return false;

            CycleGc.clearMeta(self);
            pool0.push(self);
            return true;
        }

        if (b < 2 or b > 6 or !self.inline_attached or self.props != null or self.has_weak) {
            return false;
        }
        const k = self.kind;
        if (k == .object) {
            if (self.data.prop_index != null) return false;
        } else if (k == .array) {
            if (self.data.array_extra != null) return false;
        } else return false;

        CycleGc.clearMeta(self);
        for (self.items) |v| {
            const tag = v.tag16();
            if (tag >= V.TAG_SLICE_STR and tag <= V.TAG_CALL) v.drop();
        }
        switch (b) {
            2 => pool4.push(self),
            3 => pool8.push(self),
            4 => pool16.push(self),
            5 => pool32.push(self),
            else => pool64.push(self),
        }
        return true;
    }

    fn release(self: *Collection) void {
        switch (self.inline_bucket & bucket_mask) {
            1 => pool0.push(self),
            2 => pool4.push(self),
            3 => pool8.push(self),
            4 => pool16.push(self),
            5 => pool32.push(self),
            6 => pool64.push(self),
            else => allocator.destroy(self),
        }
    }

    fn cleanup() void {
        inline for (.{ &pool0, &pool4, &pool8, &pool16, &pool32, &pool64 }) |p| p.drain();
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
        copy.setDense(self.isDense());
        if (self.kind == .array) {
            if (self.data.array_extra) |ex| {
                copy.data.array_extra = ex.clone();
            }
        }

        if (self.props) |p| copy.props = p.read().asCol();
        copy.owner_slots = self.owner_slots;
        for (self.items, 0..) |v, i| copy.items[i] = v.read();
        if (self.kind == .object and !self.isDense() and copy.items.len >= PropIndex.threshold_items) {
            copy.data.prop_index = PropIndex.createFor(copy.items);
        }

        return V.makeCol(copy);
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
            .weak_map, .weak_set => {
                if (comptime feat.weak) {
                    if (self.data.weak_table) |wt| {
                        wt.deinit();
                    }
                }
            },
            .bigint => {
                if (comptime feat.bigint) {
                    if (self.data.bigint) |bi| {
                        bi.deinit();
                    }
                }
            },
            .symbol => {
                if (comptime feat.symbol) {
                    if (self.data.symbol) |sy| {
                        sy.deinit();
                    }
                }
            },
            .iterator => if (self.data.iter) |state| state.deinit(),
            .date => {},
            .regexp => {
                if (comptime feat.regex) {
                    if (self.data.regex) |re| {
                        re.deinit();
                    }
                }
            },
            .promise => {
                if (comptime feat.async_rt) {
                    if (self.data.promise) |ps| {
                        ps.deinit();
                    }
                }
            },
            .async_frame => {
                if (comptime feat.async_rt) {
                    if (self.data.async_frame) |af| {
                        af.deinit();
                    }
                }
            },
            .bytes => {
                if (comptime feat.binary) {
                    if (self.data.bytes) |bv| {
                        bv.deinit();
                    }
                }
            },
            .url => {
                if (comptime feat.url) {
                    if (self.data.url) |u| {
                        u.deinit();
                    }
                }
            },
            .search_params => {
                if (comptime feat.url) {
                    if (self.data.search_params) |sp| {
                        sp.deinit();
                    }
                }
            },
            .text_codec => {
                if (comptime feat.binary) {
                    if (self.data.text_codec) |tc| {
                        tc.deinit();
                    }
                }
            },
            .crypto_hash => {
                if (comptime feat.crypto) {
                    if (self.data.crypto_hash) |h| {
                        h.deinit();
                    }
                }
            },
            .proxy => {
                if (comptime feat.proxy) {
                    if (self.data.proxy) |p| {
                        p.deinit();
                    }
                }
            },
            .headers,
            .http_request,
            .http_response,
            .http_server,
            .http_incoming,
            .http_server_res,
            .http_client_req,
            .event_emitter,
            .web_event,
            .event_target,
            .abort_signal,
            .abort_controller,
            .array_buffer,
            .typed_array,
            .data_view,
            .blob,
            .string_decoder,
            .child_process,
            .child_stream,
            .node_stream,
            .net_server,
            .net_socket,
            .net_blocklist,
            .net_sockaddr,
            .dgram_socket,
            .readline,
            .web_stream,
            .form_data,
            .crypto_cipher,
            .console_obj,
            .crypto_key,
            .crypto_sign,
            .crypto_ecdh,
            .crypto_dh,
            .x509_cert,
            .diag_channel,
            .async_local,
            .web_socket,
            .message_channel,
            .message_port,
            .broadcast_channel,
            .tls_socket,
            .test_ctx,
            .test_mock,
            .fs_dir,
            .fs_handle,
            .mime_type,
            .mime_params,
            => NodeDispatch.dropExtended(self),
        }
    }
};
