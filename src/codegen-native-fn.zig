// NativeMeta parsing, NativeMath runtime helpers, pure f64/bool function codegen,
// and unboxed local slot / discard emission.
const std = @import("std");
const native = @import("codegen-native.zig");
const bitwise = @import("codegen-bitwise.zig");
const Json = std.json.Value;
const S = []const u8;
const WriteError = std.Io.Writer.Error;
fn at(n: Json, i: usize) Json {
    return n.array.items[i];
}
fn tag(n: Json) S {
    return at(n, 0).string;
}
fn is(a: S, b: S) bool {
    return std.mem.eql(u8, a, b);
}
fn uses(code: S, needle: S) bool {
    return std.mem.indexOf(u8, code, needle) != null;
}
pub const NativeMeta = struct {
    num_fns: []const Json = &.{},
    bool_fns: []const Json = &.{},
    no_throw_fns: []const Json = &.{},
    direct_fns: []const Json = &.{},
    num_slots: []const Json = &.{},
    bool_slots: []const Json = &.{},
    prim_slots: []const Json = &.{},
    i32_slots: []const Json = &.{},
    u32_slots: []const Json = &.{},
    bit32_slots: []const Json = &.{},
    str_slots: []const Json = &.{},
    arr_slots: []const Json = &.{},
    num_arr_slots: []const Json = &.{},
    fn getArr(o: std.json.ObjectMap, key: S) []const Json {
        return if (o.get(key)) |v| (if (v == .array) v.array.items else &.{}) else &.{};
    }
    pub fn fromJson(ir: Json) NativeMeta {
        const mv = ir.object.get("nativeMeta") orelse return .{};
        if (mv != .object) return .{};
        const o = mv.object;
        return .{ .num_fns = getArr(o, "numFns"), .bool_fns = getArr(o, "boolFns"), .no_throw_fns = getArr(o, "noThrowFns"), .direct_fns = getArr(o, "directFns"), .num_slots = getArr(o, "numSlots"), .bool_slots = getArr(o, "boolSlots"), .prim_slots = getArr(o, "primSlots"), .i32_slots = getArr(o, "i32Slots"), .u32_slots = getArr(o, "u32Slots"), .bit32_slots = getArr(o, "bit32Slots"), .str_slots = getArr(o, "strSlots"), .arr_slots = getArr(o, "arrSlots"), .num_arr_slots = getArr(o, "numArrSlots") };
    }
    fn hasInt(list: []const Json, val: usize) bool {
        const target: i64 = @intCast(val);
        for (list) |item| if (item == .integer and item.integer == target) return true;
        return false;
    }
    pub fn hasSlot(self: NativeMeta, comptime field: []const u8, fn_id: usize, slot: usize) bool {
        const table = @field(self, field);
        return fn_id < table.len and table[fn_id] == .array and hasInt(table[fn_id].array.items, slot);
    }
    pub fn hasFn(self: NativeMeta, comptime field: []const u8, id: usize) bool {
        return id != 0 and hasInt(@field(self, field), id);
    }
};
fn emitNumArrHelper(out: *std.Io.Writer) WriteError!void {
    try out.writeAll(
        \\    const NumArr = struct {
        \\        const Extra = struct { k: f64, v: f64 };
        \\        ptr: [*]f64 = undefined, len: u32 = 0, dense_len: u32 = 0, cap: u32 = 0, holes: ?[]u64 = null, extra: std.ArrayList(Extra) = .empty,
        \\        fn deinit(self: *NumArr) void { if (self.cap > 0) allocator.free(self.ptr[0..self.cap]); if (self.holes) |h| allocator.free(h); self.extra.deinit(allocator); self.* = .{}; }
        \\        fn grow(self: *NumArr, min_cap: u32) void { @branchHint(.cold); var nc: u32 = if (self.cap == 0) 8 else self.cap * 2; while (nc < min_cap) nc *= 2; const mem = allocator.alloc(f64, nc) catch @panic("out of memory"); if (self.len > 0) @memcpy(mem[0..self.len], self.ptr[0..self.len]); if (self.cap > 0) allocator.free(self.ptr[0..self.cap]); self.ptr = mem.ptr; self.cap = nc; }
        \\        inline fn isHole(self: *const NumArr, i: usize) bool { const h = self.holes orelse return false; const w = i >> 6; return w < h.len and ((h[w] >> @as(u6, @truncate(i))) & 1) != 0; }
        \\        fn clearHole(self: *NumArr, i: usize) void { if (self.holes) |h| { const w = i >> 6; if (w < h.len) h[w] &= ~(@as(u64, 1) << @as(u6, @truncate(i))); } }
        \\        fn setHoles(self: *NumArr, from: usize, to: usize) void { @branchHint(.cold); const need = (to + 63) >> 6; if (self.holes == null or self.holes.?.len < need) { const nw = @max(need, if (self.holes) |h| h.len * 2 else 4); const mem = allocator.alloc(u64, nw) catch @panic("out of memory"); @memset(mem, 0); if (self.holes) |old| { @memcpy(mem[0..old.len], old); allocator.free(old); } self.holes = mem; } self.dense_len = 0; const h = self.holes.?; var j = from; while (j < to) : (j += 1) h[j >> 6] |= (@as(u64, 1) << @as(u6, @truncate(j))); }
        \\        inline fn sameKey(a: f64, b: f64) bool { return a == b or (std.math.isNan(a) and std.math.isNan(b)); }
        \\        fn getSlow(self: *const NumArr, idx_f: f64) V { @branchHint(.cold); if (idx_f >= 0.0 and idx_f < @as(f64, @floatFromInt(self.len))) { const i: usize = @intCast(@as(i64, @intFromFloat(idx_f))); if (@as(f64, @floatFromInt(@as(i64, @intCast(i)))) == idx_f) return if (self.isHole(i)) .undef else num(self.ptr[i]); } for (self.extra.items) |it| if (sameKey(it.k, idx_f)) return num(it.v); return .undef; }
        \\        fn getF64Slow(self: *const NumArr, idx_f: f64) f64 { @branchHint(.cold); const v = self.getSlow(idx_f); return if (v == .num) v.num else std.math.nan(f64); }
        \\        inline fn getF64(self: *const NumArr, idx_f: f64) f64 { if (idx_f >= 0.0 and idx_f < @as(f64, @floatFromInt(self.dense_len))) { const i: usize = @intCast(@as(i64, @intFromFloat(idx_f))); if (@as(f64, @floatFromInt(@as(i64, @intCast(i)))) == idx_f) return self.ptr[i]; } return @call(.never_inline, getF64Slow, .{ self, idx_f }); }
        \\        inline fn getF64I32(self: *const NumArr, idx: i32) f64 { const u: u32 = @bitCast(idx); if (u < self.dense_len) return self.ptr[u]; return @call(.never_inline, getF64Slow, .{ self, @as(f64, @floatFromInt(idx)) }); }
        \\        inline fn getF64U32(self: *const NumArr, idx: u32) f64 { if (idx < self.dense_len) return self.ptr[idx]; return @call(.never_inline, getF64Slow, .{ self, @as(f64, @floatFromInt(idx)) }); }
        \\        inline fn getV(self: *const NumArr, idx_f: f64) V { if (idx_f >= 0.0 and idx_f < @as(f64, @floatFromInt(self.dense_len))) { const i: usize = @intCast(@as(i64, @intFromFloat(idx_f))); if (@as(f64, @floatFromInt(@as(i64, @intCast(i)))) == idx_f) return num(self.ptr[i]); } return @call(.never_inline, getSlow, .{ self, idx_f }); }
        \\        inline fn getVI32(self: *const NumArr, idx: i32) V { const u: u32 = @bitCast(idx); if (u < self.dense_len) return num(self.ptr[u]); return @call(.never_inline, getSlow, .{ self, @as(f64, @floatFromInt(idx)) }); }
        \\        inline fn getVU32(self: *const NumArr, idx: u32) V { if (idx < self.dense_len) return num(self.ptr[idx]); return @call(.never_inline, getSlow, .{ self, @as(f64, @floatFromInt(idx)) }); }
        \\        fn setSlow(self: *NumArr, idx_f: f64, val: f64) void { @branchHint(.cold); if (idx_f >= 0.0 and @trunc(idx_f) == idx_f and idx_f < 1_048_576.0) { const i: u32 = @intCast(@as(i64, @intFromFloat(idx_f))); if (i < self.len) { self.ptr[i] = val; self.clearHole(i); return; } if (i >= self.cap) self.grow(i + 1); if (i > self.len) self.setHoles(self.len, i); self.clearHole(i); self.ptr[i] = val; self.len = i + 1; if (self.holes == null) self.dense_len = self.len; return; } for (self.extra.items) |*it| if (sameKey(it.k, idx_f)) { it.v = val; return; }; self.extra.append(allocator, .{ .k = idx_f, .v = val }) catch @panic("out of memory"); }
        \\        inline fn setNum(self: *NumArr, idx_f: f64, val: f64) void { if (idx_f >= 0.0 and idx_f < @as(f64, @floatFromInt(self.dense_len))) { const i: usize = @intCast(@as(i64, @intFromFloat(idx_f))); if (@as(f64, @floatFromInt(@as(i64, @intCast(i)))) == idx_f) { self.ptr[i] = val; return; } } @call(.never_inline, setSlow, .{ self, idx_f, val }); }
        \\        inline fn setI32(self: *NumArr, idx: i32, val: f64) void { const u: u32 = @bitCast(idx); if (u < self.dense_len) { self.ptr[u] = val; return; } @call(.never_inline, setSlow, .{ self, @as(f64, @floatFromInt(idx)), val }); }
        \\        inline fn setU32(self: *NumArr, idx: u32, val: f64) void { if (idx < self.dense_len) { self.ptr[idx] = val; return; } @call(.never_inline, setSlow, .{ self, @as(f64, @floatFromInt(idx)), val }); }
        \\        inline fn push1(self: *NumArr, val: f64) f64 { if (self.len == self.cap) self.grow(self.len + 1); const i = self.len; self.ptr[i] = val; self.len = i + 1; if (self.holes == null) self.dense_len = self.len else self.clearHole(i); return @floatFromInt(self.len); }
        \\        fn pushSlice(self: *NumArr, vals: []const f64) f64 { const n: u32 = @intCast(vals.len); if (self.len + n > self.cap) self.grow(self.len + n); const st = self.len; @memcpy(self.ptr[st .. st + n], vals); self.len = st + n; if (self.holes == null) self.dense_len = self.len else { var j: usize = st; while (j < self.len) : (j += 1) self.clearHole(j); } return @floatFromInt(self.len); }
        \\        inline fn popV(self: *NumArr) V { if (self.len == 0) return .undef; self.len -= 1; if (self.holes == null) { self.dense_len = self.len; return num(self.ptr[self.len]); } if (self.isHole(self.len)) { self.clearHole(self.len); return .undef; } return num(self.ptr[self.len]); }
        \\        inline fn popF64(self: *NumArr) f64 { if (self.len == 0) return std.math.nan(f64); self.len -= 1; if (self.holes == null) { self.dense_len = self.len; return self.ptr[self.len]; } if (self.isHole(self.len)) { self.clearHole(self.len); return std.math.nan(f64); } return self.ptr[self.len]; }
        \\    };
        \\
    );
}
fn emitStrAndArrHelpers(out: *std.Io.Writer, code: S) WriteError!void {
    const need_cc = uses(code, "NativeMath.strCharCodeAt");
    const need_sm = uses(code, "NativeMath.StrMeta") or uses(code, "NativeMath.strLenCached(") or uses(code, "NativeMath.strLenI32(") or uses(code, "NativeMath.strCharCodeAtCached(") or uses(code, "NativeMath.strCharCodeAtI32(") or uses(code, "NativeMath.strCharCodeAtU32(");
    if (need_sm) try out.writeAll("    const StrMeta = struct { len: usize = 0, ascii: bool = false, valid: bool = false, fn fill(self: *StrMeta, v: V) void { const b = v.str.bytes; self.ascii = String.isAscii(v.str); self.len = if (self.ascii) b.len else (std.unicode.calcUtf16LeLen(b) catch fail(\"invalid UTF-8\")); self.valid = true; } };\n");
    if (need_cc) try out.writeAll("    fn utf16CodeAt(b: []const u8, target: usize) f64 { var i: usize = 0; var u: usize = 0; while (i < b.len) { const n = std.unicode.utf8ByteSequenceLength(b[i]) catch fail(\"invalid UTF-8\"); if (i + n > b.len) fail(\"invalid UTF-8\"); const cp = std.unicode.utf8Decode(b[i..][0..n]) catch fail(\"invalid UTF-8\"); i += n; if (cp <= 0xFFFF) { if (u == target) return @floatFromInt(cp); u += 1; } else { const adj = cp - 0x10000; if (u == target) return @floatFromInt(0xD800 + (adj >> 10)); if (u + 1 == target) return @floatFromInt(0xDC00 + (adj & 0x3FF)); u += 2; } } return std.math.nan(f64); }\n");
    const need_agf = uses(code, "NativeMath.arrGetF64Num(");
    if (need_agf or uses(code, "NativeMath.arrGetNum(")) try out.writeAll("    inline fn arrGetNum(v: V, idx_f: f64) V { const c = v.collection; if (idx_f >= 0.0 and idx_f < @as(f64, @floatFromInt(c.items.len))) { const i: usize = @intFromFloat(idx_f); if (@as(f64, @floatFromInt(i)) == idx_f) { const it = c.items[i]; return if (it == .num or it == .boolean or it == .nil or it == .undef) it else it.read(); } } if (idx_f >= 0.0 and idx_f < 4294967295.0 and @trunc(idx_f) == idx_f and c.props == null) return .undef; return @call(.never_inline, ShapeTable.getNumSlow, .{ v, idx_f }); }\n");
    if (uses(code, "NativeMath.arrSetNum(") or uses(code, "NativeMath.arrSetI32(") or uses(code, "NativeMath.arrSetU32(")) try out.writeAll("    inline fn arrSetAt(v: V, c: *Collection, i: usize, idx_f: f64, val: V) void { if (val != .collection and val != .callable) { const dst = &c.items[i]; if (dst.* != .num and (dst.* == .str or dst.* == .collection or dst.* == .callable)) @call(.never_inline, V.drop, .{dst.*}); dst.* = val; return; } if (comptime use_arc) { if (val == .collection and c.refs == 1 and !c.has_weak and val.collection.id != c.id) { c.items[i].replace(val); return; } } @call(.never_inline, ShapeTable.setNumSlow, .{ v, idx_f, val }); }\n");
    inline for (.{
        .{ "NativeMath.strLen(", "    inline fn strLen(v: V) f64 { if (v != .str) return std.math.nan(f64); const b = v.str.bytes; return @floatFromInt(if (String.isAscii(v.str)) b.len else (std.unicode.calcUtf16LeLen(b) catch fail(\"invalid UTF-8\"))); }\n" },
        .{ "NativeMath.strLenCached(", "    inline fn strLenCached(v: V, m: *StrMeta) f64 { if (!m.valid) m.fill(v); return @floatFromInt(m.len); }\n" },
        .{ "NativeMath.strLenI32(", "    inline fn strLenI32(v: V, m: *StrMeta) i32 { if (!m.valid) m.fill(v); return @intCast(m.len); }\n" },
        .{ "NativeMath.strCharCodeAt(", "    inline fn strCharCodeAt(v: V, idx_f: f64) f64 { const b = v.str.bytes; const n = if (idx_f >= 0.0 and idx_f < @as(f64, @floatFromInt(b.len))) idx_f else if (std.math.isNan(idx_f) or (idx_f > -1.0 and idx_f < 0.0)) 0.0 else return std.math.nan(f64); if (b.len == 0) return std.math.nan(f64); const i: usize = @intFromFloat(n); return if (String.isAscii(v.str)) @floatFromInt(b[i]) else @call(.never_inline, utf16CodeAt, .{ b, i }); }\n" },
        .{ "NativeMath.strCharCodeAtCached(", "    inline fn strCharCodeAtCached(v: V, m: *StrMeta, idx_f: f64) f64 { if (!m.valid) m.fill(v); const n = if (idx_f >= 0.0 and idx_f < @as(f64, @floatFromInt(m.len))) idx_f else if (std.math.isNan(idx_f) or (idx_f > -1.0 and idx_f < 0.0)) 0.0 else return std.math.nan(f64); if (m.len == 0) return std.math.nan(f64); const i: usize = @intFromFloat(n); return if (m.ascii) @floatFromInt(v.str.bytes[i]) else @call(.never_inline, utf16CodeAt, .{ v.str.bytes, i }); }\n" },
        .{ "NativeMath.strCharCodeAtI32(", "    inline fn strCharCodeAtI32(v: V, m: *StrMeta, idx: i32) f64 { if (!m.valid) m.fill(v); const u: u32 = @bitCast(idx); if (u >= m.len) return std.math.nan(f64); return if (m.ascii) @floatFromInt(v.str.bytes[u]) else @call(.never_inline, utf16CodeAt, .{ v.str.bytes, u }); }\n" },
        .{ "NativeMath.strCharCodeAtU32(", "    inline fn strCharCodeAtU32(v: V, m: *StrMeta, idx: u32) f64 { if (!m.valid) m.fill(v); if (idx >= m.len) return std.math.nan(f64); return if (m.ascii) @floatFromInt(v.str.bytes[idx]) else @call(.never_inline, utf16CodeAt, .{ v.str.bytes, idx }); }\n" },
        .{ "NativeMath.fromCharCode1(", "    inline fn fromCharCode1(x: f64) V { const c: u16 = @truncate(u32Of(x)); return if (c < 128) str(ascii_chars[c..][0..1]) else @call(.never_inline, Builtins.fromUnits, .{@as([]const u16, &[_]u16{c})}); }\n" },
        .{ "NativeMath.arrLen(", "    inline fn arrLen(v: V) f64 { return if (v == .collection and v.collection.kind == .array) @floatFromInt(v.collection.items.len) else std.math.nan(f64); }\n" },
        .{ "NativeMath.arrGetI32(", "    inline fn arrGetI32(v: V, idx: i32) V { const c = v.collection; const u: u32 = @bitCast(idx); if (u < c.items.len) { const it = c.items[u]; return if (it == .num or it == .boolean or it == .nil or it == .undef) it else it.read(); } if (idx >= 0 and c.props == null) return .undef; return @call(.never_inline, ShapeTable.getNumSlow, .{ v, @as(f64, @floatFromInt(idx)) }); }\n" },
        .{ "NativeMath.arrGetU32(", "    inline fn arrGetU32(v: V, idx: u32) V { const c = v.collection; if (idx < c.items.len) { const it = c.items[idx]; return if (it == .num or it == .boolean or it == .nil or it == .undef) it else it.read(); } if (idx < 4294967295 and c.props == null) return .undef; return @call(.never_inline, ShapeTable.getNumSlow, .{ v, @as(f64, @floatFromInt(idx)) }); }\n" },
        .{ "NativeMath.arrGetF64Num(", "    inline fn arrGetF64Num(v: V, idx_f: f64) f64 { const c = v.collection; if (idx_f >= 0.0 and idx_f < @as(f64, @floatFromInt(c.items.len))) { const i: usize = @intFromFloat(idx_f); if (@as(f64, @floatFromInt(i)) == idx_f) { const it = c.items[i]; return if (it == .num) it.num else @call(.never_inline, V.number, .{it.read()}); } } return @call(.never_inline, V.number, .{arrGetNum(v, idx_f)}); }\n" },
        .{ "NativeMath.arrSetNum(", "    inline fn arrSetNum(v: V, idx_f: f64, val: V) void { if (!use_arc) @compileError(\"property writes require ARC\"); const c = v.collection; if (!c.is_frozen and c.class_id == null and idx_f >= 0.0 and idx_f <= @as(f64, @floatFromInt(c.items.len))) { const i: usize = @intFromFloat(idx_f); if (@as(f64, @floatFromInt(i)) == idx_f) { if (i < c.items.len) { arrSetAt(v, c, i, idx_f, val); return; } if (c.is_extensible and i < 1_048_576 and val != .collection and val != .callable) { c.pushItem(val); return; } } } @call(.never_inline, ShapeTable.setNumSlow, .{ v, idx_f, val }); }\n" },
        .{ "NativeMath.arrSetI32(", "    inline fn arrSetI32(v: V, idx: i32, val: V) void { if (!use_arc) @compileError(\"property writes require ARC\"); const c = v.collection; if (!c.is_frozen and c.class_id == null and idx >= 0) { const i: usize = @intCast(idx); if (i < c.items.len) { arrSetAt(v, c, i, @floatFromInt(idx), val); return; } if (i == c.items.len and c.is_extensible and i < 1_048_576 and val != .collection and val != .callable) { c.pushItem(val); return; } } @call(.never_inline, ShapeTable.setNumSlow, .{ v, @as(f64, @floatFromInt(idx)), val }); }\n" },
        .{ "NativeMath.arrSetU32(", "    inline fn arrSetU32(v: V, idx: u32, val: V) void { if (!use_arc) @compileError(\"property writes require ARC\"); const c = v.collection; if (!c.is_frozen and c.class_id == null) { if (idx < c.items.len) { arrSetAt(v, c, idx, @floatFromInt(idx), val); return; } if (idx == c.items.len and c.is_extensible and idx < 1_048_576 and val != .collection and val != .callable) { c.pushItem(val); return; } } @call(.never_inline, ShapeTable.setNumSlow, .{ v, @as(f64, @floatFromInt(idx)), val }); }\n" },
        .{ "NativeMath.arrPush1(", "    inline fn arrPush1(v: V, val: V) V { const c = v.collection; if (c.props == null and !c.is_frozen and c.is_extensible and c.class_id == null) { if (val == .collection or val == .callable) CollectionOps.checkCycle(c, val); c.pushItem(val); return num(@floatFromInt(c.items.len)); } return @call(.never_inline, Builtins.method, .{ \"push\", v.read(), @as([]const V, &.{val}) }); }\n" },
        .{ "NativeMath.arrPop(", "    inline fn arrPop(v: V) V { const c = v.collection; if (c.props == null and !c.is_frozen and !c.is_sealed and c.class_id == null) { if (c.items.len == 0) return .undef; const last = c.items[c.items.len - 1]; c.items = c.items.ptr[0 .. c.items.len - 1]; return last; } return @call(.never_inline, Builtins.method, .{ \"pop\", v.read(), @as([]const V, &.{}) }); }\n" },
    }) |item| if (uses(code, item[0])) try out.writeAll(item[1]);
    if (uses(code, "NativeMath.NumArr")) try emitNumArrHelper(out);
}
pub fn emitHelpers(out: *std.Io.Writer, code: S) WriteError!void {
    if (!uses(code, "NativeMath.")) return;
    try out.writeAll("const NativeMath = struct {\n");
    try emitStrAndArrHelpers(out, code);
    const n_i32_ops = uses(code, "NativeMath.bnot(") or uses(code, "NativeMath.band(") or uses(code, "NativeMath.bor(") or uses(code, "NativeMath.bxor(") or uses(code, "NativeMath.shl(") or uses(code, "NativeMath.shr(") or uses(code, "NativeMath.imul(");
    const n_i32 = uses(code, "NativeMath.i32Of(") or n_i32_ops;
    const n_u32 = uses(code, "NativeMath.u32Of(") or n_i32 or uses(code, "NativeMath.ushr(") or uses(code, "NativeMath.clz32(") or uses(code, "NativeMath.fromCharCode1(");
    if (n_u32) try out.writeAll("    inline fn u32Of(x: f64) u32 { if (@abs(x) < 9007199254740992.0) return @truncate(@as(u64, @bitCast(@as(i64, @intFromFloat(x))))); return @call(.never_inline, NumberBuiltin.toUint32, .{x}); }\n");
    if (n_i32) try out.writeAll("    inline fn i32Of(x: f64) i32 { return @bitCast(u32Of(x)); }\n");
    inline for (.{
        .{ "NativeMath.cond(", "    inline fn cond(b: bool) bool { return b; }\n" },
        .{ "NativeMath.truth(", "    inline fn truth(x: f64) bool { return x != 0.0 and !std.math.isNan(x); }\n" },
        .{ "NativeMath.isInteger(", "    inline fn isInteger(x: f64) bool { return std.math.isFinite(x) and @trunc(x) == x; }\n" },
        .{ "NativeMath.isSafeInteger(", "    inline fn isSafeInteger(x: f64) bool { return std.math.isFinite(x) and @trunc(x) == x and @abs(x) <= 9007199254740991.0; }\n" },
        .{ "NativeMath.pow(", "    fn pow(x: f64, y: f64) f64 { return if (std.math.isNan(y) or (@abs(x) == 1.0 and std.math.isInf(y))) std.math.nan(f64) else std.math.pow(f64, x, y); }\n" },
        .{ "NativeMath.rem(", "    fn rem(a: f64, b: f64) f64 { if (b > 0.0 and !std.math.signbit(a) and a < 9007199254740992.0 and b < 9007199254740992.0 and @trunc(a) == a and @trunc(b) == b) return @floatFromInt(@as(u64, @intFromFloat(a)) % @as(u64, @intFromFloat(b))); return @rem(a, b); }\n" },
        .{ "NativeMath.remConst(", "    fn remConst(a: f64, comptime d: u64) f64 { if (!std.math.signbit(a) and a < 9007199254740992.0 and @trunc(a) == a) return @floatFromInt(@as(u64, @intFromFloat(a)) % d); return @rem(a, @as(f64, @floatFromInt(d))); }\n" },
        .{ "NativeMath.bnot(", "    inline fn bnot(x: f64) f64 { return @floatFromInt(~i32Of(x)); }\n" },
        .{ "NativeMath.band(", "    inline fn band(a: f64, b: f64) f64 { return @floatFromInt(i32Of(a) & i32Of(b)); }\n" },
        .{ "NativeMath.bor(", "    inline fn bor(a: f64, b: f64) f64 { return @floatFromInt(i32Of(a) | i32Of(b)); }\n" },
        .{ "NativeMath.bxor(", "    inline fn bxor(a: f64, b: f64) f64 { return @floatFromInt(i32Of(a) ^ i32Of(b)); }\n" },
        .{ "NativeMath.shl(", "    inline fn shl(a: f64, b: f64) f64 { return @floatFromInt(i32Of(a) << @as(u5, @truncate(u32Of(b)))); }\n" },
        .{ "NativeMath.shr(", "    inline fn shr(a: f64, b: f64) f64 { return @floatFromInt(i32Of(a) >> @as(u5, @truncate(u32Of(b)))); }\n" },
        .{ "NativeMath.ushr(", "    inline fn ushr(a: f64, b: f64) f64 { return @floatFromInt(u32Of(a) >> @as(u5, @truncate(u32Of(b)))); }\n" },
        .{ "NativeMath.imul(", "    inline fn imul(a: f64, b: f64) f64 { return @floatFromInt(i32Of(a) *% i32Of(b)); }\n" },
        .{ "NativeMath.clz32(", "    inline fn clz32(x: f64) f64 { return @floatFromInt(@clz(u32Of(x))); }\n" },
        .{ "NativeMath.sign(", "    fn sign(x: f64) f64 { return if (x > 0.0) 1.0 else if (x < 0.0) -1.0 else x; }\n" },
        .{ "NativeMath.fround(", "    fn fround(x: f64) f64 { return if (std.math.isNan(x) or std.math.isInf(x) or x == 0.0) x else @floatCast(@as(f32, @floatCast(x))); }\n" },
        .{ "NativeMath.round(", "    fn round(x: f64) f64 { if (x >= -0.5 and x < 0.0) return -0.0; if (std.math.isNan(x) or std.math.isInf(x) or x == 0.0) return x; const low = @floor(x); return if (x - low >= 0.5) low + 1.0 else low; }\n" },
        .{ "NativeMath.min2(", "    fn min2(a: f64, b: f64) f64 { if (std.math.isNan(a) or std.math.isNan(b)) return std.math.nan(f64); if (a == 0.0 and b == 0.0) return if (std.math.signbit(a) or std.math.signbit(b)) -0.0 else 0.0; return if (a < b) a else b; }\n" },
        .{ "NativeMath.max2(", "    fn max2(a: f64, b: f64) f64 { if (std.math.isNan(a) or std.math.isNan(b)) return std.math.nan(f64); if (a == 0.0 and b == 0.0) return if (std.math.signbit(a) and std.math.signbit(b)) -0.0 else 0.0; return if (a > b) a else b; }\n" },
        .{ "NativeMath.hypot2(", "    fn hypot2(a: f64, b: f64) f64 { if (std.math.isInf(a) or std.math.isInf(b)) return std.math.inf(f64); if (std.math.isNan(a) or std.math.isNan(b)) return std.math.nan(f64); if (a == 0.0 and b == 0.0) return 0.0; return std.math.hypot(a, b); }\n" },
        .{ "NativeMath.hypotN(", "    fn hypotN(xs: []const f64) f64 { var max: f64 = 0.0; var has_nan = false; for (xs) |x| { if (std.math.isInf(x)) return std.math.inf(f64); if (std.math.isNan(x)) has_nan = true else max = @max(max, @abs(x)); } if (has_nan) return std.math.nan(f64); if (max == 0.0) return 0.0; var sum: f64 = 0.0; for (xs) |x| { const r = x / max; sum += r * r; } return max * @sqrt(sum); }\n" },
    }) |item| if (uses(code, item[0])) try out.writeAll(item[1]);
    try out.writeAll("};\n");
}
pub fn definitelyReturns(n: Json) bool {
    if (n != .array or n.array.items.len == 0) return false;
    const op = tag(n);
    const args = n.array.items[1..];
    if (is(op, "return")) return true;
    if (is(op, "block")) {
        for (args) |s| {
            if (s == .array and s.array.items.len > 0 and (is(tag(s), "stop") or is(tag(s), "next"))) return false;
            if (definitelyReturns(s)) return true;
        }
        return false;
    }
    return is(op, "if") and args.len == 3 and definitelyReturns(args[1]) and definitelyReturns(args[2]);
}
fn emitPureBranch(e: anytype, n: Json, is_bool_ret: bool) WriteError!void {
    if (is(tag(n), "block")) return emitPureStmt(e, n, is_bool_ret);
    try e.put("{\n");
    try emitPureStmt(e, n, is_bool_ret);
    try e.put("}\n");
}
fn emitPureStmt(e: anytype, n: Json, is_bool_ret: bool) WriteError!void {
    const op = tag(n);
    const args = n.array.items[1..];
    if (is(op, "init") or is(op, "set")) {
        const s: usize = @intCast(args[0].integer);
        if (e.isI32Slot(s)) {
            try e.out.print("i_{d} = ", .{s});
            try bitwise.emitI32Expr(e, args[1], true);
        } else if (e.isU32Slot(s) or e.isBit32Slot(s)) {
            try e.out.print("u_{d} = ", .{s});
            try bitwise.emitU32Expr(e, args[1], true);
        } else if (e.isBoolSlot(s)) {
            try e.out.print("b_{d} = ", .{s});
            try native.emitBoolExpr(e, args[1], true);
        } else {
            try e.out.print("n_{d} = ", .{s});
            try native.emitNumExpr(e, args[1], true);
        }
        return e.put(";\n");
    }
    if (is(op, "block")) {
        try e.put("{\n");
        for (args) |s| {
            try emitPureStmt(e, s, is_bool_ret);
            if (definitelyReturns(s)) break;
        }
        return e.put("}\n");
    }
    if (is(op, "if")) {
        try e.put("if (NativeMath.cond(");
        try native.emitBoolExpr(e, args[0], true);
        try e.put(")) ");
        try emitPureBranch(e, args[1], is_bool_ret);
        if (args.len == 3) {
            try e.put("else ");
            try emitPureBranch(e, args[2], is_bool_ret);
        }
        return;
    }
    if (is(op, "while") or is(op, "do")) {
        const has_lbl = args.len >= 3 and args[args.len - 1] == .array and is(tag(args[args.len - 1]), "loopLabels");
        const core_len = if (has_lbl) args.len - 1 else args.len;
        if (is(op, "do")) {
            e.serial += 1;
            const id = e.serial;
            try e.out.print("{{ var _do{d}: bool = true; while (_do{d}) : (_do{d} = ", .{ id, id, id });
            try native.emitBoolExpr(e, args[0], true);
            try e.put(") ");
            try emitPureBranch(e, args[1], is_bool_ret);
            return e.put("}\n");
        }
        try e.put("while (NativeMath.cond(");
        try native.emitBoolExpr(e, args[0], true);
        try e.put("))");
        if (core_len == 3) {
            try e.put(" : (");
            try emitPureBranch(e, args[2], is_bool_ret);
            try e.put(")");
        }
        return emitPureBranch(e, args[1], is_bool_ret);
    }
    if (is(op, "stop") or is(op, "next")) return e.put(if (is(op, "stop")) "break;\n" else "continue;\n");
    if (is(op, "return")) {
        try e.put("return ");
        if (is_bool_ret) try native.emitBoolExpr(e, args[0], true) else try native.emitNumExpr(e, args[0], true);
        return e.put(";\n");
    }
    if (is(op, "discard")) {
        if (args[0] == .array and is(tag(args[0]), "stepLocal")) {
            const s: usize = @intCast(at(args[0], 1).integer);
            const sign: S = if (at(args[0], 2).bool) "+" else "-";
            return if (e.isI32Slot(s)) e.out.print("i_{d} {s}= 1;\n", .{ s, sign }) else e.out.print("n_{d} {s}= 1.0;\n", .{ s, sign });
        }
        try e.put("_ = ");
        if (native.isPureBoolExpr(e, args[0])) try native.emitBoolExpr(e, args[0], true) else try native.emitNumExpr(e, args[0], true);
        return e.put(";\n");
    }
    unreachable;
}
fn usesParam(items: []const Json, idx: i64) bool {
    for (items) |item| {
        if (item != .array or item.array.items.len < 2) continue;
        if (is(tag(item), "parameter") and item.array.items[1] == .integer and item.array.items[1].integer == idx) return true;
        if (usesParam(item.array.items[1..], idx)) return true;
    }
    return false;
}
pub fn emitSlotDecls(e: anytype, slots: usize) WriteError!void {
    var has_v_slot = false;
    for (0..slots) |s| {
        if (e.isI32Slot(s)) try e.out.print("var i_{d}: i32 = 0; _ = &i_{d};\n", .{ s, s }) else if (e.isU32Slot(s) or e.isBit32Slot(s)) try e.out.print("var u_{d}: u32 = 0; _ = &u_{d};\n", .{ s, s }) else if (e.isNumSlot(s)) try e.out.print("var n_{d}: f64 = 0.0; _ = &n_{d};\n", .{ s, s }) else if (e.isBoolSlot(s)) try e.out.print("var b_{d}: bool = false; _ = &b_{d};\n", .{ s, s }) else if (e.isNumArrSlot(s)) try e.out.print("var na_{d}: NativeMath.NumArr = .{{}}; _ = &na_{d};\n", .{ s, s }) else {
            has_v_slot = true;
            if (e.isStrSlot(s)) try e.out.print("var sm_{d}: NativeMath.StrMeta = .{{}}; _ = &sm_{d};\n", .{ s, s });
        }
    }
    if (has_v_slot) try e.out.print("var vars: [{d}]V = undefined; _ = &vars;\n", .{slots});
}
pub fn emitPureFunction(e: anytype, n: Json, id: usize, is_bool: bool) WriteError!void {
    const arity: usize = @intCast(at(n, 0).integer);
    const slots: usize = @intCast(at(n, 1).integer);
    const body = at(n, 2).array.items;
    try e.out.print("\nfn jex_{s}_{d}(", .{ if (is_bool) "bool" else "num", id });
    for (0..arity) |i| try e.out.print("{s}p{d}: f64", .{ if (i != 0) ", " else "", i });
    try e.put(if (is_bool) ") bool {\n" else ") f64 {\n");
    for (0..arity) |i| if (!usesParam(body, @intCast(i))) try e.out.print("_ = p{d};\n", .{i});
    for (0..slots) |s| {
        if (e.isI32Slot(s)) try e.out.print("var i_{d}: i32 = 0; _ = &i_{d};\n", .{ s, s }) else if (e.isU32Slot(s) or e.isBit32Slot(s)) try e.out.print("var u_{d}: u32 = 0; _ = &u_{d};\n", .{ s, s }) else if (e.isBoolSlot(s)) try e.out.print("var b_{d}: bool = false; _ = &b_{d};\n", .{ s, s }) else try e.out.print("var n_{d}: f64 = 0.0; _ = &n_{d};\n", .{ s, s });
    }
    var returned = false;
    for (body) |s| {
        try emitPureStmt(e, s, is_bool);
        if (definitelyReturns(s)) {
            returned = true;
            break;
        }
    }
    if (!returned) try e.put(if (is_bool) "return false;\n" else "return std.math.nan(f64);\n");
    try e.put("}\n");
}
pub fn emitFastGuard(e: anytype, arity: usize, id: usize, is_bool: bool) WriteError!void {
    const wrap: S = if (is_bool) "boolean(jex_bool_" else "num(jex_num_";
    if (arity == 0) return e.out.print("defer frame.releaseExtra(0);\nreturn {s}{d}());\n", .{ wrap, id });
    try e.out.print("if (frame.args.len >= {d}", .{arity});
    for (0..arity) |i| try e.out.print(" and frame.args[{d}] == .num", .{i});
    try e.out.print(") {{\ndefer frame.releaseExtra({d});\nreturn {s}{d}(", .{ arity, wrap, id });
    for (0..arity) |i| try e.out.print("{s}frame.args[{d}].num", .{ if (i != 0) ", " else "", i });
    try e.put("));\n}\n");
}
pub fn emitFnHeader(e: anytype, id: usize, arity: usize, is_direct: bool) WriteError!void {
    if (!is_direct) {
        if (id == 0) try e.put("\nfn entry(") else try e.out.print("\nfn jex_fn_{d}(frame: Frame", .{id});
        return e.put(") V {\n");
    }
    try e.out.print("\nfn jex_direct_{d}(", .{id});
    for (0..arity) |i| try e.out.print("{s}p_{d}: V", .{ if (i != 0) ", " else "", i });
    try e.put(") V {\n");
}
pub fn emitDirectTrampoline(e: anytype, id: usize, arity: usize) WriteError!void {
    try e.out.print("fn jex_fn_{d}(frame: Frame) V {{ defer frame.releaseExtra({d}); return jex_direct_{d}(", .{ id, arity, id });
    for (0..arity) |i| try e.out.print("{s}Builtins.arg(frame.args, {d})", .{ if (i != 0) ", " else "", i });
    try e.put("); }\n");
}
pub fn knownNumArrSlot(e: anytype, n: Json) ?usize {
    if (e.async_mode or e.has_proxy or n != .array or n.array.items.len != 2 or !is(tag(n), "local") or at(n, 1) != .integer) return null;
    const s: usize = @intCast(at(n, 1).integer);
    return if (e.isNumArrSlot(s)) s else null;
}
pub fn isNumArrOp(e: anytype, op: S, args: []const Json) bool {
    if (e.async_mode) return false;
    if ((is(op, "get") and args.len == 2) or (is(op, "write") and args.len == 3)) return knownNumArrSlot(e, args[0]) != null;
    return is(op, "method") and args.len >= 2 and args[0] == .string and (is(args[0].string, "push") or is(args[0].string, "pop")) and knownNumArrSlot(e, args[1]) != null;
}
pub fn isNumArrPurePush(e: anytype, args: []const Json) bool {
    if (args.len < 2 or args[0] != .string or !is(args[0].string, "push") or knownNumArrSlot(e, args[1]) == null) return false;
    for (args[2..]) |a| if (!native.isProvablyNum(e, a)) return false;
    return true;
}
pub fn emitAsNum(e: anytype, n: Json) WriteError!void {
    if (native.isProvablyNum(e, n)) return native.emitNumExpr(e, n, false);
    if (try native.tryEmitCoercedNum(e, n)) return;
    try e.put("V.number(");
    try e.emit(n);
    try e.put(")");
}
fn isLocalSlot(n: Json, s: usize) bool {
    return n == .array and n.array.items.len == 2 and is(tag(n), "local") and at(n, 1) == .integer and @as(usize, @intCast(at(n, 1).integer)) == s;
}
fn emitTypedIdx(e: anytype, s: usize, idx: Json, u32_m: S, i32_m: S, f64_m: S) WriteError!void {
    const is_u32 = bitwise.isProvablyU32(e, idx, false);
    const is_i32 = !is_u32 and bitwise.isProvablyI32(e, idx, false);
    try e.out.print("na_{d}.{s}(", .{ s, if (is_u32) u32_m else if (is_i32) i32_m else f64_m });
    if (is_u32) try bitwise.emitU32Expr(e, idx, false) else if (is_i32) try bitwise.emitI32Expr(e, idx, false) else try emitAsNum(e, idx);
}
pub fn emitNumArrGet(e: anytype, s: usize, idx: Json, as_f64: bool) WriteError!void {
    if (e.dense_arr_slot == s and e.dense_idx_slot != null and isLocalSlot(idx, e.dense_idx_slot.?))
        return if (as_f64) e.out.print("_nap[@as(usize, @intCast(i_{d}))]", .{e.dense_idx_slot.?}) else e.out.print("num(_nap[@as(usize, @intCast(i_{d}))])", .{e.dense_idx_slot.?});
    if (as_f64) try emitTypedIdx(e, s, idx, "getF64U32", "getF64I32", "getF64") else try emitTypedIdx(e, s, idx, "getVU32", "getVI32", "getV");
    try e.put(")");
}
pub fn emitNumArrPush(e: anytype, s: usize, margs: []const Json) WriteError!void {
    if (margs.len == 0) return e.out.print("@as(f64, @floatFromInt(na_{d}.len))", .{s});
    if (margs.len == 1) {
        try e.out.print("na_{d}.push1(", .{s});
        try emitAsNum(e, margs[0]);
        return e.put(")");
    }
    e.serial += 1;
    const id = e.serial;
    try e.out.print("napush{d}: {{ ", .{id});
    for (margs, 0..) |arg, i| {
        try e.out.print("const _p{d}_{d}: f64 = ", .{ id, i });
        try emitAsNum(e, arg);
        try e.put("; ");
    }
    try e.out.print("break :napush{d} na_{d}.pushSlice(&.{{", .{ id, s });
    for (0..margs.len) |i| try e.out.print("{s}_p{d}_{d}", .{ if (i != 0) ", " else "", id, i });
    try e.put("}); }");
}
pub fn tryEmitNumArrCall(e: anytype, op: S, args: []const Json) WriteError!bool {
    if (!is(op, "method") or args.len < 2 or args[0] != .string) return false;
    const s = knownNumArrSlot(e, args[1]) orelse return false;
    if (is(args[0].string, "push")) {
        try e.put("num(");
        try emitNumArrPush(e, s, args[2..]);
        try e.put(")");
    } else if (is(args[0].string, "pop") and args.len == 2) try e.out.print("na_{d}.popV()", .{s}) else return false;
    return true;
}
pub fn tryEmitNumArrGetOrWrite(e: anytype, write: bool, args: []const Json) WriteError!bool {
    const s = knownNumArrSlot(e, args[0]) orelse return false;
    if (!write) {
        try emitNumArrGet(e, s, args[1], false);
        return true;
    }
    if (e.dense_arr_slot == s and e.dense_idx_slot != null and isLocalSlot(args[1], e.dense_idx_slot.?)) {
        try e.out.print("_nap[@as(usize, @intCast(i_{d}))] = ", .{e.dense_idx_slot.?});
        try emitAsNum(e, args[2]);
        try e.put(";\n");
        return true;
    }
    if (native.isProvablyNum(e, args[1]) and native.isProvablyNum(e, args[2])) {
        try emitTypedIdx(e, s, args[1], "setU32", "setI32", "setNum");
        try e.put(", ");
        try native.emitNumExpr(e, args[2], false);
        try e.put(");\n");
        return true;
    }
    e.serial += 1;
    const id = e.serial;
    try e.out.print("{{ const _nk{d}: f64 = ", .{id});
    try emitAsNum(e, args[1]);
    try e.out.print("; const _nv{d}: f64 = ", .{id});
    try emitAsNum(e, args[2]);
    try e.out.print("; na_{d}.setNum(_nk{d}, _nv{d}); }}\n", .{ s, id, id });
    return true;
}
pub fn tryEmitNumArrCoerced(e: anytype, cur: Json) WriteError!bool {
    if (cur != .array or cur.array.items.len != 3) return false;
    const op = tag(cur);
    if (is(op, "get")) if (knownNumArrSlot(e, at(cur, 1))) |s| {
        try emitNumArrGet(e, s, at(cur, 2), true);
        return true;
    };
    if (is(op, "method") and at(cur, 1) == .string and is(at(cur, 1).string, "pop")) if (knownNumArrSlot(e, at(cur, 2))) |s| {
        try e.out.print("na_{d}.popF64()", .{s});
        return true;
    };
    return false;
}
fn lenI32Slot(e: anytype, n: Json) ?usize {
    if (e.async_mode or n != .array or n.array.items.len != 3 or !is(tag(n), "get")) return null;
    const k = at(n, 2);
    if (k != .array or k.array.items.len != 2 or !is(tag(k), "str") or at(k, 1) != .string or !is(at(k, 1).string, "length")) return null;
    const b = at(n, 1);
    if (b != .array or b.array.items.len != 2 or !is(tag(b), "local") or at(b, 1) != .integer) return null;
    const s: usize = @intCast(at(b, 1).integer);
    return if (e.isNumArrSlot(s) or e.isStrSlot(s) or (!e.has_proxy and e.isArrSlot(s))) s else null;
}
fn emitLenI32Slot(e: anytype, s: usize) WriteError!void {
    if (e.isNumArrSlot(s)) return e.out.print("@as(i32, @intCast(na_{d}.len))", .{s});
    if (e.isStrSlot(s)) return e.out.print("NativeMath.strLenI32(vars[{d}], &sm_{d})", .{ s, s });
    return e.out.print("@as(i32, @intCast(vars[{d}].collection.items.len))", .{s});
}
pub fn tryEmitLenCmp(e: anytype, cmp: S, a: Json, b: Json, pure: bool) WriteError!bool {
    if (pure) return false;
    const rev = if (bitwise.isProvablyI32(e, a, false)) false else if (bitwise.isProvablyI32(e, b, false)) true else return false;
    const s = lenI32Slot(e, if (rev) a else b) orelse return false;
    try e.put("(");
    if (rev) try emitLenI32Slot(e, s) else try bitwise.emitI32Expr(e, a, false);
    try e.out.print(" {s} ", .{cmp});
    if (rev) try bitwise.emitI32Expr(e, b, false) else try emitLenI32Slot(e, s);
    try e.put(")");
    return true;
}
fn isStepInc(n: Json, s: usize) bool {
    if (n != .array or n.array.items.len == 0) return false;
    if (is(tag(n), "block") and n.array.items.len == 2) return isStepInc(at(n, 1), s);
    return is(tag(n), "discard") and n.array.items.len == 2 and at(n, 1) == .array and is(tag(at(n, 1)), "stepLocal") and at(at(n, 1), 1) == .integer and @as(usize, @intCast(at(at(n, 1), 1).integer)) == s and at(at(n, 1), 2).bool;
}
fn isSafeDenseBody(n: Json, arr_s: usize, idx_s: usize) bool {
    if (n != .array or n.array.items.len == 0) return true;
    const op = tag(n);
    const args = n.array.items[1..];
    if ((is(op, "init") or is(op, "set") or is(op, "stepLocal")) and args.len >= 1 and args[0] == .integer and @as(usize, @intCast(args[0].integer)) == idx_s) return false;
    if (is(op, "method") and args.len >= 2 and isLocalSlot(args[1], arr_s)) return false;
    if (is(op, "write") and args.len == 3 and isLocalSlot(args[0], arr_s) and !isLocalSlot(args[1], idx_s)) return false;
    for (args) |ch| if (!isSafeDenseBody(ch, arr_s, idx_s)) return false;
    return true;
}
pub fn tryEmitDenseNumArrLoop(e: anytype, cond: Json, body: Json, update: Json) WriteError!bool {
    if (e.async_mode or e.dense_arr_slot != null or cond != .array or cond.array.items.len != 3 or !is(tag(cond), "<")) return false;
    const lhs = at(cond, 1);
    if (lhs != .array or lhs.array.items.len != 2 or !is(tag(lhs), "local") or at(lhs, 1) != .integer) return false;
    const idx_s: usize = @intCast(at(lhs, 1).integer);
    if (!e.isI32Slot(idx_s)) return false;
    const arr_s = lenI32Slot(e, at(cond, 2)) orelse return false;
    if (!e.isNumArrSlot(arr_s) or !isStepInc(update, idx_s) or !isSafeDenseBody(body, arr_s, idx_s)) return false;
    try e.out.print("if (i_{d} >= 0 and na_{d}.dense_len == na_{d}.len) {{\nconst _nap = na_{d}.ptr;\nconst _nal: i32 = @intCast(na_{d}.len);\nwhile (i_{d} < _nal) : (i_{d} += 1) {{\n", .{ idx_s, arr_s, arr_s, arr_s, arr_s, idx_s, idx_s });
    e.dense_arr_slot = arr_s;
    e.dense_idx_slot = idx_s;
    try e.emit(body);
    e.dense_arr_slot = null;
    e.dense_idx_slot = null;
    try e.put("}\n} else {\nwhile(true){\nif(!");
    try e.emitCond(cond);
    try e.put(") break;\n");
    try e.emit(body);
    try e.emit(update);
    try e.put("}\n}\n");
    return true;
}
pub fn tryEmitDiscard(e: anytype, arg: Json) WriteError!bool {
    if (arg == .array and is(tag(arg), "stepLocal")) {
        const s: usize = @intCast(at(arg, 1).integer);
        const sign: S = if (at(arg, 2).bool) "+" else "-";
        if (e.isI32Slot(s) or e.isNumSlot(s)) {
            if (e.isI32Slot(s)) try e.out.print("i_{d} {s}= 1;\n", .{ s, sign }) else try e.out.print("n_{d} {s}= 1.0;\n", .{ s, sign });
            return true;
        }
    }
    if (arg == .array and is(tag(arg), "method") and arg.array.items.len == 3 and at(arg, 1) == .string and is(at(arg, 1).string, "pop")) if (knownNumArrSlot(e, at(arg, 2))) |s| {
        try e.out.print("_ = na_{d}.popF64();\n", .{s});
        return true;
    };
    const is_num = native.isProvablyNum(e, arg);
    if (!is_num and !native.isProvablyBool(e, arg)) return false;
    try e.put("_ = ");
    if (is_num) try native.emitNumExpr(e, arg, false) else try native.emitBoolExpr(e, arg, false);
    try e.put(";\n");
    return true;
}
pub fn tryEmitSlotOp(e: anytype, op: S, args: []const Json) WriteError!bool {
    if (is(op, "init") or is(op, "set")) {
        const s: usize = @intCast(args[0].integer);
        if (is(op, "init") and e.isNumArrSlot(s)) {
            try e.out.print("na_{d}.deinit();\ndefer na_{d}.deinit();\n", .{ s, s });
            for (args[1].array.items[1..]) |el| {
                try e.out.print("_ = na_{d}.push1(", .{s});
                try emitAsNum(e, el);
                try e.put(");\n");
            }
            return true;
        }
        if (!e.isNumSlot(s) and !e.isBoolSlot(s) and !e.isPrimSlot(s)) return false;
        if (e.isI32Slot(s)) {
            try e.out.print("i_{d} = ", .{s});
            try bitwise.emitI32Expr(e, args[1], false);
        } else if (e.isU32Slot(s) or e.isBit32Slot(s)) {
            try e.out.print("u_{d} = ", .{s});
            try bitwise.emitU32Expr(e, args[1], false);
        } else if (e.isNumSlot(s)) {
            try e.out.print("n_{d} = ", .{s});
            try emitAsNum(e, args[1]);
        } else if (e.isBoolSlot(s)) {
            try e.out.print("b_{d} = ", .{s});
            if (native.isProvablyBool(e, args[1])) try native.emitBoolExpr(e, args[1], false) else if (native.isFastCond(e, args[1])) try native.emitFastCond(e, args[1]) else {
                try e.put("V.truth(");
                try e.emit(args[1]);
                try e.put(")");
            }
        } else {
            try e.out.print("vars[{d}] = ", .{s});
            try e.emit(args[1]);
            if (e.isStrSlot(s)) try e.out.print("; sm_{d}.valid = false", .{s});
        }
        try e.put(";\n");
        return true;
    }
    if (is(op, "local")) {
        const s: usize = @intCast(args[0].integer);
        if (!e.isNumSlot(s) and !e.isBoolSlot(s) and !e.isPrimSlot(s)) return false;
        if (e.isI32Slot(s)) try e.out.print("num(@as(f64, @floatFromInt(i_{d})))", .{s}) else if (e.isU32Slot(s) or e.isBit32Slot(s)) try e.out.print("num(@as(f64, @floatFromInt(u_{d})))", .{s}) else if (e.isNumSlot(s)) try e.out.print("num(n_{d})", .{s}) else if (e.isBoolSlot(s)) try e.out.print("boolean(b_{d})", .{s}) else try e.out.print("vars[{d}]", .{s});
        return true;
    }
    if (is(op, "stepLocal") and e.isNumSlot(@intCast(args[0].integer))) {
        try e.put("num(");
        try native.emitNumStepLocal(e, @intCast(args[0].integer), args[1].bool, args[2].bool);
        try e.put(")");
        return true;
    }
    return false;
}
pub fn tryEmitFastMethod(e: anytype, args: []const std.json.Value) !bool {
    const t = if (args[1] == .array and args[1].array.items.len > 0) args[1].array.items[0].string else return false;
    if (!(std.mem.eql(u8, t, "local") or std.mem.eql(u8, t, "env") or std.mem.eql(u8, t, "global") or std.mem.eql(u8, t, "str"))) return false;
    const mn = args[0].string;
    if (args.len == 3 and std.mem.eql(u8, mn, "charCodeAt")) {
        const arg_t = if (args[2] == .array and args[2].array.items.len > 0) args[2].array.items[0].string else "";
        const bi = std.mem.eql(u8, arg_t, "local") or std.mem.eql(u8, arg_t, "env") or std.mem.eql(u8, arg_t, "global") or std.mem.eql(u8, arg_t, "num");
        try e.put("Builtins.charCodeAtFast(");
        try e.emitBorrowed(args[1]);
        try e.put(", ");
        if (bi) try e.emitBorrowed(args[2]) else try e.emit(args[2]);
        try e.put(if (bi) ", false)" else ", true)");
        return true;
    }
    if (args.len == 3 and std.mem.eql(u8, mn, "test")) {
        const arg_t = if (args[2] == .array and args[2].array.items.len > 0) args[2].array.items[0].string else "";
        const base_t = if (args[1] == .array and args[1].array.items.len > 0) args[1].array.items[0].string else "";
        const b_ok = std.mem.eql(u8, base_t, "local") or std.mem.eql(u8, base_t, "env") or std.mem.eql(u8, base_t, "global");
        const a_ok = std.mem.eql(u8, arg_t, "local") or std.mem.eql(u8, arg_t, "env") or std.mem.eql(u8, arg_t, "global") or std.mem.eql(u8, arg_t, "str");
        if (b_ok and a_ok) {
            try e.put("if (comptime feat.regex) RegexBuiltin.testFast(");
            try e.emitBorrowed(args[1]);
            try e.put(", ");
            try e.emitBorrowed(args[2]);
            try e.put(") else Builtins.method(\"test\", ");
            try e.emit(args[1]);
            try e.put(", &.{");
            try e.emit(args[2]);
            try e.put("})");
            return true;
        }
    }
    if (args.len == 3 and std.mem.eql(u8, mn, "push")) {
        try e.put("Builtins.pushFast(");
        try e.emitBorrowed(args[1]);
        try e.put(", ");
        try e.emit(args[2]);
        try e.put(")");
        return true;
    }
    return false;
}
