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

pub const NativeMeta = struct {
    num_fns: []const Json = &.{},
    bool_fns: []const Json = &.{},
    num_slots: []const Json = &.{},
    bool_slots: []const Json = &.{},
    prim_slots: []const Json = &.{},
    i32_slots: []const Json = &.{},
    u32_slots: []const Json = &.{},
    bit32_slots: []const Json = &.{},
    str_slots: []const Json = &.{},
    arr_slots: []const Json = &.{},

    fn getArr(o: std.json.ObjectMap, key: S) []const Json {
        return if (o.get(key)) |v| (if (v == .array) v.array.items else &.{}) else &.{};
    }
    pub fn fromJson(ir: Json) NativeMeta {
        const mv = ir.object.get("nativeMeta") orelse return .{};
        if (mv != .object) return .{};
        const o = mv.object;
        return .{
            .num_fns = getArr(o, "numFns"),
            .bool_fns = getArr(o, "boolFns"),
            .num_slots = getArr(o, "numSlots"),
            .bool_slots = getArr(o, "boolSlots"),
            .prim_slots = getArr(o, "primSlots"),
            .i32_slots = getArr(o, "i32Slots"),
            .u32_slots = getArr(o, "u32Slots"),
            .bit32_slots = getArr(o, "bit32Slots"),
            .str_slots = getArr(o, "strSlots"),
            .arr_slots = getArr(o, "arrSlots"),
        };
    }
    fn hasInt(list: []const Json, val: usize) bool {
        const target: i64 = @intCast(val);
        for (list) |item| if (item == .integer and item.integer == target) return true;
        return false;
    }
    fn hasSlot(table: []const Json, fn_id: usize, slot: usize) bool {
        return fn_id < table.len and table[fn_id] == .array and hasInt(table[fn_id].array.items, slot);
    }
    pub fn hasNumFn(self: NativeMeta, id: usize) bool {
        return id != 0 and hasInt(self.num_fns, id);
    }
    pub fn hasBoolFn(self: NativeMeta, id: usize) bool {
        return id != 0 and hasInt(self.bool_fns, id);
    }
    pub fn hasNumSlot(self: NativeMeta, fn_id: usize, slot: usize) bool {
        return hasSlot(self.num_slots, fn_id, slot);
    }
    pub fn hasBoolSlot(self: NativeMeta, fn_id: usize, slot: usize) bool {
        return hasSlot(self.bool_slots, fn_id, slot);
    }
    pub fn hasPrimSlot(self: NativeMeta, fn_id: usize, slot: usize) bool {
        return hasSlot(self.prim_slots, fn_id, slot);
    }
    pub fn hasI32Slot(self: NativeMeta, fn_id: usize, slot: usize) bool {
        return hasSlot(self.i32_slots, fn_id, slot);
    }
    pub fn hasU32Slot(self: NativeMeta, fn_id: usize, slot: usize) bool {
        return hasSlot(self.u32_slots, fn_id, slot);
    }
    pub fn hasBit32Slot(self: NativeMeta, fn_id: usize, slot: usize) bool {
        return hasSlot(self.bit32_slots, fn_id, slot);
    }
    pub fn hasStrSlot(self: NativeMeta, fn_id: usize, slot: usize) bool {
        return hasSlot(self.str_slots, fn_id, slot);
    }
    pub fn hasArrSlot(self: NativeMeta, fn_id: usize, slot: usize) bool {
        return hasSlot(self.arr_slots, fn_id, slot);
    }
};

