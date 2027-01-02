// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const feat = _zls.feat;
const Class = _zls.Class;
const Collection = _zls.Collection;
const DefineIC = _zls.DefineIC;
const Objects = _zls.Objects;
const PropIC = _zls.PropIC;
const PropIndex = _zls.PropIndex;
const ProtoSlackIC = _zls.ProtoSlackIC;
const ShapeTableExtras = _zls.ShapeTableExtras;
const ShapeTableIcOps = _zls.ShapeTableIcOps;
const String = _zls.String;
const StubCache = _zls.StubCache;
const V = _zls.V;
const fail = _zls.fail;
const plus = _zls.plus;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var pending: ?V = null;
// @jex-zls:end
pub const ShapeTable = struct {
    const defineStrIC = DefineIC.defineStr;
    pub const dict_shape: u32 = 0;
    pub const empty_obj_shape: u32 = 1;
    const max_shapes: u32 = 32768;
    const max_dense_props: usize = 64;

    const Edge = struct { parent: u32 = 0, hash: u32 = 0, child: u32 = 0 };
    const Node = struct { parent: u32 = 0, key: V = .undef };
    const RawTrans = struct { child: u32, key: V };
    var next_shape: u32 = 2;
    var edges: []Edge = &.{};
    var nodes: []Node = &.{};
    var edge_count: u32 = 0;

    fn cleanup() void {
        if (edges.len > 0) allocator.free(edges);
        for (nodes) |n| if (!n.key.isUndef()) n.key.drop();
        if (nodes.len > 0) allocator.free(nodes);
        edges = &.{};
        nodes = &.{};
        edge_count = 0;
        next_shape = 2;
        StubCache.cleanup();
        ProtoSlackIC.cleanup();
    }

    pub fn allocRoot() u32 {
        if (next_shape >= max_shapes) return dict_shape;
        const id = next_shape;
        next_shape += 1;
        return id;
    }

    fn rootForClass(class_id: usize, is_class: bool) u32 {
        const cls = &Class.table[class_id];
        const slot = if (is_class) &cls.cls_shape else &cls.inst_shape;
        if (slot.* == 0) slot.* = allocRoot();
        return slot.*;
    }

    inline fn hashEdge(parent: u32, kh: u32) u32 {
        return (parent *% 2654435761) ^ kh;
    }

    fn growEdges() void {
        const new_cap: usize = if (edges.len == 0) 128 else edges.len * 2;
        const next = allocator.alloc(Edge, new_cap) catch @panic("out of memory");
        @memset(next, Edge{});
        const mask = new_cap - 1;
        for (edges) |e| {
            if (e.child == 0) continue;
            var pos: usize = @as(usize, e.hash) & mask;
            while (next[pos].child != 0) pos = (pos + 1) & mask;
            next[pos] = e;
        }
        if (edges.len > 0) allocator.free(edges);
        edges = next;
    }

    fn insertTransition(parent: u32, key: []const u8, h: u32) u32 {
        if (edges.len == 0 or (@as(usize, edge_count) + 1) * 10 >= edges.len * 7) growEdges();
        const child = next_shape;
        next_shape += 1;
        if (child >= nodes.len) {
            const grow_cap = if (nodes.len == 0) 64 else nodes.len * 2;
            const new_cap = @min(@as(usize, max_shapes), grow_cap);
            const next = allocator.alloc(Node, new_cap) catch @panic("out of memory");
            @memset(next, Node{});
            if (nodes.len > 0) {
                @memcpy(next[0..nodes.len], nodes);
                allocator.free(nodes);
            }
            nodes = next;
        }
        nodes[child] = .{ .parent = parent, .key = String.copy(key) };
        const mask = edges.len - 1;
        var pos: usize = @as(usize, h) & mask;
        while (edges[pos].child != 0) pos = (pos + 1) & mask;
        edges[pos] = .{ .parent = parent, .hash = h, .child = child };
        edge_count += 1;
        ProtoSlackIC.inheritShape(parent, child);
        return child;
    }

    pub inline fn isUnsafeSpecialKey(key: []const u8) bool {
        if (key.len == 0 or key[0] != 0) return false;
        if (key.len >= 3 and (key[1] == 'g' or key[1] == 's') and key[2] == ':') return true;
        if (key.len >= 4 and key[1] == 's' and (key[2] == 'g' or key[2] == 's') and key[3] == ':') {
            return true;
        }
        return std.mem.eql(u8, key, "\x00proto") or std.mem.eql(u8, key, "\x00ee");
    }

    fn fillPredChain(target: u32, out: []u32) usize {
        if (target <= empty_obj_shape or target >= nodes.len or out.len == 0) return 0;
        var tmp: [max_dense_props]u32 = undefined;
        const limit = @min(out.len, max_dense_props);
        var n: usize = 0;
        var cur = target;
        while (cur > empty_obj_shape and cur < nodes.len) : (cur = nodes[cur].parent) {
            if (n >= limit) return 0;
            tmp[n] = cur;
            n += 1;
        }
        if (cur != empty_obj_shape) return 0;
        for (0..n) |i| out[i] = tmp[n - 1 - i];
        return n;
    }

    inline fn matchPredBytes(pred_child: u32, parent: u32, raw_key: []const u8) bool {
        if (pred_child >= nodes.len) return false;
        const n = nodes[pred_child];
        if (n.parent != parent or n.key.isUndef()) return false;
        const kb = n.key.asStr().bytes;
        return kb.len == raw_key.len and (kb.ptr == raw_key.ptr or std.mem.eql(u8, kb, raw_key));
    }

    inline fn matchPred(pred_child: u32, parent: u32, raw_key: []const u8) ?V {
        if (comptime !use_arc) return null;
        if (pred_child >= nodes.len) return null;
        const n = nodes[pred_child];
        if (n.parent != parent or n.key.isUndef()) return null;
        const kb = n.key.asStr().bytes;
        if (kb.len == raw_key.len and (kb.ptr == raw_key.ptr or std.mem.eql(u8, kb, raw_key))) {
            return n.key.read();
        }
        return null;
    }

    pub fn transition(parent: u32, key: []const u8) u32 {
        if (parent == dict_shape or key.len == 0 or key.len > 65535 or isUnsafeSpecialKey(key)) {
            return dict_shape;
        }
        const h = hashEdge(parent, PropIndex.hashKey(key));
        if (edges.len > 0) {
            const mask = edges.len - 1;
            var pos: usize = @as(usize, h) & mask;
            while (edges[pos].child != 0) : (pos = (pos + 1) & mask) {
                const e = edges[pos];
                if (e.hash == h and e.parent == parent and
                    std.mem.eql(u8, nodes[e.child].key.asStr().bytes, key)) return e.child;
            }
        }
        if (next_shape >= max_shapes) return dict_shape;
        return insertTransition(parent, key, h);
    }

    fn fillKeys(shape_id: u32, out: []V) usize {
        var cur = shape_id;
        var i = out.len;
        while (cur > empty_obj_shape and cur < nodes.len) : (cur = nodes[cur].parent) {
            const n = nodes[cur];
            if (n.key.isUndef()) break;
            if (i == 0) return 0;
            i -= 1;
            out[i] = n.key;
        }
        return if (i == 0) out.len else 0;
    }

    fn findKeySlot(shape_id: u32, key: []const u8, len: usize) ?usize {
        var cur = shape_id;
        var i = len;
        while (cur > empty_obj_shape and cur < nodes.len) : (cur = nodes[cur].parent) {
            const n = nodes[cur];
            if (n.key.isUndef() or i == 0) break;
            i -= 1;
            const kb = n.key.asStr().bytes;
            if (kb.len == key.len and (kb.ptr == key.ptr or std.mem.eql(u8, kb, key))) return i;
        }
        return null;
    }

    fn transitionRaw(parent: u32, key: []const u8, comptime static_in: bool) RawTrans {
        const child = transition(parent, key);
        const kv = blk: {
            if (use_arc and child != dict_shape and child < nodes.len) break :blk nodes[child].key.read();
            if (static_in) break :blk str(key);
            break :blk String.copy(key);
        };
        return .{ .child = child, .key = kv };
    }

    pub fn makeShapedObj(comptime N: usize, comptime keys: [N][]const u8, vals: [N]V, cache: *u32) V {
        const S = struct {
            const arr: [N][]const u8 = keys;
        };
        return makeShapedObjShared(cache, &S.arr, &vals);
    }

    fn makeShapedObjShared(cache: *u32, keys: []const []const u8, vals: []const V) V {
        const n = keys.len;
        if (Collection.use_dense_vals and n <= max_dense_props) {
            var has_call = false;
            for (vals) |v| {
                if (v.isCall()) {
                    has_call = true;
                    break;
                }
            }
            if (!has_call) {
                var cached = cache.*;
                if (cached == 0) {
                    var has_dup = false;
                    for (0..n) |i| {
                        for (i + 1..n) |j| {
                            if (std.mem.eql(u8, keys[i], keys[j])) {
                                has_dup = true;
                                break;
                            }
                        }
                        if (has_dup) break;
                    }
                    if (!has_dup) {
                        var sid: u32 = empty_obj_shape;
                        for (keys) |k| {
                            sid = transition(sid, k);
                        }
                        if (sid != dict_shape) {
                            cached = sid;
                        } else {
                            cached = std.math.maxInt(u32);
                        }
                    } else {
                        cached = std.math.maxInt(u32);
                    }
                    cache.* = cached;
                }
                if (cached != std.math.maxInt(u32)) {
                    Collection.next_id += 1;
                    const c = Collection.createWithCap(.object, n, n, Collection.next_id);
                    c.shape_id = cached;
                    c.setDense(true);
                    if (n > 0) @memcpy(c.items, vals);
                    return V.makeCol(c);
                }
            }
        }
        Collection.next_id += 1;
        const c = Collection.createWithCap(.object, 0, n, Collection.next_id);
        c.shape_id = empty_obj_shape;
        const obj = V.makeCol(c);
        for (keys, 0..) |k, i| Collection.define(obj, str(k), vals[i]);
        return obj;
    }

    fn makeObjCached(items: []const V, cache: *u32) V {
        const cached = cache.*;
        if (cached != 0 and cached != std.math.maxInt(u32)) {
            Collection.next_id += 1;
            if (Collection.use_dense_vals) {
                const n = items.len >> 1;
                const self = Collection.create(.object, n, Collection.next_id);
                for (0..n) |k| {
                    items[k << 1].drop();
                    self.items[k] = items[(k << 1) + 1];
                }
                self.shape_id = cached;
                self.setDense(true);
                return V.makeCol(self);
            }
            const self = Collection.create(.object, items.len, Collection.next_id);
            @memcpy(self.items, items);
            self.shape_id = cached;
            return V.makeCol(self);
        }
        const v = Collection.make(false, items);
        if (cached == 0) {
            const c = v.asCol();
            const ok = c.shape_id != 0 and !c.has_accessor and !c.has_proto and
                items.len < PropIndex.threshold_items;
            cache.* = if (ok) c.shape_id else std.math.maxInt(u32);
        }
        return v;
    }

    fn initObject(self: *Collection) void {
        const items = self.items;
        if (items.len == 0) {
            self.shape_id = empty_obj_shape;
            if (Collection.use_dense_vals) self.setDense(true);
            return;
        }
        var shape: u32 = empty_obj_shape;
        var i: usize = 0;
        while (i < items.len) : (i += 2) {
            if (items[i].isStr()) {
                const kb = items[i].asStr().bytes;
                self.noteSpecialKey(kb);
                if (shape != dict_shape) {
                    if (items.len < PropIndex.threshold_items) {
                        var j: usize = 0;
                        while (j < i) : (j += 2) {
                            const prev = items[j].asStr().bytes;
                            if (prev.len == kb.len and (prev.ptr == kb.ptr or std.mem.eql(u8, prev, kb))) {
                                shape = dict_shape;
                                break;
                            }
                        }
                    }
                    if (shape != dict_shape) shape = transition(shape, kb);
                }
            } else {
                shape = dict_shape;
            }
        }
        if (items.len >= PropIndex.threshold_items) {
            const pi = PropIndex.createFor(items);
            self.data.prop_index = pi;
            if (pi.count != (items.len >> 1)) shape = dict_shape;
        }
        self.shape_id = shape;
        const can_dense = Collection.use_dense_vals and shape != dict_shape and
            !self.has_accessor and !self.has_proto and items.len <= max_dense_props * 2;
        if (can_dense) {
            const n = items.len >> 1;
            for (0..n) |k| {
                items[k << 1].drop();
                self.items[k] = items[(k << 1) + 1];
            }
            self.items = self.items.ptr[0..n];
            self.setDense(true);
        }
    }

    const cleanupArrayExtras = ShapeTableExtras.cleanupArrayExtras;
    const acquireArrayExtras = ShapeTableExtras.acquireArrayExtras;
    const releaseArrayExtras = ShapeTableExtras.releaseArrayExtras;

    inline fn denseWritableSlot(obj: V, ic: *PropIC) ?struct { c: *Collection, slot: u32 } {
        if (!obj.isCol()) return null;
        const c = obj.asCol();
        const sh = c.shape_id;
        const dense_bad = Collection.use_dense_vals and !c.isDense();
        if (c.kind != .object or sh == 0 or sh == dict_shape or c.is_frozen or dense_bad) return null;
        if (ic.pos_epoch != StubCache.curEpoch()) return null;
        const idx = ic.lookupIdx(sh) orelse return null;
        const si = ic.slots[idx];
        if (si == PropIC.absent_slot or (ic.can_set_mask & (@as(u8, 1) << @intCast(idx))) == 0) return null;
        return .{ .c = c, .slot = si };
    }

    pub fn appendPropInPlace(obj: V, key: []const u8, rhs: V, ic: *PropIC) void {
        if (denseWritableSlot(obj, ic)) |hit| {
            const old = hit.c.items[hit.slot];
            if (old.isStr()) {
                hit.c.items[hit.slot] = .undef;
                hit.c.items[hit.slot] = plus(old, rhs);
                return;
            }
        }
        const cur = Collection.getStrBorrowedIC(obj, key, ic);
        if (pending != null) {
            rhs.drop();
            return;
        }
        const res = plus(cur, rhs);
        if (pending == null) Collection.setStrBorrowedIC(obj, key, res, ic);
    }

    pub fn appendTruthPropInPlace(obj: V, key: []const u8, rhs: V, ic: *PropIC) void {
        if (denseWritableSlot(obj, ic)) |hit| {
            const old = hit.c.items[hit.slot];
            if (!old.truth()) {
                hit.c.items[hit.slot] = rhs;
                old.drop();
                return;
            }
            if (old.isStr()) {
                hit.c.items[hit.slot] = .undef;
                hit.c.items[hit.slot] = plus(old, rhs);
                return;
            }
        }
        const cur = Collection.getStrBorrowedIC(obj, key, ic);
        if (pending != null) {
            rhs.drop();
            return;
        }
        const res = if (cur.truth()) plus(cur, rhs) else blk: {
            cur.drop();
            break :blk rhs;
        };
        if (pending == null) Collection.setStrBorrowedIC(obj, key, res, ic);
    }

    pub const getStrBorrowedIC = ShapeTableIcOps.getStrBorrowedIC;
    pub const propTruthIC = ShapeTableIcOps.propTruthIC;
    const recordWriteTrans = ShapeTableIcOps.recordWriteTrans;
    pub const setStrBorrowedIC = ShapeTableIcOps.setStrBorrowedIC;
    const arrayIdx = ShapeTableIcOps.arrayIdx;
    const setArrayFast = ShapeTableIcOps.setArrayFast;
    const getNumBorrowed = ShapeTableIcOps.getNumBorrowed;
    const setNumBorrowed = ShapeTableIcOps.setNumBorrowed;
    const getNumSlow = ShapeTableIcOps.getNumSlow;
    const setNumSlow = ShapeTableIcOps.setNumSlow;
    const callMethodSlot = ShapeTableIcOps.callMethodSlot;
    const ResolvedMeth = ShapeTableIcOps.ResolvedMeth;
    const resolveMethodIC = ShapeTableIcOps.resolveMethodIC;
    const populateMethodIC = ShapeTableIcOps.populateMethodIC;
    const methodIC = ShapeTableIcOps.methodIC;
    pub const methodBorrowedIC = ShapeTableIcOps.methodBorrowedIC;
    const getSymbolProp = ShapeTableIcOps.getSymbolProp;

    const fallbackOrRecordAbsent = ShapeTableIcOps.fallbackOrRecordAbsent;
    const fallbackProperty = ShapeTableIcOps.fallbackProperty;
    const defineArrayProp = ShapeTableIcOps.defineArrayProp;

    inline fn negEpoch() u32 {
        const pe = StubCache.curEpoch();
        const op: u32 = blk: {
            if (Objects.proto_sentinels[0]) |p| {
                if (p.shape_id == dict_shape) return 0;
                break :blk p.shape_id;
            }
            break :blk 1;
        };
        return (pe ^ (op *% 2654435761)) | 1;
    }

    fn isSpecialProtoKey(name: []const u8) bool {
        const inherited = [_][]const u8{
            "toString",             "valueOf",        "constructor",    "__proto__", "isPrototypeOf",
            "propertyIsEnumerable", "toLocaleString", "hasOwnProperty",
        };
        for (inherited) |s| if (std.mem.eql(u8, name, s)) return true;
        return false;
    }

    fn makePtrId(comptime kind: Collection.Kind, comptime field: []const u8, ptr: anytype, id: u64) V {
        const self = Collection.create(kind, 0, id);
        self.data = @unionInit(Collection.Payload, field, ptr);
        return V.makeCol(self);
    }

    fn cloneCoreNoArc(self: *Collection) ?V {
        return switch (self.kind) {
            .iterator => fail("iterator variable requires ARC"),
            .promise, .async_frame => fail("Promise and async require ARC"),
            .crypto_hash => fail("stateful crypto Hash/Hmac requires ARC"),
            .proxy => fail("Proxy requires ARC"),
            .url => if (comptime feat.url)
                makePtrId(.url, "url", self.data.url.?.clone(), self.id)
            else
                unreachable,
            .search_params => if (comptime feat.url)
                makePtrId(.search_params, "search_params", self.data.search_params.?.clone(), self.id)
            else
                unreachable,
            .text_codec => if (comptime feat.binary)
                makePtrId(.text_codec, "text_codec", self.data.text_codec.?.clone(), self.id)
            else
                unreachable,
            .bytes => if (comptime feat.binary)
                makePtrId(.bytes, "bytes", self.data.bytes.?.cloneCopy(), self.id)
            else
                unreachable,
            .date => makePtrId(.date, "time_ms", self.data.time_ms, self.id),
            .regexp => if (comptime feat.regex)
                makePtrId(.regexp, "regex", self.data.regex.?.clone(), self.id)
            else
                unreachable,
            .map => makePtrId(.map, "table", self.data.table.?.clone(), self.id),
            .set => makePtrId(.set, "table", self.data.table.?.clone(), self.id),
            .bigint => if (comptime feat.bigint)
                makePtrId(.bigint, "bigint", self.data.bigint.?.clone(), self.id)
            else
                unreachable,
            .symbol => if (comptime feat.symbol)
                makePtrId(.symbol, "symbol", self.data.symbol.?.clone(), self.id)
            else
                unreachable,
            else => null,
        };
    }
};
