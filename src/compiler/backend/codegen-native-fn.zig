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
        for (list) |item| {
            if (item == .integer and item.integer == target) return true;
        }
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
        \\        fn initFilled(n: u32, val: f64) NumArr { if (n == 0) return .{}; const mem = allocator.alloc(f64, n) catch @panic("out of memory"); @memset(mem, val); return .{ .ptr = mem.ptr, .len = n, .dense_len = n, .cap = n }; }
        \\        fn fill(self: *NumArr, val: f64) void { if (self.len > 0) @memset(self.ptr[0..self.len], val); if (self.holes) |h| { @memset(h, 0); self.dense_len = self.len; } }
        \\        fn deinit(self: *NumArr) void { if (self.cap > 0) allocator.free(self.ptr[0..self.cap]); if (self.holes) |h| allocator.free(h); self.extra.deinit(allocator); self.* = .{}; }
        \\        fn grow(self: *NumArr, min_cap: u32) void { @branchHint(.cold); var nc: u32 = if (self.cap == 0) 8 else self.cap * 2; while (nc < min_cap) nc *= 2; const mem = allocator.alloc(f64, nc) catch @panic("out of memory"); if (self.len > 0) @memcpy(mem[0..self.len], self.ptr[0..self.len]); if (self.cap > 0) allocator.free(self.ptr[0..self.cap]); self.ptr = mem.ptr; self.cap = nc; }
        \\        inline fn isHole(self: *const NumArr, i: usize) bool { const h = self.holes orelse return false; const w = i >> 6; return w < h.len and ((h[w] >> @as(u6, @truncate(i))) & 1) != 0; }
        \\        fn clearHole(self: *NumArr, i: usize) void { if (self.holes) |h| { const w = i >> 6; if (w < h.len) h[w] &= ~(@as(u64, 1) << @as(u6, @truncate(i))); } }
        \\        fn setHoles(self: *NumArr, from: usize, to: usize) void { @branchHint(.cold); const need = (to + 63) >> 6; if (self.holes == null or self.holes.?.len < need) { const nw = @max(need, if (self.holes) |h| h.len * 2 else 4); const mem = allocator.alloc(u64, nw) catch @panic("out of memory"); @memset(mem, 0); if (self.holes) |old| { @memcpy(mem[0..old.len], old); allocator.free(old); } self.holes = mem; } self.dense_len = 0; const h = self.holes.?; var j = from; while (j < to) : (j += 1) h[j >> 6] |= (@as(u64, 1) << @as(u6, @truncate(j))); }
        \\        inline fn sameKey(a: f64, b: f64) bool { return a == b or (std.math.isNan(a) and std.math.isNan(b)); }
        \\        fn getSlow(self: *const NumArr, idx_f: f64) V { @branchHint(.cold); if (idx_f >= 0.0 and idx_f < @as(f64, @floatFromInt(self.len))) { const i: usize = @intCast(@as(i64, @intFromFloat(idx_f))); if (@as(f64, @floatFromInt(@as(i64, @intCast(i)))) == idx_f) return if (self.isHole(i)) .undef else num(self.ptr[i]); } for (self.extra.items) |it| if (sameKey(it.k, idx_f)) return num(it.v); return .undef; }
        \\        fn getF64Slow(self: *const NumArr, idx_f: f64) f64 { @branchHint(.cold); const v = self.getSlow(idx_f); return if (v.isNum()) v.asNum() else std.math.nan(f64); }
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
    if (need_sm) {
        try out.writeAll("    const StrMeta = struct { bytes: []const u8 = \"\", len: usize = 0, ascii: bool = false, fast_ascii: bool = false, valid: bool = false, fn fill(self: *StrMeta, v: V) void { const s = v.asStr(); self.bytes = s.bytes; self.ascii = String.isAscii(s); self.len = if (self.ascii) s.bytes.len else (std.unicode.calcUtf16LeLen(s.bytes) catch fail(\"invalid UTF-8\")); self.valid = true; self.fast_ascii = self.ascii; } };\n");
    }
    if (need_cc) {
        try out.writeAll("    fn utf16CodeAt(b: []const u8, target: usize) f64 { var i: usize = 0; var u: usize = 0; while (i < b.len) { const n = std.unicode.utf8ByteSequenceLength(b[i]) catch fail(\"invalid UTF-8\"); if (i + n > b.len) fail(\"invalid UTF-8\"); const cp = std.unicode.utf8Decode(b[i..][0..n]) catch fail(\"invalid UTF-8\"); i += n; if (cp <= 0xFFFF) { if (u == target) return @floatFromInt(cp); u += 1; } else { const adj = cp - 0x10000; if (u == target) return @floatFromInt(0xD800 + (adj >> 10)); if (u + 1 == target) return @floatFromInt(0xDC00 + (adj & 0x3FF)); u += 2; } } return std.math.nan(f64); }\n");
    }
    const need_agf = uses(code, "NativeMath.arrGetF64Num(");
    if (need_agf or uses(code, "NativeMath.arrGetNum(")) {
        try out.writeAll("    inline fn arrGetNum(v: V, idx_f: f64) V { const c = v.asCol(); if (idx_f >= 0.0 and idx_f < @as(f64, @floatFromInt(c.items.len))) { const i: usize = @intFromFloat(idx_f); if (@as(f64, @floatFromInt(i)) == idx_f) { const it = c.items[i]; return if (it.isNum() or it.isBool() or it.isNil() or it.isUndef()) it else it.read(); } } if (idx_f >= 0.0 and idx_f < 4294967295.0 and @trunc(idx_f) == idx_f and c.props == null) return .undef; return @call(.never_inline, ShapeTable.getNumSlow, .{ v, idx_f }); }\n");
    }
    if (uses(code, "NativeMath.arrSetNum(") or uses(code, "NativeMath.arrSetI32(") or uses(code, "NativeMath.arrSetU32(")) {
        try out.writeAll("    inline fn arrSetAt(v: V, c: *Collection, i: usize, idx_f: f64, val: V) void { if (!val.isCol() and !val.isCall()) { const dst = &c.items[i]; if (!dst.*.isNum() and (dst.*.isStr() or dst.*.isCol() or dst.*.isCall())) @call(.never_inline, V.drop, .{dst.*}); dst.* = val; return; } if (comptime use_arc) { if (val.isCol() and c.refs == 1 and !c.has_weak and val.asCol().id != c.id) { c.items[i].replace(val); return; } } @call(.never_inline, ShapeTable.setNumSlow, .{ v, idx_f, val }); }\n");
    }
    inline for (.{
        .{ "NativeMath.strLen(", "    inline fn strLen(v: V) f64 { if (!v.isStr()) return std.math.nan(f64); const b = v.asStr().bytes; return @floatFromInt(if (String.isAscii(v.asStr())) b.len else (std.unicode.calcUtf16LeLen(b) catch fail(\"invalid UTF-8\"))); }\n" },
        .{ "NativeMath.strLenCached(", "    inline fn strLenCached(v: V, m: *StrMeta) f64 { if (!m.valid) m.fill(v); return @floatFromInt(m.len); }\n" },
        .{ "NativeMath.strLenI32(", "    inline fn strLenI32(v: V, m: *StrMeta) i32 { if (!m.valid) m.fill(v); return @intCast(m.len); }\n" },
        .{ "NativeMath.strCharCodeAt(", "    inline fn strCharCodeAt(v: V, idx_f: f64) f64 { const b = v.asStr().bytes; const n = if (idx_f >= 0.0 and idx_f < @as(f64, @floatFromInt(b.len))) idx_f else if (std.math.isNan(idx_f) or (idx_f > -1.0 and idx_f < 0.0)) 0.0 else return std.math.nan(f64); if (b.len == 0) return std.math.nan(f64); const i: usize = @intFromFloat(n); return if (String.isAscii(v.asStr())) @floatFromInt(b[i]) else @call(.never_inline, utf16CodeAt, .{ b, i }); }\n" },
        .{ "NativeMath.strCharCodeAtCached(", "    inline fn strCharCodeAtCached(v: V, m: *StrMeta, idx_f: f64) f64 { if (!m.valid) m.fill(v); const n = if (idx_f >= 0.0 and idx_f < @as(f64, @floatFromInt(m.len))) idx_f else if (std.math.isNan(idx_f) or (idx_f > -1.0 and idx_f < 0.0)) 0.0 else return std.math.nan(f64); if (m.len == 0) return std.math.nan(f64); const i: usize = @intFromFloat(n); return if (m.ascii) @floatFromInt(m.bytes[i]) else @call(.never_inline, utf16CodeAt, .{ m.bytes, i }); }\n" },
        .{ "NativeMath.strCharCodeAtI32(", "    inline fn strCharCodeAtI32(v: V, m: *StrMeta, idx: i32) f64 { const u: u32 = @bitCast(idx); if (m.fast_ascii) { if (u >= m.bytes.len) return std.math.nan(f64); return @floatFromInt(m.bytes[u]); } if (!m.valid) m.fill(v); if (u >= m.len) return std.math.nan(f64); return if (m.ascii) @floatFromInt(m.bytes[u]) else @call(.never_inline, utf16CodeAt, .{ m.bytes, u }); }\n" },
        .{ "NativeMath.strCharCodeAtU32(", "    inline fn strCharCodeAtU32(v: V, m: *StrMeta, idx: u32) f64 { if (m.fast_ascii) { if (idx >= m.bytes.len) return std.math.nan(f64); return @floatFromInt(m.bytes[idx]); } if (!m.valid) m.fill(v); if (idx >= m.len) return std.math.nan(f64); return if (m.ascii) @floatFromInt(m.bytes[idx]) else @call(.never_inline, utf16CodeAt, .{ m.bytes, idx }); }\n" },
        .{ "NativeMath.fromCharCode1(", "    inline fn fromCharCode1(x: f64) V { const c: u16 = @truncate(u32Of(x)); return if (c < 128) str(ascii_chars[c..][0..1]) else @call(.never_inline, Builtins.fromUnits, .{@as([]const u16, &[_]u16{c})}); }\n" },
        .{ "NativeMath.arrLen(", "    inline fn arrLen(v: V) f64 { return if (v.isCol() and v.asCol().kind == .array) @floatFromInt(v.asCol().items.len) else std.math.nan(f64); }\n" },
        .{ "NativeMath.arrGetI32(", "    inline fn arrGetI32(v: V, idx: i32) V { const c = v.asCol(); const u: u32 = @bitCast(idx); if (u < c.items.len) { const it = c.items[u]; return if (it.isNum() or it.isBool() or it.isNil() or it.isUndef()) it else it.read(); } if (idx >= 0 and c.props == null) return .undef; return @call(.never_inline, ShapeTable.getNumSlow, .{ v, @as(f64, @floatFromInt(idx)) }); }\n" },
        .{ "NativeMath.arrGetU32(", "    inline fn arrGetU32(v: V, idx: u32) V { const c = v.asCol(); if (idx < c.items.len) { const it = c.items[idx]; return if (it.isNum() or it.isBool() or it.isNil() or it.isUndef()) it else it.read(); } if (idx < 4294967295 and c.props == null) return .undef; return @call(.never_inline, ShapeTable.getNumSlow, .{ v, @as(f64, @floatFromInt(idx)) }); }\n" },
        .{ "NativeMath.arrGetF64Num(", "    inline fn arrGetF64Num(v: V, idx_f: f64) f64 { const c = v.asCol(); if (idx_f >= 0.0 and idx_f < @as(f64, @floatFromInt(c.items.len))) { const i: usize = @intFromFloat(idx_f); if (@as(f64, @floatFromInt(i)) == idx_f) { const it = c.items[i]; return if (it.isNum()) it.asNum() else @call(.never_inline, V.number, .{it.read()}); } } return @call(.never_inline, V.number, .{arrGetNum(v, idx_f)}); }\n" },
        .{ "NativeMath.arrSetNum(", "    inline fn arrSetNum(v: V, idx_f: f64, val: V) void { if (!use_arc) @compileError(\"property writes require ARC\"); const c = v.asCol(); if (!c.is_frozen and c.class_id == null and idx_f >= 0.0 and idx_f <= @as(f64, @floatFromInt(c.items.len))) { const i: usize = @intFromFloat(idx_f); if (@as(f64, @floatFromInt(i)) == idx_f) { if (i < c.items.len) { arrSetAt(v, c, i, idx_f, val); return; } if (c.is_extensible and i < 1_048_576 and !val.isCol() and !val.isCall()) { c.pushItem(val); return; } } } @call(.never_inline, ShapeTable.setNumSlow, .{ v, idx_f, val }); }\n" },
        .{ "NativeMath.arrSetI32(", "    inline fn arrSetI32(v: V, idx: i32, val: V) void { if (!use_arc) @compileError(\"property writes require ARC\"); const c = v.asCol(); if (!c.is_frozen and c.class_id == null and idx >= 0) { const i: usize = @intCast(idx); if (i < c.items.len) { arrSetAt(v, c, i, @floatFromInt(idx), val); return; } if (i == c.items.len and c.is_extensible and i < 1_048_576 and !val.isCol() and !val.isCall()) { c.pushItem(val); return; } } @call(.never_inline, ShapeTable.setNumSlow, .{ v, @as(f64, @floatFromInt(idx)), val }); }\n" },
        .{ "NativeMath.arrSetU32(", "    inline fn arrSetU32(v: V, idx: u32, val: V) void { if (!use_arc) @compileError(\"property writes require ARC\"); const c = v.asCol(); if (!c.is_frozen and c.class_id == null) { if (idx < c.items.len) { arrSetAt(v, c, idx, @floatFromInt(idx), val); return; } if (idx == c.items.len and c.is_extensible and idx < 1_048_576 and !val.isCol() and !val.isCall()) { c.pushItem(val); return; } } @call(.never_inline, ShapeTable.setNumSlow, .{ v, @as(f64, @floatFromInt(idx)), val }); }\n" },
        .{ "NativeMath.arrPush1(", "    inline fn arrPush1(v: V, val: V) V { const c = v.asCol(); if (c.props == null and !c.is_frozen and c.is_extensible and c.class_id == null) { if (comptime @hasDecl(feat, \"strict_acyclic\") and feat.strict_acyclic) { if (val.isCol() or val.isCall()) CollectionOps.checkCycle(c, val); } c.pushItem(val); return num(@floatFromInt(c.items.len)); } return @call(.never_inline, Builtins.method, .{ \"push\", v.read(), @as([]const V, &.{val}) }); }\n" },
        .{ "NativeMath.arrPop(", "    inline fn arrPop(v: V) V { const c = v.asCol(); if (c.props == null and !c.is_frozen and !c.is_sealed and c.class_id == null) { if (c.items.len == 0) return .undef; const last = c.items[c.items.len - 1]; c.items = c.items.ptr[0 .. c.items.len - 1]; return last; } return @call(.never_inline, Builtins.method, .{ \"pop\", v.read(), @as([]const V, &.{}) }); }\n" },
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
    if (n_u32) {
        try out.writeAll("    inline fn u32Of(x: f64) u32 { if (@abs(x) < 9007199254740992.0) return @truncate(@as(u64, @bitCast(@as(i64, @intFromFloat(x))))); return @call(.never_inline, NumberBuiltin.toUint32, .{x}); }\n");
    }
    if (n_i32) {
        try out.writeAll("    inline fn i32Of(x: f64) i32 { return @bitCast(u32Of(x)); }\n");
    }
    inline for (.{
        .{ "NativeMath.cond(", "    inline fn cond(b: bool) bool { return b; }\n" },
        .{ "NativeMath.truth(", "    inline fn truth(x: f64) bool { return x != 0.0 and !std.math.isNan(x); }\n" },
        .{ "NativeMath.isInteger(", "    inline fn isInteger(x: f64) bool { return std.math.isFinite(x) and @trunc(x) == x; }\n" },
        .{ "NativeMath.isSafeInteger(", "    inline fn isSafeInteger(x: f64) bool { return std.math.isFinite(x) and @trunc(x) == x and @abs(x) <= 9007199254740991.0; }\n" },
        .{ "NativeMath.pow(", "    fn pow(x: f64, y: f64) f64 { return if (std.math.isNan(y) or (@abs(x) == 1.0 and std.math.isInf(y))) std.math.nan(f64) else std.math.pow(f64, x, y); }\n" },
        .{ "NativeMath.rem(", "    fn rem(a: f64, b: f64) f64 { if (b > 0.0 and !std.math.signbit(a) and a < 9007199254740992.0 and b < 9007199254740992.0 and @trunc(a) == a and @trunc(b) == b) return @floatFromInt(@as(u64, @intFromFloat(a)) % @as(u64, @intFromFloat(b))); return @rem(a, b); }\n" },
        .{ "NativeMath.remConst(", "    inline fn remConst(a: f64, comptime d: u64) f64 { if (!std.math.signbit(a) and a < 9007199254740992.0 and @trunc(a) == a) return @floatFromInt(@as(u64, @intFromFloat(a)) % d); return @rem(a, @as(f64, @floatFromInt(d))); }\n" },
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
            if (s == .array and s.array.items.len > 0 and (is(tag(s), "stop") or is(tag(s), "next"))) {
                return false;
            }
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
        if (core_len == 3 and try @import("codegen-simd-mandel.zig").tryEmitPureWhile(e, args[0], args[1], args[2])) return;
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
    if (is(op, "stop") or is(op, "next")) {
        return e.put(if (is(op, "stop")) "break;\n" else "continue;\n");
    }
    if (is(op, "return")) {
        try e.put("return ");
        if (is_bool_ret) {
            try native.emitBoolExpr(e, args[0], true);
        } else {
            try native.emitNumExpr(e, args[0], true);
        }
        return e.put(";\n");
    }
    if (is(op, "discard")) {
        if (args[0] == .array and is(tag(args[0]), "stepLocal")) {
            const s: usize = @intCast(at(args[0], 1).integer);
            const sign: S = if (at(args[0], 2).bool) "+" else "-";
            return if (e.isI32Slot(s)) e.out.print("i_{d} {s}= 1;\n", .{ s, sign }) else e.out.print("n_{d} {s}= 1.0;\n", .{ s, sign });
        }
        try e.put("_ = ");
        if (native.isPureBoolExpr(e, args[0])) {
            try native.emitBoolExpr(e, args[0], true);
        } else {
            try native.emitNumExpr(e, args[0], true);
        }
        return e.put(";\n");
    }
    unreachable;
}

fn usesParam(items: []const Json, idx: i64) bool {
    for (items) |item| {
        if (item != .array or item.array.items.len < 2) continue;
        if (is(tag(item), "parameter") and item.array.items[1] == .integer and item.array.items[1].integer == idx) {
            return true;
        }
        if (usesParam(item.array.items[1..], idx)) return true;
    }
    return false;
}

pub fn emitSlotDecls(e: anytype, slots: usize) WriteError!void {
    var has_v_slot = false;
    for (0..slots) |s| {
        if (e.isI32Slot(s)) try e.out.print("var i_{d}: i32 = 0; _ = &i_{d};\n", .{ s, s }) else if (e.isU32Slot(s) or e.isBit32Slot(s)) try e.out.print("var u_{d}: u32 = 0; _ = &u_{d};\n", .{ s, s }) else if (e.isNumSlot(s)) try e.out.print("var n_{d}: f64 = 0.0; _ = &n_{d};\n", .{ s, s }) else if (e.isBoolSlot(s)) try e.out.print("var b_{d}: bool = false; _ = &b_{d};\n", .{ s, s }) else if (e.isNumArrSlot(s)) try e.out.print("var na_{d}: NativeMath.NumArr = .{{}}; _ = &na_{d};\n", .{ s, s }) else {
            has_v_slot = true;
            if (e.isStrSlot(s)) {
                try e.out.print("var sm_{d}: NativeMath.StrMeta = .{{}}; _ = &sm_{d};\n", .{ s, s });
            }
        }
    }
    if (has_v_slot) try e.out.print("var vars: [{d}]V = undefined; _ = &vars;\n", .{slots});
}

fn isParamRef(n: Json, alias: ?usize) bool {
    if (n != .array or n.array.items.len != 2) return false;
    if (is(tag(n), "parameter")) return at(n, 1) == .integer and at(n, 1).integer == 0;
    return if (alias) |a| is(tag(n), "local") and at(n, 1) == .integer and at(n, 1).integer == @as(i64, @intCast(a)) else false;
}

fn smallInt(n: Json) ?i64 {
    return if (n == .array and n.array.items.len == 2 and is(tag(n), "num") and at(n, 1) == .integer and @abs(at(n, 1).integer) <= 16) at(n, 1).integer else null;
}

fn paramSubK(n: Json, alias: ?usize) ?i64 {
    return if (n == .array and n.array.items.len == 3 and is(tag(n), "-") and isParamRef(at(n, 1), alias)) (if (smallInt(at(n, 2))) |k| (if (k >= 1) k else null) else null) else null;
}

fn isSimplePureExpr(n: Json, alias: ?usize) bool {
    if (n != .array or n.array.items.len == 0) return false;
    const op = tag(n);
    const args = n.array.items[1..];
    if (isParamRef(n, alias)) return true;
    if (is(op, "num")) return args.len == 1 and (args[0] == .integer or args[0] == .float);
    return args.len == 2 and (is(op, "+") or is(op, "-") or is(op, "*") or is(op, "<") or is(op, "<=") or is(op, ">") or is(op, ">=") or is(op, "===") or is(op, "==") or is(op, "!==") or is(op, "!=")) and isSimplePureExpr(args[0], alias) and isSimplePureExpr(args[1], alias);
}

fn emitSimplePureExpr(out: *std.Io.Writer, n: Json, alias: ?usize) WriteError!void {
    const op = tag(n);
    const args = n.array.items[1..];
    if (isParamRef(n, alias)) return out.writeAll("_p0");
    if (is(op, "num")) return if (args[0] == .integer) out.print("@as(f64, {d}.0)", .{args[0].integer}) else out.print("@as(f64, {d})", .{args[0].float});
    const zop: S = if (is(op, "===") or is(op, "==")) "==" else if (is(op, "!==") or is(op, "!=")) "!=" else op;
    try out.writeAll("(");
    try emitSimplePureExpr(out, args[0], alias);
    try out.print(" {s} ", .{zop});
    try emitSimplePureExpr(out, args[1], alias);
    try out.writeAll(")");
}

fn unwrapRet(n: Json) ?Json {
    if (n != .array or n.array.items.len == 0) return null;
    if (is(tag(n), "return") and n.array.items.len == 2) return at(n, 1);
    return if (is(tag(n), "block") and n.array.items.len == 2) unwrapRet(at(n, 1)) else null;
}

fn isSelfCall1(n: Json, id: usize) ?Json {
    return if (n == .array and n.array.items.len == 3 and is(tag(n), "call") and at(n, 1) == .integer and at(n, 1).integer == @as(i64, @intCast(id))) at(n, 2) else null;
}

fn tryEmitSelfRecSumLoop(e: anytype, body_in: []const Json, slots: usize, id: usize) WriteError!bool {
    var alias: ?usize = null;
    var body = body_in;
    if (slots == 1 and body_in.len >= 2 and body_in[0] == .array and body_in[0].array.items.len == 3 and is(tag(body_in[0]), "init") and at(body_in[0], 1) == .integer and at(body_in[0], 1).integer == 0 and isParamRef(at(body_in[0], 2), null)) {
        alias = 0;
        body = body_in[1..];
    } else if (slots != 0) return false;
    const cond: Json = if (body.len >= 1 and body[0] == .array and is(tag(body[0]), "if")) at(body[0], 1) else return false;
    const base = if (body.len == 2 and body[0].array.items.len == 3) unwrapRet(at(body[0], 2)) orelse return false else if (body.len == 1 and body[0].array.items.len == 4) unwrapRet(at(body[0], 2)) orelse return false else return false;
    const rec = if (body.len == 2) unwrapRet(body[1]) orelse return false else unwrapRet(at(body[0], 3)) orelse return false;
    if (rec != .array or rec.array.items.len != 3 or !is(tag(rec), "+")) return false;
    const e1 = isSelfCall1(at(rec, 1), id) orelse return false;
    const e2 = isSelfCall1(at(rec, 2), id) orelse return false;
    if (!isSimplePureExpr(cond, alias) or !isSimplePureExpr(base, alias) or !isSimplePureExpr(e1, alias) or !isSimplePureExpr(e2, alias)) return false;
    if ((is(tag(cond), "<") or is(tag(cond), "<=")) and cond.array.items.len == 3 and isParamRef(at(cond, 1), alias)) {
        if (smallInt(at(cond, 2))) |lim| {
            const c1 = paramSubK(e1, alias) orelse 0;
            const c2 = paramSubK(e2, alias) orelse 0;
            const bp = isParamRef(base, alias);
            const bk = smallInt(base);
            if (lim >= 0 and lim <= 10 and c1 >= 1 and c2 >= 1 and (bp or bk != null)) {
                try e.out.print("if (p0 >= 0.0 and p0 <= 45.0 and @trunc(p0) == p0) {{\nconst _I = struct {{ fn f(x0: i64) i64 {{ var _x = x0; var _a: i64 = 0; while (true) {{ if (_x {s} {d}) return _a + ", .{ tag(cond), lim });
                if (bp) try e.put("_x") else try e.out.print("{d}", .{bk.?});
                try e.out.print("; const _nx = _x - {d}; _a += f(_x - {d}); _x = _nx; }} }} }};\nreturn @floatFromInt(_I.f(@intFromFloat(p0)));\n}}\n", .{ c1, c2 });
            }
        }
    }
    try e.put("var _p0: f64 = p0;\nvar _acc: f64 = 0.0;\nwhile (true) {\nif (NativeMath.cond(");
    try emitSimplePureExpr(e.out, cond, alias);
    try e.put(")) return _acc + ");
    try emitSimplePureExpr(e.out, base, alias);
    try e.put(";\nconst _next: f64 = ");
    try emitSimplePureExpr(e.out, e1, alias);
    try e.out.print(";\n_acc += jex_num_{d}(", .{id});
    try emitSimplePureExpr(e.out, e2, alias);
    try e.put(");\n_p0 = _next;\n}\n");
    return true;
}

pub fn emitPureFunction(e: anytype, n: Json, id: usize, is_bool: bool) WriteError!void {
    const arity: usize = @intCast(at(n, 0).integer);
    const slots: usize = @intCast(at(n, 1).integer);
    const body = at(n, 2).array.items;
    try e.out.print("\nfn jex_{s}_{d}(", .{ if (is_bool) "bool" else "num", id });
    for (0..arity) |i| try e.out.print("{s}p{d}: f64", .{ if (i != 0) ", " else "", i });
    try e.put(if (is_bool) ") align(32) bool {\n" else ") align(32) f64 {\n");
    for (0..arity) |i| {
        if (!usesParam(body, @intCast(i))) try e.out.print("_ = p{d};\n", .{i});
    }
    for (0..slots) |s| {
        if (e.isI32Slot(s)) {
            try e.out.print("var i_{d}: i32 = 0; _ = &i_{d};\n", .{ s, s });
        } else if (e.isU32Slot(s) or e.isBit32Slot(s)) try e.out.print("var u_{d}: u32 = 0; _ = &u_{d};\n", .{ s, s }) else if (e.isBoolSlot(s)) try e.out.print("var b_{d}: bool = false; _ = &b_{d};\n", .{ s, s }) else try e.out.print("var n_{d}: f64 = 0.0; _ = &n_{d};\n", .{ s, s });
    }
    if (!is_bool and arity == 1 and slots <= 1 and try tryEmitSelfRecSumLoop(e, body, slots, id)) {
        try e.put("}\n");
        return;
    }
    var returned = false;
    for (body) |s| {
        try emitPureStmt(e, s, is_bool);
        if (definitelyReturns(s)) {
            returned = true;
            break;
        }
    }
    if (!returned) {
        try e.put(if (is_bool) "return false;\n" else "return std.math.nan(f64);\n");
    }
    try e.put("}\n");
}

pub fn emitFastGuard(e: anytype, arity: usize, id: usize, is_bool: bool) WriteError!void {
    const wrap: S = if (is_bool) "boolean(jex_bool_" else "num(jex_num_";
    if (arity == 0) {
        return e.out.print("defer frame.releaseExtra(0);\nreturn {s}{d}());\n", .{ wrap, id });
    }
    try e.out.print("if (frame.args.len >= {d}", .{arity});
    for (0..arity) |i| try e.out.print(" and frame.args[{d}].isNum()", .{i});
    try e.out.print(") {{\ndefer frame.releaseExtra({d});\nreturn {s}{d}(", .{ arity, wrap, id });
    for (0..arity) |i| {
        try e.out.print("{s}frame.args[{d}].asNum()", .{ if (i != 0) ", " else "", i });
    }

    try e.put("));\n}\n");
}

pub fn emitFnHeader(e: anytype, id: usize, arity: usize, is_direct: bool) WriteError!void {
    if (!is_direct) {
        if (id == 0) {
            try e.put("\nfn entry(");
        } else {
            try e.out.print("\nfn jex_fn_{d}(frame: Frame", .{id});
        }

        return e.put(") V {\n");
    }

    try e.out.print("\nfn jex_direct_{d}(", .{id});
    for (0..arity) |i| try e.out.print("{s}p_{d}: V", .{ if (i != 0) ", " else "", i });
    try e.put(") V {\n");
}

pub fn emitDirectTrampoline(e: anytype, id: usize, arity: usize) WriteError!void {
    try e.out.print("fn jex_fn_{d}(frame: Frame) V {{ defer frame.releaseExtra({d}); return jex_direct_{d}(", .{ id, arity, id });
    for (0..arity) |i| {
        try e.out.print("{s}Builtins.arg(frame.args, {d})", .{ if (i != 0) ", " else "", i });
    }

    try e.put("); }\n");
}

const native_arr = @import("codegen-native-arr.zig");
pub const knownNumArrSlot = native_arr.knownNumArrSlot;
pub const isNumArrOp = native_arr.isNumArrOp;
pub const isNumArrPurePush = native_arr.isNumArrPurePush;
pub const emitAsNum = native_arr.emitAsNum;
pub const emitNumArrGet = native_arr.emitNumArrGet;
pub const emitNumArrPush = native_arr.emitNumArrPush;
pub const tryEmitNumArrCall = native_arr.tryEmitNumArrCall;
pub const tryEmitNumArrGetOrWrite = native_arr.tryEmitNumArrGetOrWrite;
pub const tryEmitNumArrCoerced = native_arr.tryEmitNumArrCoerced;
pub const tryEmitLenCmp = native_arr.tryEmitLenCmp;
pub const tryEmitDenseNumArrLoop = native_arr.tryEmitDenseNumArrLoop;
pub const tryEmitDiscard = native_arr.tryEmitDiscard;
pub const tryEmitSlotOp = native_arr.tryEmitSlotOp;
pub const tryEmitFastMethod = native_arr.tryEmitFastMethod;
