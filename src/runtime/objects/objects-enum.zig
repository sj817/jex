// Object enumeration and assign helpers.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const feat = _zls.feat;
const BigIntTypedArray = _zls.BigIntTypedArray;
const Builtins = _zls.Builtins;
const CallableProps = _zls.CallableProps;
const Collection = _zls.Collection;
const CollectionOps = _zls.CollectionOps;
const Flow = _zls.Flow;
const IterMode = _zls.IterMode;
const LangOps = _zls.LangOps;
const ObjectsEnumAssign = _zls.ObjectsEnumAssign;
const ProxyHooks = _zls.ProxyHooks;
const RtHelpers = _zls.RtHelpers;
const ShapeTable = _zls.ShapeTable;
const String = _zls.String;
const V = _zls.V;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var pending: ?V = null;
// @jex-zls:end
pub const ObjectsEnum = struct {
    const eq = std.mem.eql;
    const IndexPair = struct { index: u32, pos: usize };

    fn arrayIndex(key: []const u8) ?u32 {
        if (key.len == 0 or key.len > 10) return null;
        if (key.len > 1 and key[0] == '0') return null;
        for (key) |c| if (c < '0' or c > '9') return null;
        const n = std.fmt.parseInt(u64, key, 10) catch return null;
        if (n < 0xFFFFFFFF) return @intCast(n);
        return null;
    }

    fn lessIndex(_: void, a: IndexPair, b: IndexPair) bool {
        return a.index < b.index;
    }

    inline fn isPlainKey(kb: []const u8) bool {
        return kb.len > 0 and kb[0] != 0 and (kb[0] < '0' or kb[0] > '9' or arrayIndex(kb) == null);
    }

    inline fn fillPureShapeKeys(c: *const Collection, kbuf: *[ShapeTable.max_dense_props]V) bool {
        if (c.shape_id == 0 or c.is_error or c.has_accessor or !c.isDense()) return false;
        if (ShapeTable.fillKeys(c.shape_id, kbuf[0..c.items.len]) != c.items.len) return false;
        for (kbuf[0..c.items.len]) |kv| {
            if (!isPlainKey(kv.asStr().bytes)) return false;
        }
        return true;
    }

    inline fn isPureShapeNoIndex(c: *const Collection) bool {
        if (c.shape_id == 0 or c.is_error or c.has_accessor) return false;
        if (c.isDense()) {
            var kbuf: [ShapeTable.max_dense_props]V = undefined;
            return fillPureShapeKeys(c, &kbuf);
        }
        var i: usize = 0;
        while (i < c.items.len) : (i += 2) {
            if (!c.items[i].isStr() or !isPlainKey(c.items[i].asStr().bytes)) return false;
        }
        return true;
    }

    fn freeKeys(keys: []V) void {
        Builtins.release(keys);
        allocator.free(keys);
    }

    fn assignChecked(dst: *Collection, dst_owner: ?*Collection, key: V, val: V) bool {
        if (dst_owner) |o| {
            if (o.id != dst.id) {
                const edge = if (key.isStr()) key.asStr().bytes else "[symbol]";
                CollectionOps.checkCycleNamed(o, edge, val);
            }
        }
        dst.assignProp(key, val);
        return pending == null;
    }

    fn assignTargetProp(
        target: V,
        dst: *Collection,
        dst_owner: ?*Collection,
        expando_kind: u8,
        key: V,
        val: V,
    ) bool {
        if (comptime use_arc) {
            if (expando_kind != 0 and key.isStr()) {
                const kb = key.asStr().bytes;
                const special = (expando_kind == 1 and (eq(u8, kb, "length") or arrayIndex(kb) != null)) or
                    (expando_kind == 2 and eq(u8, kb, "lastIndex"));
                if (special) {
                    Collection.setBorrowed(target, key, val);
                    return pending == null;
                }
            }
        }
        return assignChecked(dst, dst_owner, key, val);
    }

    fn ownVisibleKeys(c: *const Collection, skip_error_hidden: bool) []V {
        const items = c.items;
        if (items.len == 0) return allocator.alloc(V, 0) catch @panic("out of memory");
        if (!skip_error_hidden) {
            if (c.isDense()) {
                var kbuf: [ShapeTable.max_dense_props]V = undefined;
                if (fillPureShapeKeys(c, &kbuf)) {
                    const out = allocator.alloc(V, items.len) catch @panic("out of memory");
                    for (out, 0..) |*slot, k| slot.* = kbuf[k].read();
                    return out;
                }
            } else if (isPureShapeNoIndex(c)) {
                const out = allocator.alloc(V, items.len >> 1) catch @panic("out of memory");
                for (out, 0..) |*slot, k| slot.* = items[k << 1].read();
                return out;
            }
        }
        const SeenEntry = struct { name: []const u8, val: ?V };
        var seen: std.ArrayList(SeenEntry) = .empty;
        defer seen.deinit(allocator);
        var numeric_count: usize = 0;
        var dkbuf: [ShapeTable.max_dense_props]V = undefined;
        if (c.isDense()) {
            const kn = ShapeTable.fillKeys(c.shape_id, dkbuf[0..items.len]);
            for (dkbuf[0..kn]) |kv| {
                const raw = kv.asStr().bytes;
                const kname = LangOps.ownKeyName(raw) orelse continue;
                if (skip_error_hidden and LangOps.isErrorHiddenKey(c, kname)) continue;
                const cached: ?V = if (kname.len == raw.len) kv else null;
                seen.append(allocator, .{ .name = kname, .val = cached }) catch @panic("out of memory");
                if (arrayIndex(kname) != null) numeric_count += 1;
            }
        }
        var i: usize = if (c.isDense()) items.len else 0;
        while (i < items.len) : (i += 2) {
            if (!items[i].isStr()) continue;
            const raw = items[i].asStr().bytes;
            const kname = LangOps.ownKeyName(raw) orelse continue;
            if (skip_error_hidden and LangOps.isErrorHiddenKey(c, kname)) continue;
            var dup = false;
            for (seen.items) |prev| if (eq(u8, prev.name, kname)) {
                dup = true;
                break;
            };
            if (dup) continue;
            const cached: ?V = if (kname.len == raw.len) items[i] else null;
            seen.append(allocator, .{ .name = kname, .val = cached }) catch @panic("out of memory");
            if (arrayIndex(kname) != null) numeric_count += 1;
        }
        const out = allocator.alloc(V, seen.items.len) catch @panic("out of memory");
        if (numeric_count == 0) {
            for (seen.items, 0..) |e, k| {
                out[k] = if (e.val) |v| v.read() else RtHelpers.makeStr(e.name);
            }
            return out;
        }
        const indices = allocator.alloc(IndexPair, numeric_count) catch @panic("out of memory");
        defer allocator.free(indices);
        var ni: usize = 0;
        var si: usize = numeric_count;
        for (seen.items, 0..) |e, idx_pos| {
            if (arrayIndex(e.name)) |idx| {
                indices[ni] = .{ .index = idx, .pos = idx_pos };
                ni += 1;
            } else {
                out[si] = if (e.val) |v| v.read() else RtHelpers.makeStr(e.name);
                si += 1;
            }
        }
        std.mem.sort(IndexPair, indices, {}, lessIndex);
        for (indices, 0..) |pair, k| {
            const e = seen.items[pair.pos];
            out[k] = if (e.val) |v| v.read() else RtHelpers.makeStr(e.name);
        }
        return out;
    }

    fn ownIndices(items: []const V) []usize {
        var str_count: usize = 0;
        var numeric_count: usize = 0;
        var i: usize = 0;
        while (i < items.len) : (i += 2) {
            const is_hidden = !items[i].isStr() or
                (items[i].asStr().bytes.len > 0 and items[i].asStr().bytes[0] == 0);
            if (is_hidden) continue;
            str_count += 1;
            if (arrayIndex(items[i].asStr().bytes) != null) numeric_count += 1;
        }
        const order = allocator.alloc(usize, str_count) catch @panic("out of memory");
        const indices: []IndexPair = if (numeric_count > 0)
            allocator.alloc(IndexPair, numeric_count) catch @panic("out of memory")
        else
            &.{};
        defer if (numeric_count > 0) allocator.free(indices);
        var ni: usize = 0;
        var si: usize = numeric_count;
        i = 0;
        while (i < items.len) : (i += 2) {
            const is_hidden = !items[i].isStr() or
                (items[i].asStr().bytes.len > 0 and items[i].asStr().bytes[0] == 0);
            if (is_hidden) continue;
            if (numeric_count > 0) {
                if (arrayIndex(items[i].asStr().bytes)) |idx| {
                    indices[ni] = .{ .index = idx, .pos = i };
                    ni += 1;
                    continue;
                }
            }
            order[si] = i;
            si += 1;
        }
        if (numeric_count > 0) {
            std.mem.sort(IndexPair, indices, {}, lessIndex);
            for (indices, 0..) |pair, k| order[k] = pair.pos;
        }
        return order;
    }

    fn indexKey(i: usize) V {
        var buf: [32]u8 = undefined;
        const formatted = std.fmt.bufPrint(&buf, "{d}", .{i}) catch unreachable;
        return String.adopt(allocator.dupe(u8, formatted) catch @panic("out of memory"));
    }

    fn keyString(v: V) V {
        if (v.isStr()) return v.read();
        var buf: [64]u8 = undefined;
        const prop = Collection.property(v, &buf);
        return String.adopt(allocator.dupe(u8, prop) catch @panic("out of memory"));
    }

    inline fn pushEnum(comptime mode: IterMode, out: *std.ArrayList(V), key: V, val: V) void {
        const item: V = switch (mode) {
            .keys => key,
            .values => val,
            .entries => Collection.make(true, &.{ key, val }),
        };
        out.append(allocator, item) catch @panic("out of memory");
    }

    fn enumKeys(
        comptime mode: IterMode,
        owner: V,
        c: *const Collection,
        skip_proto: bool,
        skip_err: bool,
        out_items: *std.ArrayList(V),
    ) bool {
        if (comptime mode == .keys) {
            if (!skip_proto and !skip_err and c.items.len > 0 and c.isDense()) {
                var kbuf: [ShapeTable.max_dense_props]V = undefined;
                if (fillPureShapeKeys(c, &kbuf)) {
                    out_items.ensureUnusedCapacity(allocator, c.items.len) catch @panic("out of memory");
                    for (kbuf[0..c.items.len]) |kv| out_items.appendAssumeCapacity(kv.read());
                    return true;
                }
            }
        }
        const keys = ownVisibleKeys(c, skip_err);
        defer freeKeys(keys);
        for (keys) |kv| {
            if (skip_proto and eq(u8, kv.asStr().bytes, "prototype")) continue;
            if (comptime mode == .keys) {
                out_items.append(allocator, kv.read()) catch @panic("out of memory");
            } else {
                const val = LangOps.readOwnProp(owner, kv.asStr().bytes) orelse V.undef;
                if (pending != null) {
                    val.drop();
                    Builtins.release(out_items.items);
                    return false;
                }
                const item = if (comptime mode == .values)
                    val
                else
                    Collection.make(true, &.{ kv.read(), val });
                out_items.append(allocator, item) catch @panic("out of memory");
            }
        }
        return true;
    }

    fn enumStr(comptime mode: IterMode, obj: V) V {
        var out_items: std.ArrayList(V) = .empty;
        defer out_items.deinit(allocator);
        const s = Builtins.units(obj.asStr().bytes);
        defer allocator.free(s);
        for (0..s.len) |i| {
            const k: V = if (mode == .values) .undef else indexKey(i);
            const v: V = v_blk: {
                if (mode == .keys) break :v_blk .undef;
                break :v_blk Builtins.fromUnits(s[i..][0..1]);
            };
            pushEnum(mode, &out_items, k, v);
        }
        return Collection.make(true, out_items.items);
    }

    fn enumArray(comptime mode: IterMode, c: *const Collection, out_items: *std.ArrayList(V)) void {
        for (c.items, 0..) |val, i| {
            const k: V = if (mode == .values) .undef else indexKey(i);
            const v: V = if (mode == .keys) .undef else val.read();
            pushEnum(mode, out_items, k, v);
        }
        if (c.arrayExtras()) |ex| {
            if (ex.match_index) |idx| {
                const inp: V = inp_blk: {
                    if (ex.match_input) |iv| break :inp_blk iv.read();
                    break :inp_blk .undef;
                };
                defer inp.drop();
                const grp: V = grp_blk: {
                    if (ex.match_groups) |gv| break :grp_blk gv.read();
                    break :grp_blk .undef;
                };
                defer grp.drop();
                const extras = [_]struct { k: []const u8, v: V }{
                    .{ .k = "index", .v = num(@floatFromInt(idx)) },
                    .{ .k = "input", .v = inp },
                    .{ .k = "groups", .v = grp },
                };
                for (extras) |ex_item| {
                    const v: V = if (mode == .keys) .undef else ex_item.v.read();
                    pushEnum(mode, out_items, str(ex_item.k), v);
                }
            }
        }
    }

    fn enumPureObject(comptime mode: IterMode, c: *const Collection) ?V {
        if (c.isDense()) {
            var kbuf: [ShapeTable.max_dense_props]V = undefined;
            if (!fillPureShapeKeys(c, &kbuf)) return null;
            const count = c.items.len;
            if (count == 0) return Collection.make(true, &.{});
            Collection.next_id += 1;
            const arr = Collection.createWithCap(.array, count, count, Collection.next_id);
            for (arr.items, 0..) |*slot, k| slot.* = switch (mode) {
                .keys => kbuf[k].read(),
                .values => c.items[k].read(),
                .entries => Collection.make(true, &.{ kbuf[k].read(), c.items[k].read() }),
            };
            return V.makeCol(arr);
        }
        if (!isPureShapeNoIndex(c)) return null;
        const count = c.items.len >> 1;
        if (count == 0) return Collection.make(true, &.{});
        Collection.next_id += 1;
        const arr = Collection.createWithCap(.array, count, count, Collection.next_id);
        for (arr.items, 0..) |*slot, k| {
            const i = k << 1;
            slot.* = switch (mode) {
                .keys => c.items[i].read(),
                .values => c.items[i + 1].read(),
                .entries => Collection.make(true, &.{ c.items[i].read(), c.items[i + 1].read() }),
            };
        }
        return V.makeCol(arr);
    }

    fn enumCollection(
        comptime mode: IterMode,
        obj: V,
        c: *const Collection,
        out_items: *std.ArrayList(V),
    ) bool {
        switch (c.kind) {
            .array => enumArray(mode, c, out_items),
            .object => if (!enumKeys(mode, obj, c, false, c.is_error, out_items)) return false,
            .bytes => if (comptime feat.binary) {
                for (c.data.bytes.?.slice(), 0..) |b, i| {
                    const k: V = if (mode == .values) .undef else indexKey(i);
                    const v: V = v_blk: {
                        if (mode == .keys) break :v_blk .undef;
                        break :v_blk num(@floatFromInt(b));
                    };
                    pushEnum(mode, out_items, k, v);
                }
            },
            .typed_array => if (comptime feat.binary) {
                const ta = c.data.typed_array.?;
                for (0..ta.len) |i| {
                    const v: V = if (mode == .keys)
                        .undef
                    else if (BigIntTypedArray.isBigIntKind(ta.elem_kind))
                        BigIntTypedArray.readElemV(ta, i)
                    else
                        num(ta.getElem(i));
                    const k: V = if (mode == .values) .undef else indexKey(i);
                    pushEnum(mode, out_items, k, v);
                }
            },
            .proxy => if (comptime feat.proxy) {
                if (!ProxyHooks.proxyEnum(mode, obj, out_items)) return false;
            },
            else => {},
        }
        return true;
    }

    fn objectEnum(comptime mode: IterMode, args: []const V) V {
        defer Builtins.release(args);
        const obj = Builtins.arg(args, 0);
        if (obj.isNil() or obj.isUndef()) {
            return Flow.throwError("TypeError", "Cannot convert undefined or null to object");
        }
        if (obj.isStr()) return enumStr(mode, obj);
        if (obj.isCall()) {
            const p = CallableProps.getProps(obj.asCall()) orelse return Collection.make(true, &.{});
            var out_items: std.ArrayList(V) = .empty;
            defer out_items.deinit(allocator);
            if (enumKeys(mode, V.makeCol(p), p, true, false, &out_items)) {
                return Collection.make(true, out_items.items);
            }
            return .undef;
        }
        if (!obj.isCol()) return Collection.make(true, &.{});

        const c = obj.asCol();

        if (c.kind == .object) {
            if (enumPureObject(mode, c)) |fast| return fast;
        }

        var out_items: std.ArrayList(V) = .empty;
        defer out_items.deinit(allocator);

        if (!enumCollection(mode, obj, c, &out_items)) return .undef;

        return Collection.make(true, out_items.items);
    }

    const objectFromEntries = ObjectsEnumAssign.objectFromEntries;

    const objectAssign = ObjectsEnumAssign.objectAssign;
};
