// Lexical bump-pointer arena for non-escaping short-lived objects and arrays.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const Collection = _zls.Collection;
const PropIndex = _zls.PropIndex;
const ShapeTable = _zls.ShapeTable;
const V = _zls.V;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
// @jex-zls:end

pub const ScopedArena = struct {
    const col_chunk_cap: usize = 256;
    const val_chunk_cap: usize = 2048;

    pub const Mark = struct {
        col_top: usize,
        val_top: usize,
    };

    const ColChunk = struct {
        slots: [col_chunk_cap]Collection = undefined,
    };

    const ValChunk = struct {
        slots: [val_chunk_cap]V = undefined,
    };

    var col_chunks: std.ArrayListUnmanaged(*ColChunk) = .empty;
    var val_chunks: std.ArrayListUnmanaged(*ValChunk) = .empty;
    var col_top: usize = 0;
    var val_top: usize = 0;

    pub inline fn enter() Mark {
        return .{ .col_top = col_top, .val_top = val_top };
    }

    pub inline fn isEmpty() bool {
        return col_top == 0 and val_top == 0;
    }

    fn allocColSlot() *Collection {
        const ci = col_top / col_chunk_cap;
        const si = col_top % col_chunk_cap;
        if (ci >= col_chunks.items.len) {
            const ch = allocator.create(ColChunk) catch @panic("out of memory");
            col_chunks.append(allocator, ch) catch @panic("out of memory");
        }
        col_top += 1;
        return &col_chunks.items[ci].slots[si];
    }

    fn allocValSlice(n: usize) []V {
        if (n == 0) return &.{};
        if (n > val_chunk_cap) {
            const buf = allocator.alloc(V, n) catch @panic("out of memory");
            return buf;
        }
        var ci = val_top / val_chunk_cap;
        var si = val_top % val_chunk_cap;
        if (si + n > val_chunk_cap) {
            val_top = (ci + 1) * val_chunk_cap;
            ci += 1;
            si = 0;
        }
        if (ci >= val_chunks.items.len) {
            const ch = allocator.create(ValChunk) catch @panic("out of memory");
            val_chunks.append(allocator, ch) catch @panic("out of memory");
        }
        val_top += n;
        return val_chunks.items[ci].slots[si..][0..n];
    }

    pub fn ensureFinalShape(keys: []const []const u8, cache: *u32) u32 {
        const cached = cache.*;
        if (cached != 0 and cached != std.math.maxInt(u32)) return cached;
        if (cached == std.math.maxInt(u32) or keys.len >= PropIndex.threshold_items) {
            cache.* = std.math.maxInt(u32);
            return ShapeTable.dict_shape;
        }
        var shape: u32 = ShapeTable.empty_obj_shape;
        for (keys, 0..) |kb, i| {
            if (ShapeTable.isUnsafeSpecialKey(kb)) {
                cache.* = std.math.maxInt(u32);
                return ShapeTable.dict_shape;
            }
            for (keys[0..i]) |prev| {
                if (std.mem.eql(u8, prev, kb)) {
                    cache.* = std.math.maxInt(u32);
                    return ShapeTable.dict_shape;
                }
            }
            shape = ShapeTable.transition(shape, kb);
            if (shape == ShapeTable.dict_shape) {
                cache.* = std.math.maxInt(u32);
                return ShapeTable.dict_shape;
            }
        }
        cache.* = shape;
        return shape;
    }

    pub fn makeObjValsCached(keys: []const []const u8, vals: []const V, cache: *u32) *Collection {
        const shape_id = ensureFinalShape(keys, cache);
        if (shape_id != ShapeTable.dict_shape) {
            Collection.next_id += 1;
            const self = Collection.create(.object, vals.len, Collection.next_id);
            if (vals.len > 0) {
                @memcpy(self.items, vals);
                self.markHasRefSlice(vals);
            }
            self.shape_id = shape_id;
            self.setDense(true);
            return self;
        }
        Collection.next_id += 1;
        const c = Collection.createWithCap(.object, 0, vals.len * 2, Collection.next_id);
        c.shape_id = ShapeTable.empty_obj_shape;
        const obj = V.makeCol(c);
        for (keys, 0..) |k, i| Collection.define(obj, str(k), vals[i]);
        return c;
    }

    pub fn allocObjVals(keys: []const []const u8, vals: []const V, cache: *u32) *Collection {
        const shape_id = ensureFinalShape(keys, cache);
        if (shape_id == ShapeTable.dict_shape) {
            return makeObjValsCached(keys, vals, cache);
        }

        const items = allocValSlice(vals.len);
        if (vals.len > 0) @memcpy(items, vals);
        Collection.next_id += 1;
        const col = allocColSlot();
        col.* = .{
            .kind = .object,
            .id = Collection.next_id,
            .items = items,
            .cap = @intCast(vals.len),
            .shape_id = shape_id,
            .refs = Collection.ARENA_REFS,
            .inline_bucket = 0x80,
            .inline_attached = false,
            .data = .{ .prop_index = null },
        };
        return col;
    }

    pub fn allocArrayVals(vals: []const V) *Collection {
        const items = allocValSlice(vals.len);
        if (vals.len > 0) @memcpy(items, vals);
        Collection.next_id += 1;
        const col = allocColSlot();
        col.* = .{
            .kind = .array,
            .id = Collection.next_id,
            .items = items,
            .cap = @intCast(vals.len),
            .refs = Collection.ARENA_REFS,
            .inline_bucket = 0,
            .inline_attached = false,
            .data = .{ .array_extra = null },
        };
        return col;
    }

    pub fn leave(mark: Mark) void {
        var i = col_top;
        while (i > mark.col_top) {
            i -= 1;
            const ci = i / col_chunk_cap;
            const si = i % col_chunk_cap;
            const col = &col_chunks.items[ci].slots[si];
            for (col.items) |v| {
                const tag = v.tag16();
                if (tag >= V.TAG_SLICE_STR and tag <= V.TAG_CALL) v.drop();
            }
            if (col.items.len > val_chunk_cap) {
                allocator.free(col.items);
            }
        }
        col_top = mark.col_top;
        val_top = mark.val_top;
    }

    pub fn cleanup() void {
        if (col_top > 0) leave(.{ .col_top = 0, .val_top = 0 });
        for (col_chunks.items) |ch| allocator.destroy(ch);
        for (val_chunks.items) |ch| allocator.destroy(ch);
        col_chunks.deinit(allocator);
        val_chunks.deinit(allocator);
        col_chunks = .empty;
        val_chunks = .empty;
        col_top = 0;
        val_top = 0;
    }
};
