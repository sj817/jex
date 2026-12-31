const StubCache = struct {
    const empty: u32 = std.math.maxInt(u32);
    const Entry = struct { shape: u32 = empty, epoch: u32 = 0, slot: u32 = 0, key: []const u8 = &.{}, code: ?*const fn (Frame) V = null };
    var prop_p: [1024]Entry = @splat(.{});
    var prop_s: [256]Entry = @splat(.{});
    var meth_p: [1024]Entry = @splat(.{});
    var meth_s: [256]Entry = @splat(.{});
    inline fn curEpoch() u32 {
        return if (comptime @hasDecl(Class, "proto_epoch")) Class.proto_epoch else 1;
    }
    inline fn hash(shape: u32, key: []const u8) usize {
        return (shape *% 2654435761) ^ PropIndex.hashKey(key);
    }
    inline fn match(e: Entry, shape: u32, ep: u32, key: []const u8) bool {
        return e.shape == shape and e.epoch == ep and e.key.len == key.len and (e.key.ptr == key.ptr or std.mem.eql(u8, e.key, key));
    }
    inline fn getProp(shape: u32, key: []const u8, ep: u32) ?u32 {
        const h = hash(shape, key);
        const e1 = prop_p[h & 1023];
        if (match(e1, shape, ep, key)) return e1.slot;
        const e2 = prop_s[(h >> 10) & 255];
        return if (match(e2, shape, ep, key)) e2.slot else null;
    }
    fn putProp(shape: u32, key: []const u8, ep: u32, slot: u32) void {
        if (shape == 0 or shape == empty) return;
        const h = hash(shape, key);
        const p = &prop_p[h & 1023];
        if (p.shape != empty and !match(p.*, shape, ep, key)) prop_s[(hash(p.shape, p.key) >> 10) & 255] = p.*;
        p.* = .{ .shape = shape, .epoch = ep, .slot = slot, .key = key, .code = null };
    }
    inline fn getMeth(shape: u32, key: []const u8, ep: u32) ?Entry {
        const h = hash(shape, key);
        const e1 = meth_p[h & 1023];
        if (match(e1, shape, ep, key)) return e1;
        const e2 = meth_s[(h >> 10) & 255];
        return if (match(e2, shape, ep, key)) e2 else null;
    }
    fn putMeth(shape: u32, key: []const u8, ep: u32, slot: u32, code: ?*const fn (Frame) V) void {
        if (shape == 0 or shape == empty) return;
        const h = hash(shape, key);
        const p = &meth_p[h & 1023];
        if (p.shape != empty and !match(p.*, shape, ep, key)) meth_s[(hash(p.shape, p.key) >> 10) & 255] = p.*;
        p.* = .{ .shape = shape, .epoch = ep, .slot = slot, .key = key, .code = code };
    }
    fn cleanup() void {
        @memset(&prop_p, Entry{});
        @memset(&prop_s, Entry{});
        @memset(&meth_p, Entry{});
        @memset(&meth_s, Entry{});
    }
};
const PropIC = struct {
    const empty: u32 = std.math.maxInt(u32);
    shapes: [4]u32 = @splat(empty),
    slots: [4]u32 = @splat(0),
    next: u8 = 0,
    inline fn lookup(self: *const PropIC, shape: u32) ?u32 {
        if (self.shapes[0] == shape) return self.slots[0];
        if (self.shapes[1] == shape) return self.slots[1];
        if (self.shapes[2] == shape) return self.slots[2];
        if (self.shapes[3] == shape) return self.slots[3];
        return null;
    }
    fn recordKey(self: *PropIC, shape: u32, slot: u32, key: []const u8) void {
        self.record(shape, slot);
        StubCache.putProp(shape, key, StubCache.curEpoch(), slot);
    }
    fn record(self: *PropIC, shape: u32, slot: u32) void {
        if (shape == 0 or shape == empty) return;
        inline for (0..4) |i| if (self.shapes[i] == empty or self.shapes[i] == shape) {
            self.shapes[i] = shape;
            self.slots[i] = slot;
            return;
        };
        const v: usize = self.next & 3;
        self.next +%= 1;
        self.shapes[v] = shape;
        self.slots[v] = slot;
    }
};
const MethodIC = struct {
    const empty: u32 = std.math.maxInt(u32);
    shapes: [4]u32 = @splat(empty),
    slots: [4]u32 = @splat(0),
    codes: [4]?*const fn (Frame) V = @splat(null),
    epoch: u32 = 0,
    next: u8 = 0,
    inline fn lookup(self: *const MethodIC, shape: u32, ep: u32) ?usize {
        if (self.epoch != ep) return null;
        if (self.shapes[0] == shape) return 0;
        if (self.shapes[1] == shape) return 1;
        if (self.shapes[2] == shape) return 2;
        if (self.shapes[3] == shape) return 3;
        return null;
    }
    fn record(self: *MethodIC, shape: u32, slot_idx: u32, code: ?*const fn (Frame) V, ep: u32) void {
        if (shape == 0 or shape == empty) return;
        if (self.epoch != ep) {
            self.shapes = @splat(empty);
            self.epoch = ep;
        }
        inline for (0..4) |i| if (self.shapes[i] == empty or self.shapes[i] == shape) {
            self.shapes[i] = shape;
            self.slots[i] = slot_idx;
            self.codes[i] = code;
            return;
        };
        const v: usize = self.next & 3;
        self.next +%= 1;
        self.shapes[v] = shape;
        self.slots[v] = slot_idx;
        self.codes[v] = code;
    }
};
const ShapeTable = struct {
    const defineStrIC = DefineIC.defineStr;
    const dict_shape: u32 = 0;
    const empty_obj_shape: u32 = 1;
    const max_shapes: u32 = 4096;
    const max_key_bytes: usize = 1 << 24;
    const Edge = struct { parent: u32 = 0, hash: u32 = 0, child: u32 = 0, key_off: u32 = 0, key_len: u32 = 0 };
    var next_shape: u32 = 2;
    var edges: []Edge = &.{};
    var edge_count: u32 = 0;
    var key_buf: std.ArrayList(u8) = .empty;
    fn cleanup() void {
        if (edges.len > 0) allocator.free(edges);
        edges = &.{};
        edge_count = 0;
        key_buf.deinit(allocator);
        key_buf = .empty;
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
        if (is_class) {
            if (cls.cls_shape == 0) cls.cls_shape = allocRoot();
            return cls.cls_shape;
        }
        if (cls.inst_shape == 0) cls.inst_shape = allocRoot();
        return cls.inst_shape;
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
        if (key_buf.items.len + key.len > max_key_bytes) return dict_shape;
        if (edges.len == 0 or (@as(usize, edge_count) + 1) * 10 >= edges.len * 7) growEdges();
        const off: u32 = @intCast(key_buf.items.len);
        key_buf.appendSlice(allocator, key) catch @panic("out of memory");
        const child = next_shape;
        next_shape += 1;
        const mask = edges.len - 1;
        var pos: usize = @as(usize, h) & mask;
        while (edges[pos].child != 0) pos = (pos + 1) & mask;
        edges[pos] = .{ .parent = parent, .hash = h, .child = child, .key_off = off, .key_len = @intCast(key.len) };
        edge_count += 1;
        return child;
    }
    inline fn isUnsafeSpecialKey(key: []const u8) bool {
        if (key.len == 0 or key[0] != 0) return false;
        if (key.len >= 3 and (key[1] == 'g' or key[1] == 's') and key[2] == ':') return true;
        if (key.len >= 4 and key[1] == 's' and (key[2] == 'g' or key[2] == 's') and key[3] == ':') return true;
        return std.mem.eql(u8, key, "\x00proto") or std.mem.eql(u8, key, "\x00ee");
    }
    fn transition(parent: u32, key: []const u8) u32 {
        if (parent == dict_shape or key.len == 0 or key.len > 65535 or isUnsafeSpecialKey(key)) return dict_shape;
        const h = hashEdge(parent, PropIndex.hashKey(key));
        if (edges.len > 0) {
            const mask = edges.len - 1;
            var pos: usize = @as(usize, h) & mask;
            while (true) {
                const e = edges[pos];
                if (e.child == 0) break;
                if (e.hash == h and e.parent == parent and e.key_len == key.len) {
                    const stored = key_buf.items[e.key_off .. e.key_off + e.key_len];
                    if (std.mem.eql(u8, stored, key)) return e.child;
                }
                pos = (pos + 1) & mask;
            }
        }
        if (next_shape >= max_shapes) return dict_shape;
        return insertTransition(parent, key, h);
    }
    fn makeObjCached(items: []const V, cache: *u32) V {
        const cached = cache.*;
        if (cached != 0 and cached != std.math.maxInt(u32)) {
            Collection.next_id += 1;
            const self = Collection.create(.object, items.len, Collection.next_id);
            @memcpy(self.items, items);
            self.shape_id = cached;
            return .{ .collection = self };
        }
        const v = Collection.make(false, items);
        if (cached == 0) {
            const c = v.collection;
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
            if (items[i] == .str) {
                const kb = items[i].str.bytes;
                self.noteSpecialKey(kb);
                if (shape != dict_shape) {
                    if (items.len < PropIndex.threshold_items) {
                        var j: usize = 0;
                        while (j < i) : (j += 2) {
                            const prev = items[j].str.bytes;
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
    }
    inline fn getStrBorrowedIC(base: V, key: []const u8, ic: *PropIC) V {
        if (base == .collection) {
            const c = base.collection;
            if (c.shape_id != dict_shape) {
                if (ic.lookup(c.shape_id) orelse StubCache.getProp(c.shape_id, key, StubCache.curEpoch())) |slot_idx| {
                    const slot = &c.items[slot_idx];
                    if (slot.* != .callable or slot.callable.env == null or slot.callable.env.?.owner_slots == 0)
                        return slot.read();
                }
            } else if (c.kind == .array and std.mem.eql(u8, key, "length")) return Builtins.size(c.items.len);
            if (comptime feat.regex) if (c.kind == .regexp and std.mem.eql(u8, key, "lastIndex")) return num(c.data.regex.?.last_index);
        } else if (base == .str and std.mem.eql(u8, key, "length")) {
            if (String.isAscii(base.str)) return Builtins.size(base.str.bytes.len);
        }
        return @call(.never_inline, CollectionOps.getStrSlow, .{ base, key, ic });
    }
    inline fn setStrBorrowedIC(base: V, key: []const u8, value: V, ic: *PropIC) void {
        if (base == .collection) {
            const c = base.collection;
            if (c.shape_id != dict_shape and !c.is_frozen) if (ic.lookup(c.shape_id) orelse StubCache.getProp(c.shape_id, key, StubCache.curEpoch())) |slot_idx| {
                if (value != .collection and value != .callable) {
                    c.items[slot_idx].replace(value);
                    return;
                }
                if (comptime use_arc) if (value == .collection and c.refs == 1 and !c.has_weak and value.collection.id != c.id) {
                    c.items[slot_idx].replace(value);
                    return;
                };
            };
            if (comptime feat.regex) if (c.kind == .regexp and std.mem.eql(u8, key, "lastIndex") and value == .num) {
                c.data.regex.?.last_index = value.num;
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
        if (value != .collection and value != .callable) {
            c.items[idx].replace(value);
            return true;
        }
        if (comptime use_arc) if (value == .collection and c.refs == 1 and !c.has_weak and value.collection.id != c.id) {
            c.items[idx].replace(value);
            return true;
        };
        if (value == .collection and value.collection.kind == .object and c.items.len == 1) return false;
        CollectionOps.checkCycleIdx(c, idx, value);
        c.items[idx].replace(value);
        return true;
    }
    inline fn getNumBorrowed(base: V, idx_f: f64) V {
        if (base == .collection) {
            const c = base.collection;
            if (c.kind == .array) {
                if (arrayIdx(idx_f, c.items.len)) |idx| return c.items[idx].read();
                if (idx_f >= 0.0 and idx_f < 4294967295.0 and @trunc(idx_f) == idx_f and c.props == null) return .undef;
            }
        }
        return @call(.never_inline, getNumSlow, .{ base, idx_f });
    }
    inline fn setNumBorrowed(base: V, idx_f: f64, value: V) void {
        if (base == .collection) {
            const c = base.collection;
            if (c.kind == .array and !c.is_frozen) if (arrayIdx(idx_f, c.items.len)) |idx| {
                if (setArrayFast(c, idx, value)) return;
            };
        }
        @call(.never_inline, setNumSlow, .{ base, idx_f, value });
    }
    fn getNumSlow(base: V, idx_f: f64) V {
        if (base == .str) {
            const bytes = base.str.bytes;
            if (idx_f >= 0.0 and @trunc(idx_f) == idx_f and idx_f < @as(f64, @floatFromInt(bytes.len))) {
                const idx: usize = @intFromFloat(idx_f);
                if (String.isAscii(base.str)) return str(ascii_chars[bytes[idx]..][0..1]);
                const s = Builtins.units(bytes);
                defer allocator.free(s);
                return if (idx < s.len) Builtins.fromUnits(s[idx..][0..1]) else .undef;
            }
            return .undef;
        }
        if (comptime feat.binary) if (base == .collection) {
            const c = base.collection;
            if (c.kind == .bytes) {
                const s = c.data.bytes.?.slice();
                if (idx_f >= 0.0 and @trunc(idx_f) == idx_f and idx_f < @as(f64, @floatFromInt(s.len))) {
                    return num(@floatFromInt(s[@intFromFloat(idx_f)]));
                }
                return .undef;
            }
            if (c.kind == .typed_array) {
                const ta = c.data.typed_array.?;
                if (idx_f >= 0.0 and @trunc(idx_f) == idx_f and idx_f < @as(f64, @floatFromInt(ta.len))) {
                    if (ta.byteSlice().len == 0) return .undef;
                    const idx: usize = @intFromFloat(idx_f);
                    return if (BigIntTypedArray.isBigIntKind(ta.elem_kind)) BigIntTypedArray.readElemV(ta, idx) else num(ta.getElem(idx));
                }
                if (c.props == null) return .undef;
            }
        };
        return CollectionOps.getBorrowed(base, num(idx_f));
    }
    fn setNumSlow(base: V, idx_f: f64, value: V) void {
        if (base == .collection) {
            const c = base.collection;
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
                    if (idx_f >= 0.0 and @trunc(idx_f) == idx_f and idx_f < 4294967295.0) {
                        const s = c.data.bytes.?.slice();
                        const idx: usize = @intFromFloat(idx_f);
                        if (idx < s.len) s[idx] = BufferBuiltin.toByte(value);
                    }
                    return;
                }
                if (c.kind == .typed_array) {
                    defer value.drop();
                    if (idx_f >= 0.0 and @trunc(idx_f) == idx_f and idx_f < 4294967295.0) {
                        const ta = c.data.typed_array.?;
                        const idx: usize = @intFromFloat(idx_f);
                        if (idx < ta.len) {
                            if (BigIntTypedArray.isBigIntKind(ta.elem_kind)) {
                                _ = BigIntTypedArray.writeElemV(ta, idx, value);
                            } else ta.setElem(idx, value);
                        }
                    }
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
    inline fn resolveMethodIC(c: *Collection, name: []const u8, base: V, args: []const V, ic: *const MethodIC) ?V {
        const ep = StubCache.curEpoch();
        if (ic.lookup(c.shape_id, ep)) |idx| return callMethodSlot(c, base, args, ic.slots[idx], ic.codes[idx]);
        if (StubCache.getMeth(c.shape_id, name, ep)) |e| return callMethodSlot(c, base, args, e.slot, e.code);
        return null;
    }
    fn populateMethodIC(c: *Collection, name: []const u8, ic: *MethodIC) bool {
        if (c.shape_id == dict_shape) return false;
        const ep = StubCache.curEpoch();
        if (c.lookup(name)) |slot| {
            const idx = c.slotIndex(slot);
            if (idx < std.math.maxInt(u32)) {
                ic.record(c.shape_id, @intCast(idx), null, ep);
                StubCache.putMeth(c.shape_id, name, ep, @intCast(idx), null);
                return true;
            }
            return false;
        }
        if (c.class_id) |cid| {
            if (!Class.hasDynProps(cid)) {
                if (Class.findMethod(cid, c.is_class, name)) |m| {
                    ic.record(c.shape_id, std.math.maxInt(u32), m.code, ep);
                    StubCache.putMeth(c.shape_id, name, ep, std.math.maxInt(u32), m.code);
                    return true;
                }
            }
        }
        return false;
    }
    fn methodIC(comptime name: []const u8, base: V, args: []const V, ic: *MethodIC) V {
        if (base == .collection) {
            const c = base.collection;
            if (c.shape_id != dict_shape) {
                if (resolveMethodIC(c, name, base, args, ic)) |res| return res;
                if ((c.kind == .object or c.props != null or c.class_id != null) and
                    @call(.never_inline, populateMethodIC, .{ c, name, ic }))
                {
                    if (resolveMethodIC(c, name, base, args, ic)) |res| return res;
                }
            }
        }
        return Builtins.method(name, base, args);
    }
    fn getSymbolProp(base: V, sid: u64) V {
        if (comptime !feat.symbol) unreachable;
        if (base == .collection and base.collection.kind == .object) {
            if (base.collection.lookupSymbol(sid)) |slot| return slot.read();
            if (base.collection.class_id != null) {
                if (Class.lookupSymbol(base.collection, sid, base)) |sv| return sv;
            }
            if (CallableProps.lookupProtoSymbol(base.collection, sid)) |slot| return slot.read();
        } else if (base == .collection) if (base.collection.props) |p| {
            if (p.lookupSymbol(sid)) |slot| return slot.read();
            if (CallableProps.lookupProtoSymbol(p, sid)) |slot| return slot.read();
        };
        if (comptime feat.async_rt) if (base == .collection and base.collection.kind == .async_frame) {
            const gm = base.collection.data.async_frame.?.gen_mode;
            if ((gm == .sync_gen and sid == SymbolRuntime.ITERATOR_ID) or (gm == .async_gen and sid == SymbolRuntime.ASYNC_ITERATOR_ID)) {
                return Callable.make(GeneratorOps.selfIterThunk, 0, 0, &.{base.read()});
            }
        };
        return .undef;
    }
    fn fallbackProperty(self: *Collection, name: []const u8) V {
        if (self.kind == .object and self.has_proto) {
            if (self.lookup("\x00proto")) |ps| if (ps.* == .nil) return .undef;
        }
        if (comptime feat.obj_extra) {
            if (std.mem.eql(u8, name, "__proto__")) return ObjectExtra.getPrototypeOf(&.{(V{ .collection = self }).read()});
            if (self.kind == .array) {
                const ap = Objects.protoSentinel(1, &.{});
                defer ap.drop();
                if (ap.collection.lookup(name)) |sl| return sl.read();
            }
            if (std.mem.eql(u8, name, "toString") or std.mem.eql(u8, name, "hasOwnProperty") or std.mem.eql(u8, name, "valueOf") or std.mem.eql(u8, name, "propertyIsEnumerable") or std.mem.eql(u8, name, "constructor")) {
                const own_p = ObjectExtra.getPrototypeOf(&.{(V{ .collection = self }).read()});
                defer own_p.drop();
                if (own_p == .collection) if (own_p.collection.lookup(name)) |sl| return sl.read();
                const proto = Objects.protoSentinel(0, &.{});
                defer proto.drop();
                if (proto.collection.lookup(name)) |sl| return sl.read();
            }
        }
        const inherited = [_][]const u8{ "toString", "valueOf", "constructor", "__proto__", "isPrototypeOf", "propertyIsEnumerable", "toLocaleString", "hasOwnProperty" };
        for (inherited) |s| if (std.mem.eql(u8, name, s)) return .undef;
        if (self.kind == .map or self.kind == .set or self.kind == .iterator) {
            const members = [_][]const u8{ "set", "get", "has", "delete", "clear", "add", "keys", "values", "entries", "forEach", "next" };
            for (members) |s| if (std.mem.eql(u8, name, s)) fail("collection methods require direct calls");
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
            if (new_len < self.items.len) {
                for (self.items[new_len..]) |it| it.drop();
                self.resizeItems(new_len);
            } else if (new_len > self.items.len) {
                const old_len = self.items.len;
                self.resizeItems(new_len);
                @memset(self.items[old_len..], .undef);
            }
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
        return .{ .collection = self };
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
            .date => blk: {
                const c = Collection.create(.date, 0, self.id);
                c.data = .{ .time_ms = self.data.time_ms };
                break :blk .{ .collection = c };
            },
            .regexp => if (comptime feat.regex) makePtrId(.regexp, "regex", self.data.regex.?.clone(), self.id) else unreachable,
            .map, .set => blk: {
                const c = Collection.create(self.kind, 0, self.id);
                c.data = .{ .table = self.data.table.?.clone() };
                break :blk .{ .collection = c };
            },
            .bigint => if (comptime feat.bigint) makePtrId(.bigint, "bigint", self.data.bigint.?.clone(), self.id) else unreachable,
            .symbol => if (comptime feat.symbol) makePtrId(.symbol, "symbol", self.data.symbol.?.clone(), self.id) else unreachable,
            else => null,
        };
    }
};
