// NativeMath runtime helper emission (strings, arrays, and f64 math ops).
const std = @import("std");
const numarr = @import("codegen-native-numarr.zig");
const S = []const u8;
const WriteError = std.Io.Writer.Error;

fn uses(code: S, needle: S) bool {
    return std.mem.indexOf(u8, code, needle) != null;
}

pub fn emitStrAndArrHelpers(out: *std.Io.Writer, code: S) WriteError!void {
    const need_cc = uses(code, "NativeMath.strCharCodeAt");

    const need_sm = uses(code, "NativeMath.StrMeta") or
        uses(code, "NativeMath.strLenCached(") or
        uses(code, "NativeMath.strLenI32(") or
        uses(code, "NativeMath.strCharCodeAtCached(") or
        uses(code, "NativeMath.strCharCodeAtI32(") or
        uses(code, "NativeMath.strCharCodeAtU32(");

    if (need_sm) {
        try out.writeAll(
            \\    const StrMeta = struct {
            \\        bytes: []const u8 = "",
            \\        len: usize = 0,
            \\        ascii: bool = false,
            \\        fast_ascii: bool = false,
            \\        valid: bool = false,
            \\        fn fill(self: *StrMeta, v: V) void {
            \\            const s = v.asStr();
            \\            self.bytes = s.bytes;
            \\            self.ascii = String.isAscii(s);
            \\            if (self.ascii) {
            \\                self.len = s.bytes.len;
            \\            } else {
            \\                self.len = std.unicode.calcUtf16LeLen(s.bytes) catch fail("invalid UTF-8");
            \\            }
            \\            self.valid = true;
            \\            self.fast_ascii = self.ascii;
            \\        }
            \\    };
            \\
        );
    }

    if (need_cc) {
        try out.writeAll(
            \\    fn utf16CodeAt(b: []const u8, target: usize) f64 {
            \\        var i: usize = 0;
            \\        var u: usize = 0;
            \\        while (i < b.len) {
            \\            const n = std.unicode.utf8ByteSequenceLength(b[i]) catch fail("invalid UTF-8");
            \\            if (i + n > b.len) fail("invalid UTF-8");
            \\            const cp = std.unicode.utf8Decode(b[i..][0..n]) catch fail("invalid UTF-8");
            \\            i += n;
            \\            if (cp <= 0xFFFF) {
            \\                if (u == target) return @floatFromInt(cp);
            \\                u += 1;
            \\            } else {
            \\                const adj = cp - 0x10000;
            \\                if (u == target) return @floatFromInt(0xD800 + (adj >> 10));
            \\                if (u + 1 == target) return @floatFromInt(0xDC00 + (adj & 0x3FF));
            \\                u += 2;
            \\            }
            \\        }
            \\        return std.math.nan(f64);
            \\    }
            \\
        );
    }

    const need_agf = uses(code, "NativeMath.arrGetF64Num(");

    if (need_agf or uses(code, "NativeMath.arrGetNum(")) {
        try out.writeAll(
            \\    inline fn arrGetNum(v: V, idx_f: f64) V {
            \\        const c = v.asCol();
            \\        if (idx_f >= 0.0 and idx_f < @as(f64, @floatFromInt(c.items.len))) {
            \\            const i: usize = @intFromFloat(idx_f);
            \\            if (@as(f64, @floatFromInt(i)) == idx_f) {
            \\                const it = c.items[i];
            \\                if (it.isNum() or it.isBool() or it.isNil() or it.isUndef()) return it;
            \\                return it.read();
            \\            }
            \\        }
            \\        if (idx_f >= 0.0 and idx_f < 4294967295.0 and @trunc(idx_f) == idx_f and
            \\            c.props == null) return .undef;
            \\        return @call(.never_inline, ShapeTable.getNumSlow, .{ v, idx_f });
            \\    }
            \\
        );
    }

    if (uses(code, "NativeMath.arrSetNum(") or
        uses(code, "NativeMath.arrSetI32(") or
        uses(code, "NativeMath.arrSetU32("))
    {
        try out.writeAll(
            \\    inline fn arrSetAt(v: V, c: *Collection, i: usize, idx_f: f64, val: V) void {
            \\        if (!val.isCol() and !val.isCall()) {
            \\            const dst = &c.items[i];
            \\            if (!dst.*.isNum() and (dst.*.isStr() or dst.*.isCol() or dst.*.isCall())) {
            \\                @call(.never_inline, V.drop, .{dst.*});
            \\            }
            \\            dst.* = val;
            \\            return;
            \\        }
            \\        if (comptime use_arc) {
            \\            if (val.isCol() and c.refs == 1 and !c.has_weak and val.asCol().id != c.id) {
            \\                c.items[i].replace(val);
            \\                return;
            \\            }
            \\        }
            \\        @call(.never_inline, ShapeTable.setNumSlow, .{ v, idx_f, val });
            \\    }
            \\
        );
    }
    inline for (.{
        .{
            "NativeMath.strLen(",
            \\    inline fn strLen(v: V) f64 {
            \\        if (!v.isStr()) return std.math.nan(f64);
            \\        const b = v.asStr().bytes;
            \\        if (String.isAscii(v.asStr())) return @floatFromInt(b.len);
            \\        return @floatFromInt(std.unicode.calcUtf16LeLen(b) catch fail("invalid UTF-8"));
            \\    }
            \\
        },

        .{
            "NativeMath.strLenCached(",
            \\    inline fn strLenCached(v: V, m: *StrMeta) f64 {
            \\        if (!m.valid) m.fill(v);
            \\        return @floatFromInt(m.len);
            \\    }
            \\
        },

        .{
            "NativeMath.strLenI32(",
            \\    inline fn strLenI32(v: V, m: *StrMeta) i32 {
            \\        if (!m.valid) m.fill(v);
            \\        return @intCast(m.len);
            \\    }
            \\
        },

        .{
            "NativeMath.strCharCodeAt(",
            \\    inline fn strCharCodeAt(v: V, idx_f: f64) f64 {
            \\        const b = v.asStr().bytes;
            \\        var n: f64 = 0.0;
            \\        if (idx_f >= 0.0 and idx_f < @as(f64, @floatFromInt(b.len))) {
            \\            n = idx_f;
            \\        } else if (!(std.math.isNan(idx_f) or (idx_f > -1.0 and idx_f < 0.0))) {
            \\            return std.math.nan(f64);
            \\        }
            \\        if (b.len == 0) return std.math.nan(f64);
            \\        const i: usize = @intFromFloat(n);
            \\        if (String.isAscii(v.asStr())) return @floatFromInt(b[i]);
            \\        return @call(.never_inline, utf16CodeAt, .{ b, i });
            \\    }
            \\
        },

        .{
            "NativeMath.strCharCodeAtCached(",
            \\    inline fn strCharCodeAtCached(v: V, m: *StrMeta, idx_f: f64) f64 {
            \\        if (!m.valid) m.fill(v);
            \\        var n: f64 = 0.0;
            \\        if (idx_f >= 0.0 and idx_f < @as(f64, @floatFromInt(m.len))) {
            \\            n = idx_f;
            \\        } else if (!(std.math.isNan(idx_f) or (idx_f > -1.0 and idx_f < 0.0))) {
            \\            return std.math.nan(f64);
            \\        }
            \\        if (m.len == 0) return std.math.nan(f64);
            \\        const i: usize = @intFromFloat(n);
            \\        if (m.ascii) return @floatFromInt(m.bytes[i]);
            \\        return @call(.never_inline, utf16CodeAt, .{ m.bytes, i });
            \\    }
            \\
        },

        .{
            "NativeMath.strCharCodeAtI32(",
            \\    inline fn strCharCodeAtI32(v: V, m: *StrMeta, idx: i32) f64 {
            \\        const u: u32 = @bitCast(idx);
            \\        if (m.fast_ascii) {
            \\            if (u >= m.bytes.len) return std.math.nan(f64);
            \\            return @floatFromInt(m.bytes[u]);
            \\        }
            \\        if (!m.valid) m.fill(v);
            \\        if (u >= m.len) return std.math.nan(f64);
            \\        if (m.ascii) return @floatFromInt(m.bytes[u]);
            \\        return @call(.never_inline, utf16CodeAt, .{ m.bytes, u });
            \\    }
            \\
        },

        .{
            "NativeMath.strCharCodeAtU32(",
            \\    inline fn strCharCodeAtU32(v: V, m: *StrMeta, idx: u32) f64 {
            \\        if (m.fast_ascii) {
            \\            if (idx >= m.bytes.len) return std.math.nan(f64);
            \\            return @floatFromInt(m.bytes[idx]);
            \\        }
            \\        if (!m.valid) m.fill(v);
            \\        if (idx >= m.len) return std.math.nan(f64);
            \\        if (m.ascii) return @floatFromInt(m.bytes[idx]);
            \\        return @call(.never_inline, utf16CodeAt, .{ m.bytes, idx });
            \\    }
            \\
        },

        .{
            "NativeMath.fromCharCode1(",
            \\    inline fn fromCharCode1(x: f64) V {
            \\        const c: u16 = @truncate(u32Of(x));
            \\        if (c < 128) return str(ascii_chars[c..][0..1]);
            \\        return @call(.never_inline, Builtins.fromUnits, .{@as([]const u16, &[_]u16{c})});
            \\    }
            \\
        },

        .{
            "NativeMath.arrLen(",
            \\    inline fn arrLen(v: V) f64 {
            \\        if (v.isCol() and v.asCol().kind == .array) {
            \\            return @floatFromInt(v.asCol().items.len);
            \\        }
            \\        return std.math.nan(f64);
            \\    }
            \\
        },

        .{
            "NativeMath.arrGetI32(",
            \\    inline fn arrGetI32(v: V, idx: i32) V {
            \\        const c = v.asCol();
            \\        const u: u32 = @bitCast(idx);
            \\        if (u < c.items.len) {
            \\            const it = c.items[u];
            \\            if (it.isNum() or it.isBool() or it.isNil() or it.isUndef()) return it;
            \\            return it.read();
            \\        }
            \\        if (idx >= 0 and c.props == null) return .undef;
            \\        const idx_f: f64 = @floatFromInt(idx);
            \\        return @call(.never_inline, ShapeTable.getNumSlow, .{ v, idx_f });
            \\    }
            \\
        },

        .{
            "NativeMath.arrGetU32(",
            \\    inline fn arrGetU32(v: V, idx: u32) V {
            \\        const c = v.asCol();
            \\        if (idx < c.items.len) {
            \\            const it = c.items[idx];
            \\            if (it.isNum() or it.isBool() or it.isNil() or it.isUndef()) return it;
            \\            return it.read();
            \\        }
            \\        if (idx < 4294967295 and c.props == null) return .undef;
            \\        const idx_f: f64 = @floatFromInt(idx);
            \\        return @call(.never_inline, ShapeTable.getNumSlow, .{ v, idx_f });
            \\    }
            \\
        },

        .{
            "NativeMath.arrGetF64Num(",
            \\    inline fn arrGetF64Num(v: V, idx_f: f64) f64 {
            \\        const c = v.asCol();
            \\        if (idx_f >= 0.0 and idx_f < @as(f64, @floatFromInt(c.items.len))) {
            \\            const i: usize = @intFromFloat(idx_f);
            \\            if (@as(f64, @floatFromInt(i)) == idx_f) {
            \\                const it = c.items[i];
            \\                if (it.isNum()) return it.asNum();
            \\                return @call(.never_inline, V.number, .{it.read()});
            \\            }
            \\        }
            \\        return @call(.never_inline, V.number, .{arrGetNum(v, idx_f)});
            \\    }
            \\
        },

        .{
            "NativeMath.arrSetNum(",
            \\    inline fn arrSetNum(v: V, idx_f: f64, val: V) void {
            \\        if (!use_arc) @compileError("property writes require ARC");
            \\        const c = v.asCol();
            \\        const max_len: f64 = @floatFromInt(c.items.len);
            \\        if (!c.is_frozen and c.class_id == null and idx_f >= 0.0 and idx_f <= max_len) {
            \\            const i: usize = @intFromFloat(idx_f);
            \\            if (@as(f64, @floatFromInt(i)) == idx_f) {
            \\                if (i < c.items.len) {
            \\                    arrSetAt(v, c, i, idx_f, val);
            \\                    return;
            \\                }
            \\                if (c.is_extensible and i < 1_048_576 and !val.isCol() and !val.isCall()) {
            \\                    c.pushItem(val);
            \\                    return;
            \\                }
            \\            }
            \\        }
            \\        @call(.never_inline, ShapeTable.setNumSlow, .{ v, idx_f, val });
            \\    }
            \\
        },

        .{
            "NativeMath.arrSetI32(",
            \\    inline fn arrSetI32(v: V, idx: i32, val: V) void {
            \\        if (!use_arc) @compileError("property writes require ARC");
            \\        const c = v.asCol();
            \\        if (!c.is_frozen and c.class_id == null and idx >= 0) {
            \\            const i: usize = @intCast(idx);
            \\            if (i < c.items.len) {
            \\                arrSetAt(v, c, i, @floatFromInt(idx), val);
            \\                return;
            \\            }
            \\            if (i == c.items.len and c.is_extensible and i < 1_048_576 and
            \\                !val.isCol() and !val.isCall())
            \\            {
            \\                c.pushItem(val);
            \\                return;
            \\            }
            \\        }
            \\        @call(.never_inline, ShapeTable.setNumSlow, .{ v, @as(f64, @floatFromInt(idx)), val });
            \\    }
            \\
        },

        .{
            "NativeMath.arrSetU32(",
            \\    inline fn arrSetU32(v: V, idx: u32, val: V) void {
            \\        if (!use_arc) @compileError("property writes require ARC");
            \\        const c = v.asCol();
            \\        if (!c.is_frozen and c.class_id == null) {
            \\            if (idx < c.items.len) {
            \\                arrSetAt(v, c, idx, @floatFromInt(idx), val);
            \\                return;
            \\            }
            \\            if (idx == c.items.len and c.is_extensible and idx < 1_048_576 and
            \\                !val.isCol() and !val.isCall())
            \\            {
            \\                c.pushItem(val);
            \\                return;
            \\            }
            \\        }
            \\        @call(.never_inline, ShapeTable.setNumSlow, .{ v, @as(f64, @floatFromInt(idx)), val });
            \\    }
            \\
        },

        .{
            "NativeMath.arrPush1(",
            \\    inline fn arrPush1(v: V, val: V) V {
            \\        const c = v.asCol();
            \\        if (c.props == null and !c.is_frozen and c.is_extensible and c.class_id == null) {
            \\            if (comptime @hasDecl(feat, "strict_acyclic") and feat.strict_acyclic) {
            \\                if (val.isCol() or val.isCall()) CollectionOps.checkCycle(c, val);
            \\            }
            \\            c.pushItem(val);
            \\            return num(@floatFromInt(c.items.len));
            \\        }
            \\        const margs: []const V = &.{val};
            \\        return @call(.never_inline, Builtins.method, .{ "push", v.read(), margs });
            \\    }
            \\
        },

        .{
            "NativeMath.arrPop(",
            \\    inline fn arrPop(v: V) V {
            \\        const c = v.asCol();
            \\        if (c.props == null and !c.is_frozen and !c.is_sealed and c.class_id == null) {
            \\            if (c.items.len == 0) return .undef;
            \\            const last = c.items[c.items.len - 1];
            \\            c.items = c.items.ptr[0 .. c.items.len - 1];
            \\            return last;
            \\        }
            \\        const margs: []const V = &.{};
            \\        return @call(.never_inline, Builtins.method, .{ "pop", v.read(), margs });
            \\    }
            \\
        },
    }) |item| {
        if (uses(code, item[0])) try out.writeAll(item[1]);
    }

    if (uses(code, "NativeMath.NumArr")) try numarr.emitNumArrHelper(out);
}
