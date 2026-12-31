// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const feat = _zls.feat;
const BigIntTypedArray = _zls.BigIntTypedArray;
const BufferBuiltin = _zls.BufferBuiltin;
const Builtins = _zls.Builtins;
const Callable = _zls.Callable;
const CallableProps = _zls.CallableProps;
const Class = _zls.Class;
const Collection = _zls.Collection;
const CollectionOps = _zls.CollectionOps;
const DefineIC = _zls.DefineIC;
const Flow = _zls.Flow;
const Frame = _zls.Frame;
const GeneratorOps = _zls.GeneratorOps;
const MethodIC = _zls.MethodIC;
const NumberBuiltin = _zls.NumberBuiltin;
const ObjectExtra = _zls.ObjectExtra;
const Objects = _zls.Objects;
const PropIC = _zls.PropIC;
const PropIndex = _zls.PropIndex;
const String = _zls.String;
const StubCache = _zls.StubCache;
const SymbolRuntime = _zls.SymbolRuntime;
const V = _zls.V;
const ascii_chars = _zls.ascii_chars;
const fail = _zls.fail;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
// @jex-zls:end
pub const ShapeTable = struct {
    const defineStrIC = DefineIC.defineStr;
    const dict_shape: u32 = 0;
    const empty_obj_shape: u32 = 1;
    const max_shapes: u32 = 4096;
    const max_dense_props: usize = 16;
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
    }
    fn allocRoot() u32 {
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
            const next = allocator.alloc(Node, @min(@as(usize, max_shapes), if (nodes.len == 0) 64 else nodes.len * 2)) catch @panic("out of memory");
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
        return child;
    }
    inline fn isUnsafeSpecialKey(key: []const u8) bool {
        if (key.len == 0 or key[0] != 0) return false;
        if (key.len >= 3 and (key[1] == 'g' or key[1] == 's') and key[2] == ':') return true;
        if (key.len >= 4 and key[1] == 's' and (key[2] == 'g' or key[2] == 's') and key[3] == ':') return true;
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
        return if (kb.len == raw_key.len and (kb.ptr == raw_key.ptr or std.mem.eql(u8, kb, raw_key))) n.key.read() else null;
    }
    fn transition(parent: u32, key: []const u8) u32 {
        if (parent == dict_shape or key.len == 0 or key.len > 65535 or isUnsafeSpecialKey(key)) return dict_shape;
        const h = hashEdge(parent, PropIndex.hashKey(key));
        if (edges.len > 0) {
            const mask = edges.len - 1;
            var pos: usize = @as(usize, h) & mask;
            while (edges[pos].child != 0) : (pos = (pos + 1) & mask) {
                const e = edges[pos];
                if (e.hash == h and e.parent == parent and std.mem.eql(u8, nodes[e.child].key.asStr().bytes, key)) return e.child;
            }
        }
        return if (next_shape >= max_shapes) dict_shape else insertTransition(parent, key, h);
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
        return .{ .child = child, .key = if (use_arc and child != dict_shape and child < nodes.len) nodes[child].key.read() else if (static_in) str(key) else String.copy(key) };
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
            cache.* = if (c.shape_id != 0 and !c.has_accessor and !c.has_proto and items.len < PropIndex.threshold_items) c.shape_id else std.math.maxInt(u32);
        }
        return v;
    }
    fn initObject(self: *Collection) void {
        const items = self.items;
        if (items.len == 0) {
            self.shape_id = empty_obj_shape;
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
        if (Collection.use_dense_vals and shape != dict_shape and !self.has_accessor and !self.has_proto and items.len <= max_dense_props * 2) {
            const n = items.len >> 1;
            for (0..n) |k| {
                items[k << 1].drop();
                self.items[k] = items[(k << 1) + 1];
            }
            self.items = self.items.ptr[0..n];
            self.setDense(true);
        }
    }
    inline fn getStrBorrowedIC(base: V, key: []const u8, ic: *PropIC) V {
        if (base.isCol()) {
            const c = base.asCol();
            if (c.shape_id != dict_shape and (!Collection.use_dense_vals or c.isDense())) {
                if (ic.lookupOrStub(c.shape_id, key, false, negEpoch())) |slot_idx| {
                    if (slot_idx == PropIC.absent_slot) return .undef;
                    const slot = &c.items[slot_idx];
                    if (slot.isCall()) if (slot.asCall().env) |env| if (env.owner_slots != 0)
                        return @call(.never_inline, CallableProps.rehydrateOwner, .{ slot.*, base });
                    return slot.read();
                }
            } else if (c.kind == .array and std.mem.eql(u8, key, "length")) {
                return Builtins.size(c.items.len);
            } else if (c.kind == .object and (key.len == 0 or key[0] != 0)) {
                if (c.data.prop_index) |pi| if (pi.lookup(c.items, key)) |slot| {
                    if (slot.isCall()) if (slot.asCall().env) |env| if (env.owner_slots != 0)
                        return @call(.never_inline, CallableProps.rehydrateOwner, .{ slot.*, base });
                    return slot.read();
                };
            }
            if (comptime feat.regex) if (c.kind == .regexp and std.mem.eql(u8, key, "lastIndex")) return num(c.data.regex.?.last_index);
        } else if (base.isStr()) {
            if (std.mem.eql(u8, key, "length")) {
                if (String.isAscii(base.asStr())) return Builtins.size(base.asStr().bytes.len);
            } else if (comptime !feat.obj_extra) {
                if (key.len == 0 or key[0] < '0' or key[0] > '9') return .undef;
            }
        }
        return @call(.never_inline, CollectionOps.getStrSlow, .{ base, key, ic });
    }
    inline fn setStrBorrowedIC(base: V, key: []const u8, value: V, ic: *PropIC) void {
        if (base.isCol()) {
            const c = base.asCol();
            if (c.shape_id != dict_shape and (!Collection.use_dense_vals or c.isDense()) and !c.is_frozen) if (ic.lookupOrStub(c.shape_id, key, true, 0)) |slot_idx| {
                if (!value.isCol() and !value.isCall()) {
                    c.items[slot_idx].replace(value);
                    return;
                }
                if (comptime use_arc) if (value.isCol() and c.refs == 1 and !c.has_weak and value.asCol().id != c.id) {
                    c.items[slot_idx].replace(value);
                    return;
                };
            };
            if (comptime feat.regex) if (c.kind == .regexp and std.mem.eql(u8, key, "lastIndex") and value.isNum()) {
                c.data.regex.?.last_index = value.asNum();
                return;
            };
        }
        @call(.never_inline, CollectionOps.setStrSlow, .{ base, key, value, ic });
    }
    inline fn arrayIdx(idx_f: f64, len: usize) ?usize {
        if (idx_f >= 0.0 and idx_f < @as(f64, @floatFromInt(len))) {
            const idx: usize = @intFromFloat(idx_f);
            if (@as(f64, @floatFromInt(idx)) == idx_f) return idx;
        }
        return null;
    }
    inline fn setArrayFast(c: *Collection, idx: usize, value: V) bool {
        if (!value.isCol() and !value.isCall()) {
            c.items[idx].replace(value);
            return true;
        }
        if (comptime use_arc) if (value.isCol() and c.refs == 1 and !c.has_weak and value.asCol().id != c.id) {
            c.items[idx].replace(value);
            return true;
        };
        if (value.isCol() and value.asCol().kind == .object and c.items.len == 1) return false;
        CollectionOps.checkCycleIdx(c, idx, value);
        c.items[idx].replace(value);
        return true;
    }
    inline fn getNumBorrowed(base: V, idx_f: f64) V {
        if (base.isCol()) {
            const c = base.asCol();
            if (c.kind == .array) {
                if (arrayIdx(idx_f, c.items.len)) |idx| return c.items[idx].read();
                if (idx_f >= 0.0 and idx_f < 4294967295.0 and @trunc(idx_f) == idx_f and c.props == null) return .undef;
            }
        } else if (base.isStr() and idx_f >= 0.0 and idx_f < 4294967295.0 and @trunc(idx_f) == idx_f and String.isAscii(base.asStr())) {
            const bytes = base.asStr().bytes;
            const idx: usize = @intFromFloat(idx_f);
            return if (idx < bytes.len) str(ascii_chars[bytes[idx]..][0..1]) else .undef;
        }
        return @call(.never_inline, getNumSlow, .{ base, idx_f });
    }
    inline fn setNumBorrowed(base: V, idx_f: f64, value: V) void {
        if (base.isCol()) {
            const c = base.asCol();
            if (c.kind == .array and !c.is_frozen) if (arrayIdx(idx_f, c.items.len)) |idx| {
                if (setArrayFast(c, idx, value)) return;
            };
        }
        @call(.never_inline, setNumSlow, .{ base, idx_f, value });
    }
    fn getNumSlow(base: V, idx_f: f64) V {
        if (base.isStr()) {
            const bytes = base.asStr().bytes;
            if (idx_f >= 0.0 and @trunc(idx_f) == idx_f and idx_f < @as(f64, @floatFromInt(bytes.len))) {
                const idx: usize = @intFromFloat(idx_f);
                if (String.isAscii(base.asStr())) return str(ascii_chars[bytes[idx]..][0..1]);
                const s = Builtins.units(bytes);
                defer allocator.free(s);
                return if (idx < s.len) Builtins.fromUnits(s[idx..][0..1]) else .undef;
            }
            return .undef;
        }
        if (comptime feat.binary) if (base.isCol()) {
            const c = base.asCol();
            if (c.kind == .bytes) {
                const s = c.data.bytes.?.slice();
                return if (arrayIdx(idx_f, s.len)) |idx| num(@floatFromInt(s[idx])) else .undef;
            }
            if (c.kind == .typed_array) {
                const ta = c.data.typed_array.?;
                if (arrayIdx(idx_f, ta.len)) |idx| return if (ta.byteSlice().len == 0) .undef else if (BigIntTypedArray.isBigIntKind(ta.elem_kind)) BigIntTypedArray.readElemV(ta, idx) else num(ta.getElem(idx));
                if (c.props == null) return .undef;
            }
        };
        return CollectionOps.getBorrowed(base, num(idx_f));
    }
    fn setNumSlow(base: V, idx_f: f64, value: V) void {
        if (base.isCol()) {
            const c = base.asCol();
            if (c.kind == .array and !c.is_frozen and c.is_extensible and idx_f >= 0.0 and @trunc(idx_f) == idx_f and idx_f < 1_048_576.0) {
                const idx: usize = @intFromFloat(idx_f);
                if (idx >= c.items.len) {
                    CollectionOps.checkCycleIdx(c, idx, value);
                    const old_len = c.items.len;
                    c.resizeItems(idx + 1);
                    if (idx > old_len) @memset(c.items[old_len..idx], .undef);
                    c.items[idx] = value;
                    return;
                }
            }
            if (comptime feat.binary) {
                if (c.kind == .bytes) {
                    defer value.drop();
                    const s = c.data.bytes.?.slice();
                    if (arrayIdx(idx_f, s.len)) |idx| s[idx] = BufferBuiltin.toByte(value);
                    return;
                }
                if (c.kind == .typed_array) {
                    defer value.drop();
                    const ta = c.data.typed_array.?;
                    if (arrayIdx(idx_f, ta.len)) |idx| if (BigIntTypedArray.isBigIntKind(ta.elem_kind)) {
                        _ = BigIntTypedArray.writeElemV(ta, idx, value);
                    } else ta.setElem(idx, value);
                    return;
                }
            }
        }
        CollectionOps.define(base, num(idx_f), value);
    }
    inline fn callMethodSlot(c: *Collection, base: V, args: []const V, slot_idx: u32, code: ?*const fn (Frame) V) V {
        if (slot_idx == std.math.maxInt(u32)) {
            defer base.drop();
            return code.?(.{ .receiver = base, .args = args });
        }
        return CallableProps.invokeSlot(&c.items[slot_idx], base, args);
    }
    const ResolvedMeth = struct { slot: u32, code: ?*const fn (Frame) V };
    inline fn resolveMethodIC(c: *Collection, name: []const u8, base: V, args: []const V, ic: *MethodIC) ?V {
        const ep = StubCache.curEpoch();
        if (ic.lookup(c.shape_id, ep)) |idx| return callMethodSlot(c, base, args, ic.slots[idx], ic.codes[idx]);
        if (StubCache.getMeth(c.shape_id, name, ep)) |e| {
            ic.record(c.shape_id, e.slot, e.code, ep);
            return callMethodSlot(c, base, args, e.slot, e.code);
        }
        return null;
    }
    fn populateMethodIC(c: *Collection, name: []const u8, ic: *MethodIC) ?ResolvedMeth {
        if (c.shape_id == dict_shape or (Collection.use_dense_vals and !c.isDense() and c.items.len != 0)) return null;
        const ep = StubCache.curEpoch();
        if (c.lookup(name)) |slot| {
            const idx = c.slotIndex(slot);
            if (idx < std.math.maxInt(u32)) {
                const slot_i: u32 = @intCast(idx);
                ic.record(c.shape_id, slot_i, null, ep);
                StubCache.putMeth(c.shape_id, name, ep, slot_i, null);
                return .{ .slot = slot_i, .code = null };
            }
            return null;
        }
        if (c.class_id) |cid| {
            if (!Class.hasDynProps(cid)) {
                if (Class.findMethod(cid, c.is_class, name)) |m| {
                    ic.record(c.shape_id, std.math.maxInt(u32), m.code, ep);
                    StubCache.putMeth(c.shape_id, name, ep, std.math.maxInt(u32), m.code);
                    return .{ .slot = std.math.maxInt(u32), .code = m.code };
                }
            }
        }
        return null;
    }
    fn methodIC(comptime name: []const u8, base: V, args: []const V, ic: *MethodIC) V {
        if (base.isCol()) {
            const c = base.asCol();
            if (c.shape_id != dict_shape and (!Collection.use_dense_vals or c.isDense() or c.items.len == 0) and (c.kind == .object or c.props != null or c.class_id != null)) {
                if (resolveMethodIC(c, name, base, args, ic)) |res| return res;
                if (@call(.never_inline, populateMethodIC, .{ c, name, ic })) |r| {
                    return callMethodSlot(c, base, args, r.slot, r.code);
                }
            }
        }
        return Builtins.method(name, base, args);
    }
    fn getSymbolProp(base: V, sid: u64) V {
        if (comptime !feat.symbol) unreachable;
        if (base.isCol() and base.asCol().kind == .object) {
            if (base.asCol().lookupSymbol(sid)) |slot| return slot.read();
            if (base.asCol().class_id != null) {
                if (Class.lookupSymbol(base.asCol(), sid, base)) |sv| return sv;
            }
            if (CallableProps.lookupProtoSymbol(base.asCol(), sid)) |slot| return slot.read();
        } else if (base.isCol()) if (base.asCol().props) |p| {
            if (p.lookupSymbol(sid)) |slot| return slot.read();
            if (CallableProps.lookupProtoSymbol(p, sid)) |slot| return slot.read();
        };
        if (comptime feat.async_rt) if (base.isCol() and base.asCol().kind == .async_frame) {
            const gm = base.asCol().data.async_frame.?.gen_mode;
            if ((gm == .sync_gen and sid == SymbolRuntime.ITERATOR_ID) or (gm == .async_gen and sid == SymbolRuntime.ASYNC_ITERATOR_ID)) {
                return Callable.make(GeneratorOps.selfIterThunk, 0, 0, &.{base.read()});
            }
        };
        return .undef;
    }
    inline fn negEpoch() u32 {
        const pe = StubCache.curEpoch();
        const op: u32 = if (Objects.proto_sentinels[0]) |p| (if (p.shape_id == dict_shape) return 0 else p.shape_id) else 1;
        return (pe ^ (op *% 2654435761)) | 1;
    }
    fn isSpecialProtoKey(name: []const u8) bool {
        const inherited = [_][]const u8{ "toString", "valueOf", "constructor", "__proto__", "isPrototypeOf", "propertyIsEnumerable", "toLocaleString", "hasOwnProperty" };
        for (inherited) |s| if (std.mem.eql(u8, name, s)) return true;
        return false;
    }
    fn fallbackOrRecordAbsent(self: *Collection, name: []const u8, ic: *PropIC) V {
        const res = fallbackProperty(self, name);
        if (res.isUndef() and self.kind == .object and self.shape_id != dict_shape and (!Collection.use_dense_vals or self.isDense()) and !self.has_proto and !self.has_accessor and !isSpecialProtoKey(name)) {
            if (self.class_id == null or !Class.hasDynProps(self.class_id.?)) {
                const nep = negEpoch();
                if (nep != 0) ic.recordAbsent(self.shape_id, name, nep);
            }
        }
        return res;
    }
    fn fallbackProperty(self: *Collection, name: []const u8) V {
        if (self.kind == .object and self.has_proto) {
            if (self.lookup("\x00proto")) |ps| if (ps.isNil()) return .undef;
        }
        if (comptime feat.obj_extra) {
            if (std.mem.eql(u8, name, "__proto__")) return ObjectExtra.getPrototypeOf(&.{V.makeCol(self).read()});
            if (self.kind == .array) {
                const ap = Objects.protoSentinel(1, &.{});
                defer ap.drop();
                if (ap.asCol().lookup(name)) |sl| return sl.read();
            }
            if (std.mem.eql(u8, name, "toString") or std.mem.eql(u8, name, "hasOwnProperty") or std.mem.eql(u8, name, "valueOf") or std.mem.eql(u8, name, "propertyIsEnumerable") or std.mem.eql(u8, name, "constructor")) {
                const own_p = ObjectExtra.getPrototypeOf(&.{V.makeCol(self).read()});
                defer own_p.drop();
                if (own_p.isCol()) if (own_p.asCol().lookup(name)) |sl| return sl.read();
                const proto = Objects.protoSentinel(0, &.{});
                defer proto.drop();
                if (proto.asCol().lookup(name)) |sl| return sl.read();
            }
        }
        const inherited = [_][]const u8{ "toString", "valueOf", "constructor", "__proto__", "isPrototypeOf", "propertyIsEnumerable", "toLocaleString", "hasOwnProperty" };
        for (inherited) |s| if (std.mem.eql(u8, name, s)) return .undef;
        if (self.kind == .map or self.kind == .set or self.kind == .iterator) {
            for ([_][]const u8{ "set", "get", "has", "delete", "clear", "add", "keys", "values", "entries", "forEach", "next" }) |s| if (std.mem.eql(u8, name, s)) fail("collection methods require direct calls");
            return .undef;
        }
        if (self.kind == .date) {
            const dm = [_][]const u8{
                "getTime",     "setTime",        "toISOString", "toUTCString",   "toDateString",    "toTimeString",       "toJSON",          "getTimezoneOffset",
                "getFullYear", "getUTCFullYear", "getMonth",    "getUTCMonth",   "getDate",         "getUTCDate",         "getDay",          "getUTCDay",
                "getHours",    "getUTCHours",    "getMinutes",  "getUTCMinutes", "getSeconds",      "getUTCSeconds",      "getMilliseconds", "getUTCMilliseconds",
                "setFullYear", "setUTCFullYear", "setMonth",    "setUTCMonth",   "setDate",         "setUTCDate",         "setHours",        "setUTCHours",
                "setMinutes",  "setUTCMinutes",  "setSeconds",  "setUTCSeconds", "setMilliseconds", "setUTCMilliseconds",
            };
            for (dm) |s| if (std.mem.eql(u8, name, s)) fail("date methods require direct calls");
            return .undef;
        }
        return .undef;
    }
    fn defineArrayProp(self: *Collection, prop_name: []const u8, stored: V) void {
        if (std.mem.eql(u8, prop_name, "length")) {
            defer stored.drop();
            const n = NumberBuiltin.toNumber(stored);
            if (!std.math.isFinite(n) or n < 0 or n > 4294967295.0 or @trunc(n) != n) {
                _ = Flow.throwError("RangeError", "Invalid array length");
                return;
            }
            const new_len: usize = @intFromFloat(n);
            const old_len = self.items.len;
            if (new_len < old_len) for (self.items[new_len..]) |it| it.drop();
            if (new_len != old_len) self.resizeItems(new_len);
            if (new_len > old_len) @memset(self.items[old_len..], .undef);
            return;
        }
        if (Objects.arrayIndex(prop_name)) |idx| {
            if (idx >= 1_048_576) {
                stored.drop();
                fail("write requires an existing property or array index");
            }
            if (!self.is_extensible) return CollectionOps.dropTypeErr(stored, "Cannot add property, object is not extensible");
            const old_len = self.items.len;
            self.resizeItems(@as(usize, idx) + 1);
            if (idx > old_len) @memset(self.items[old_len..idx], .undef);
            self.items[idx] = stored;
            return;
        }
        if (!self.is_extensible) return CollectionOps.dropTypeErr(stored, "Cannot add property, object is not extensible");
        const props = CallableProps.ensureExpando(self);
        if (props.lookup(prop_name)) |dest| dest.replace(stored) else props.appendPair(str(prop_name), stored);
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
            .url => if (comptime feat.url) makePtrId(.url, "url", self.data.url.?.clone(), self.id) else unreachable,
            .search_params => if (comptime feat.url) makePtrId(.search_params, "search_params", self.data.search_params.?.clone(), self.id) else unreachable,
            .text_codec => if (comptime feat.binary) makePtrId(.text_codec, "text_codec", self.data.text_codec.?.clone(), self.id) else unreachable,
            .bytes => if (comptime feat.binary) makePtrId(.bytes, "bytes", self.data.bytes.?.cloneCopy(), self.id) else unreachable,
            .date => makePtrId(.date, "time_ms", self.data.time_ms, self.id),
            .regexp => if (comptime feat.regex) makePtrId(.regexp, "regex", self.data.regex.?.clone(), self.id) else unreachable,
            .map => makePtrId(.map, "table", self.data.table.?.clone(), self.id),
            .set => makePtrId(.set, "table", self.data.table.?.clone(), self.id),
            .bigint => if (comptime feat.bigint) makePtrId(.bigint, "bigint", self.data.bigint.?.clone(), self.id) else unreachable,
            .symbol => if (comptime feat.symbol) makePtrId(.symbol, "symbol", self.data.symbol.?.clone(), self.id) else unreachable,
            else => null,
        };
    }
};