pub fn emitHelpers(out: *std.Io.Writer) WriteError!void {
    try out.writeAll(
        \\const NativeMath = struct {
        \\    inline fn cond(b: bool) bool { return b; }
        \\    inline fn truth(x: f64) bool { return x != 0.0 and !std.math.isNan(x); }
        \\    inline fn isInteger(x: f64) bool { return std.math.isFinite(x) and @trunc(x) == x; }
        \\    inline fn isSafeInteger(x: f64) bool { return std.math.isFinite(x) and @trunc(x) == x and @abs(x) <= 9007199254740991.0; }
        \\    inline fn strLen(v: V) f64 { if (v != .str) return std.math.nan(f64); const b = v.str.bytes; return @floatFromInt(if (Builtins.isAscii(b)) b.len else (std.unicode.calcUtf16LeLen(b) catch fail("invalid UTF-8"))); }
        \\    const StrMeta = struct { len: usize = 0, ascii: bool = false, valid: bool = false, fn fill(self: *StrMeta, b: []const u8) void { self.ascii = Builtins.isAscii(b); self.len = if (self.ascii) b.len else (std.unicode.calcUtf16LeLen(b) catch fail("invalid UTF-8")); self.valid = true; } };
        \\    inline fn strLenCached(v: V, m: *StrMeta) f64 { if (!m.valid) m.fill(v.str.bytes); return @floatFromInt(m.len); }
        \\    fn utf16CodeAt(b: []const u8, target: usize) f64 { var i: usize = 0; var u: usize = 0; while (i < b.len) { const n = std.unicode.utf8ByteSequenceLength(b[i]) catch fail("invalid UTF-8"); if (i + n > b.len) fail("invalid UTF-8"); const cp = std.unicode.utf8Decode(b[i..][0..n]) catch fail("invalid UTF-8"); i += n; if (cp <= 0xFFFF) { if (u == target) return @floatFromInt(cp); u += 1; } else { const adj = cp - 0x10000; if (u == target) return @floatFromInt(0xD800 + (adj >> 10)); if (u + 1 == target) return @floatFromInt(0xDC00 + (adj & 0x3FF)); u += 2; } } return std.math.nan(f64); }
        \\    inline fn strCharCodeAt(v: V, idx_f: f64) f64 { const b = v.str.bytes; const n = if (std.math.isNan(idx_f)) 0.0 else @trunc(idx_f); if (n < 0.0 or n >= @as(f64, @floatFromInt(b.len))) return std.math.nan(f64); const i: usize = @intFromFloat(n); return if (Builtins.isAscii(b)) @floatFromInt(b[i]) else @call(.never_inline, utf16CodeAt, .{ b, i }); }
        \\    inline fn strCharCodeAtCached(v: V, m: *StrMeta, idx_f: f64) f64 { if (!m.valid) m.fill(v.str.bytes); const n = if (idx_f >= 0.0 and idx_f < @as(f64, @floatFromInt(m.len))) idx_f else if (std.math.isNan(idx_f) or (idx_f > -1.0 and idx_f < 0.0)) 0.0 else return std.math.nan(f64); if (m.len == 0) return std.math.nan(f64); const i: usize = @intFromFloat(n); return if (m.ascii) @floatFromInt(v.str.bytes[i]) else @call(.never_inline, utf16CodeAt, .{ v.str.bytes, i }); }
        \\    inline fn strCharCodeAtI32(v: V, m: *StrMeta, idx: i32) f64 { if (!m.valid) m.fill(v.str.bytes); if (idx < 0) return std.math.nan(f64); const i: usize = @intCast(idx); if (i >= m.len) return std.math.nan(f64); return if (m.ascii) @floatFromInt(v.str.bytes[i]) else @call(.never_inline, utf16CodeAt, .{ v.str.bytes, i }); }
        \\    inline fn strCharCodeAtU32(v: V, m: *StrMeta, idx: u32) f64 { if (!m.valid) m.fill(v.str.bytes); if (idx >= m.len) return std.math.nan(f64); return if (m.ascii) @floatFromInt(v.str.bytes[idx]) else @call(.never_inline, utf16CodeAt, .{ v.str.bytes, idx }); }
        \\    inline fn fromCharCode1(x: f64) V { const c: u16 = @truncate(u32Of(x)); return if (c < 128) str(ascii_chars[c..][0..1]) else @call(.never_inline, Builtins.fromUnits, .{@as([]const u16, &[_]u16{c})}); }
        \\    inline fn arrLen(v: V) f64 { return if (v == .collection and v.collection.kind == .array) @floatFromInt(v.collection.items.len) else std.math.nan(f64); }
        \\    inline fn arrGetNum(v: V, idx_f: f64) V { const c = v.collection; if (idx_f >= 0.0 and idx_f < @as(f64, @floatFromInt(c.items.len))) { const i: usize = @intFromFloat(idx_f); if (@as(f64, @floatFromInt(i)) == idx_f) { const it = c.items[i]; return if (it == .num or it == .boolean or it == .nil or it == .undef) it else it.read(); } } if (idx_f >= 0.0 and idx_f < 4294967295.0 and @trunc(idx_f) == idx_f and c.props == null) return .undef; return @call(.never_inline, ShapeTable.getNumSlow, .{ v, idx_f }); }
        \\    inline fn arrGetI32(v: V, idx: i32) V { const c = v.collection; if (idx >= 0) { const i: usize = @intCast(idx); if (i < c.items.len) { const it = c.items[i]; return if (it == .num or it == .boolean or it == .nil or it == .undef) it else it.read(); } if (c.props == null) return .undef; } return @call(.never_inline, ShapeTable.getNumSlow, .{ v, @as(f64, @floatFromInt(idx)) }); }
        \\    inline fn arrGetU32(v: V, idx: u32) V { const c = v.collection; if (idx < c.items.len) { const it = c.items[idx]; return if (it == .num or it == .boolean or it == .nil or it == .undef) it else it.read(); } if (idx < 4294967295 and c.props == null) return .undef; return @call(.never_inline, ShapeTable.getNumSlow, .{ v, @as(f64, @floatFromInt(idx)) }); }
        \\    inline fn arrGetF64Num(v: V, idx_f: f64) f64 { const c = v.collection; if (idx_f >= 0.0 and idx_f < @as(f64, @floatFromInt(c.items.len))) { const i: usize = @intFromFloat(idx_f); if (@as(f64, @floatFromInt(i)) == idx_f) { const it = c.items[i]; return if (it == .num) it.num else @call(.never_inline, V.number, .{it.read()}); } } return @call(.never_inline, V.number, .{arrGetNum(v, idx_f)}); }
        \\    inline fn arrSetAt(v: V, c: *Collection, i: usize, idx_f: f64, val: V) void { if (val != .collection and val != .callable) { const dst = &c.items[i]; if (dst.* != .num and (dst.* == .str or dst.* == .collection or dst.* == .callable)) @call(.never_inline, V.drop, .{dst.*}); dst.* = val; return; } if (comptime use_arc) { if (val == .collection and c.refs == 1 and !c.has_weak and val.collection.id != c.id) { c.items[i].replace(val); return; } } @call(.never_inline, ShapeTable.setNumSlow, .{ v, idx_f, val }); }
        \\    inline fn arrSetNum(v: V, idx_f: f64, val: V) void { if (!use_arc) @compileError("property writes require ARC"); const c = v.collection; if (!c.is_frozen and c.class_id == null and idx_f >= 0.0 and idx_f <= @as(f64, @floatFromInt(c.items.len))) { const i: usize = @intFromFloat(idx_f); if (@as(f64, @floatFromInt(i)) == idx_f) { if (i < c.items.len) { arrSetAt(v, c, i, idx_f, val); return; } if (c.is_extensible and i < 1_048_576 and val != .collection and val != .callable) { c.pushItem(val); return; } } } @call(.never_inline, ShapeTable.setNumSlow, .{ v, idx_f, val }); }
        \\    inline fn arrSetI32(v: V, idx: i32, val: V) void { if (!use_arc) @compileError("property writes require ARC"); const c = v.collection; if (!c.is_frozen and c.class_id == null and idx >= 0) { const i: usize = @intCast(idx); if (i < c.items.len) { arrSetAt(v, c, i, @floatFromInt(idx), val); return; } if (i == c.items.len and c.is_extensible and i < 1_048_576 and val != .collection and val != .callable) { c.pushItem(val); return; } } @call(.never_inline, ShapeTable.setNumSlow, .{ v, @as(f64, @floatFromInt(idx)), val }); }
        \\    inline fn arrSetU32(v: V, idx: u32, val: V) void { if (!use_arc) @compileError("property writes require ARC"); const c = v.collection; if (!c.is_frozen and c.class_id == null) { if (idx < c.items.len) { arrSetAt(v, c, idx, @floatFromInt(idx), val); return; } if (idx == c.items.len and c.is_extensible and idx < 1_048_576 and val != .collection and val != .callable) { c.pushItem(val); return; } } @call(.never_inline, ShapeTable.setNumSlow, .{ v, @as(f64, @floatFromInt(idx)), val }); }
        \\    inline fn arrPush1(v: V, val: V) V { const c = v.collection; if (c.props == null and !c.is_frozen and c.is_extensible and c.class_id == null) { if (val == .collection or val == .callable) CollectionOps.checkCycle(c, val); c.pushItem(val); return num(@floatFromInt(c.items.len)); } return @call(.never_inline, Builtins.method, .{ "push", v.read(), @as([]const V, &.{val}) }); }
        \\    inline fn arrPop(v: V) V { const c = v.collection; if (c.props == null and !c.is_frozen and !c.is_sealed and c.class_id == null) { if (c.items.len == 0) return .undef; const last = c.items[c.items.len - 1]; c.items = c.items.ptr[0 .. c.items.len - 1]; return last; } return @call(.never_inline, Builtins.method, .{ "pop", v.read(), @as([]const V, &.{}) }); }
        \\    fn pow(x: f64, y: f64) f64 { return if (std.math.isNan(y) or (@abs(x) == 1.0 and std.math.isInf(y))) std.math.nan(f64) else std.math.pow(f64, x, y); }
        \\    inline fn u32Of(x: f64) u32 { if (x >= 0.0 and x < 9007199254740992.0) return @truncate(@as(u64, @intFromFloat(x))); if (x > -9007199254740992.0 and x < 0.0) return @bitCast(@as(i32, @truncate(@as(i64, @intFromFloat(x))))); return NumberBuiltin.toUint32(x); }
        \\    inline fn i32Of(x: f64) i32 { return @bitCast(u32Of(x)); }
        \\    fn rem(a: f64, b: f64) f64 { if (b > 0.0 and !std.math.signbit(a) and a < 9007199254740992.0 and b < 9007199254740992.0 and @trunc(a) == a and @trunc(b) == b) return @floatFromInt(@as(u64, @intFromFloat(a)) % @as(u64, @intFromFloat(b))); return @rem(a, b); }
        \\    fn remConst(a: f64, comptime d: u64) f64 { if (!std.math.signbit(a) and a < 9007199254740992.0 and @trunc(a) == a) return @floatFromInt(@as(u64, @intFromFloat(a)) % d); return @rem(a, @as(f64, @floatFromInt(d))); }
        \\    inline fn bnot(x: f64) f64 { return @floatFromInt(~i32Of(x)); }
        \\    inline fn band(a: f64, b: f64) f64 { return @floatFromInt(i32Of(a) & i32Of(b)); }
        \\    inline fn bor(a: f64, b: f64) f64 { return @floatFromInt(i32Of(a) | i32Of(b)); }
        \\    inline fn bxor(a: f64, b: f64) f64 { return @floatFromInt(i32Of(a) ^ i32Of(b)); }
        \\    inline fn shl(a: f64, b: f64) f64 { return @floatFromInt(i32Of(a) << @as(u5, @truncate(u32Of(b)))); }
        \\    inline fn shr(a: f64, b: f64) f64 { return @floatFromInt(i32Of(a) >> @as(u5, @truncate(u32Of(b)))); }
        \\    inline fn ushr(a: f64, b: f64) f64 { return @floatFromInt(u32Of(a) >> @as(u5, @truncate(u32Of(b)))); }
        \\    inline fn imul(a: f64, b: f64) f64 { return @floatFromInt(i32Of(a) *% i32Of(b)); }
        \\    inline fn clz32(x: f64) f64 { return @floatFromInt(@clz(u32Of(x))); }
        \\    fn sign(x: f64) f64 { return if (x > 0.0) 1.0 else if (x < 0.0) -1.0 else x; }
        \\    fn fround(x: f64) f64 { return if (std.math.isNan(x) or std.math.isInf(x) or x == 0.0) x else @floatCast(@as(f32, @floatCast(x))); }
        \\    fn round(x: f64) f64 { if (x >= -0.5 and x < 0.0) return -0.0; if (std.math.isNan(x) or std.math.isInf(x) or x == 0.0) return x; const low = @floor(x); return if (x - low >= 0.5) low + 1.0 else low; }
        \\    fn min2(a: f64, b: f64) f64 { if (std.math.isNan(a) or std.math.isNan(b)) return std.math.nan(f64); if (a == 0.0 and b == 0.0) return if (std.math.signbit(a) or std.math.signbit(b)) -0.0 else 0.0; return if (a < b) a else b; }
        \\    fn max2(a: f64, b: f64) f64 { if (std.math.isNan(a) or std.math.isNan(b)) return std.math.nan(f64); if (a == 0.0 and b == 0.0) return if (std.math.signbit(a) and std.math.signbit(b)) -0.0 else 0.0; return if (a > b) a else b; }
        \\    fn hypot2(a: f64, b: f64) f64 { if (std.math.isInf(a) or std.math.isInf(b)) return std.math.inf(f64); if (std.math.isNan(a) or std.math.isNan(b)) return std.math.nan(f64); if (a == 0.0 and b == 0.0) return 0.0; return std.math.hypot(a, b); }
        \\    fn hypotN(xs: []const f64) f64 { var max: f64 = 0.0; var has_nan = false; for (xs) |x| { if (std.math.isInf(x)) return std.math.inf(f64); if (std.math.isNan(x)) has_nan = true else max = @max(max, @abs(x)); } if (has_nan) return std.math.nan(f64); if (max == 0.0) return 0.0; var sum: f64 = 0.0; for (xs) |x| { const r = x / max; sum += r * r; } return max * @sqrt(sum); }
        \\};
        \\
    );
}

fn definitelyReturns(n: Json) bool {
    if (n != .array or n.array.items.len == 0) return false;
    const op = tag(n);
    const args = n.array.items[1..];
    if (is(op, "return")) return true;
    if (is(op, "block")) return args.len > 0 and definitelyReturns(args[args.len - 1]);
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
        if (args[0] == .array and is(tag(args[0]), "stepLocal"))
            return e.out.print("n_{d} {s}= 1.0;\n", .{ at(args[0], 1).integer, if (at(args[0], 2).bool) "+" else "-" });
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
        if (e.isI32Slot(s)) {
            try e.out.print("var i_{d}: i32 = 0; _ = &i_{d};\n", .{ s, s });
        } else if (e.isU32Slot(s) or e.isBit32Slot(s)) {
            try e.out.print("var u_{d}: u32 = 0; _ = &u_{d};\n", .{ s, s });
        } else if (e.isNumSlot(s)) {
            try e.out.print("var n_{d}: f64 = 0.0; _ = &n_{d};\n", .{ s, s });
        } else if (e.isBoolSlot(s)) {
            try e.out.print("var b_{d}: bool = false; _ = &b_{d};\n", .{ s, s });
        } else {
            has_v_slot = true;
            if (e.isStrSlot(s)) try e.out.print("var sm_{d}: NativeMath.StrMeta = .{{}}; _ = &sm_{d};\n", .{ s, s });
        }
    }
    if (has_v_slot) try e.out.print("var vars: [{d}]V = undefined; _ = &vars;\n", .{slots});
}

fn emitPureFunction(e: anytype, n: Json, id: usize, is_bool: bool) WriteError!void {
    const arity: usize = @intCast(at(n, 0).integer);
    const slots: usize = @intCast(at(n, 1).integer);
    const body = at(n, 2).array.items;
    try e.out.print("\nfn jex_{s}_{d}(", .{ if (is_bool) "bool" else "num", id });
    for (0..arity) |i| {
        if (i != 0) try e.put(", ");
        try e.out.print("p{d}: f64", .{i});
    }
    try e.put(if (is_bool) ") bool {\n" else ") f64 {\n");
    for (0..arity) |i| if (!usesParam(body, @intCast(i))) try e.out.print("_ = p{d};\n", .{i});
    for (0..slots) |s| {
        if (e.isI32Slot(s)) {
            try e.out.print("var i_{d}: i32 = 0; _ = &i_{d};\n", .{ s, s });
        } else if (e.isU32Slot(s) or e.isBit32Slot(s)) {
            try e.out.print("var u_{d}: u32 = 0; _ = &u_{d};\n", .{ s, s });
        } else if (e.isBoolSlot(s)) {
            try e.out.print("var b_{d}: bool = false; _ = &b_{d};\n", .{ s, s });
        } else {
            try e.out.print("var n_{d}: f64 = 0.0; _ = &n_{d};\n", .{ s, s });
        }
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

pub fn emitNumFunction(e: anytype, n: Json, id: usize) WriteError!void {
    return emitPureFunction(e, n, id, false);
}

pub fn emitBoolFunction(e: anytype, n: Json, id: usize) WriteError!void {
    return emitPureFunction(e, n, id, true);
}

pub fn emitFastGuard(e: anytype, arity: usize, id: usize, is_bool: bool) WriteError!void {
    const wrap: S = if (is_bool) "boolean(jex_bool_" else "num(jex_num_";
    if (arity == 0) return e.out.print("defer frame.releaseExtra(0);\nreturn {s}{d}());\n", .{ wrap, id });
    try e.out.print("if (frame.args.len >= {d}", .{arity});
    for (0..arity) |i| try e.out.print(" and frame.args[{d}] == .num", .{i});
    try e.out.print(") {{\ndefer frame.releaseExtra({d});\nreturn {s}{d}(", .{ arity, wrap, id });
    for (0..arity) |i| {
        if (i != 0) try e.put(", ");
        try e.out.print("frame.args[{d}].num", .{i});
    }
    try e.put("));\n}\n");
}

pub fn tryEmitDiscard(e: anytype, arg: Json) WriteError!bool {
    if (arg == .array and is(tag(arg), "stepLocal") and e.isNumSlot(@intCast(at(arg, 1).integer))) {
        try e.out.print("n_{d} {s}= 1.0;\n", .{ at(arg, 1).integer, if (at(arg, 2).bool) "+" else "-" });
        return true;
    }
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
        if (!e.isNumSlot(s) and !e.isBoolSlot(s) and !e.isPrimSlot(s)) return false;
        if (e.isI32Slot(s)) {
            try e.out.print("i_{d} = ", .{s});
            try bitwise.emitI32Expr(e, args[1], false);
        } else if (e.isU32Slot(s) or e.isBit32Slot(s)) {
            try e.out.print("u_{d} = ", .{s});
            try bitwise.emitU32Expr(e, args[1], false);
        } else if (e.isNumSlot(s)) {
            try e.out.print("n_{d} = ", .{s});
            if (native.isProvablyNum(e, args[1])) try native.emitNumExpr(e, args[1], false) else if (!try native.tryEmitCoercedNum(e, args[1])) {
                try e.put("V.number(");
                try e.emit(args[1]);
                try e.put(")");
            }
        } else if (e.isBoolSlot(s)) {
            try e.out.print("b_{d} = ", .{s});
            if (native.isProvablyBool(e, args[1])) {
                try native.emitBoolExpr(e, args[1], false);
            } else if (native.isFastCond(e, args[1])) {
                try native.emitFastCond(e, args[1]);
            } else {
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
        if (e.isI32Slot(s)) {
            try e.out.print("num(@as(f64, @floatFromInt(i_{d})))", .{s});
        } else if (e.isU32Slot(s) or e.isBit32Slot(s)) {
            try e.out.print("num(@as(f64, @floatFromInt(u_{d})))", .{s});
        } else if (e.isNumSlot(s)) {
            try e.out.print("num(n_{d})", .{s});
        } else if (e.isBoolSlot(s)) {
            try e.out.print("boolean(b_{d})", .{s});
        } else {
            try e.out.print("vars[{d}]", .{s});
        }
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
