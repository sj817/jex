// NativeMath runtime helper emission (f64 math and integer conversion ops).
const std = @import("std");
const helpers_str = @import("codegen-native-helpers-str.zig");
const S = []const u8;
const WriteError = std.Io.Writer.Error;

fn uses(code: S, needle: S) bool {
    return std.mem.indexOf(u8, code, needle) != null;
}

pub fn emitHelpers(out: *std.Io.Writer, code: S) WriteError!void {
    if (!uses(code, "NativeMath.")) return;
    try out.writeAll("const NativeMath = struct {\n");
    try helpers_str.emitStrAndArrHelpers(out, code);
    const n_i32_ops = uses(code, "NativeMath.bnot(") or
        uses(code, "NativeMath.band(") or
        uses(code, "NativeMath.bor(") or
        uses(code, "NativeMath.bxor(") or
        uses(code, "NativeMath.shl(") or
        uses(code, "NativeMath.shr(") or
        uses(code, "NativeMath.imul(");
    const n_i32 = uses(code, "NativeMath.i32Of(") or n_i32_ops;
    const n_u32 = uses(code, "NativeMath.u32Of(") or n_i32 or
        uses(code, "NativeMath.ushr(") or
        uses(code, "NativeMath.clz32(") or
        uses(code, "NativeMath.fromCharCode1(");
    if (n_u32) {
        try out.writeAll(
            \\    inline fn u32Of(x: f64) u32 {
            \\        if (@abs(x) < 9007199254740992.0) {
            \\            return @truncate(@as(u64, @bitCast(@as(i64, @intFromFloat(x)))));
            \\        }
            \\        return @call(.never_inline, NumberBuiltin.toUint32, .{x});
            \\    }
            \\
        );
    }
    if (n_i32) {
        try out.writeAll(
            \\    inline fn i32Of(x: f64) i32 {
            \\        return @bitCast(u32Of(x));
            \\    }
            \\
        );
    }
    inline for (.{
        .{
            "NativeMath.cond(",
            \\    inline fn cond(b: bool) bool {
            \\        return b;
            \\    }
            \\
        },

        .{
            "NativeMath.truth(",
            \\    inline fn truth(x: f64) bool {
            \\        return x != 0.0 and !std.math.isNan(x);
            \\    }
            \\
        },

        .{
            "NativeMath.isInteger(",
            \\    inline fn isInteger(x: f64) bool {
            \\        return std.math.isFinite(x) and @trunc(x) == x;
            \\    }
            \\
        },

        .{
            "NativeMath.isSafeInteger(",
            \\    inline fn isSafeInteger(x: f64) bool {
            \\        return std.math.isFinite(x) and @trunc(x) == x and @abs(x) <= 9007199254740991.0;
            \\    }
            \\
        },

        .{
            "NativeMath.pow(",
            \\    fn pow(x: f64, y: f64) f64 {
            \\        if (std.math.isNan(y) or (@abs(x) == 1.0 and std.math.isInf(y))) {
            \\            return std.math.nan(f64);
            \\        }
            \\        return std.math.pow(f64, x, y);
            \\    }
            \\
        },

        .{
            "NativeMath.rem(",
            \\    fn rem(a: f64, b: f64) f64 {
            \\        if (b > 0.0 and !std.math.signbit(a) and a < 9007199254740992.0 and
            \\            b < 9007199254740992.0 and @trunc(a) == a and @trunc(b) == b)
            \\        {
            \\            const ua: u64 = @intFromFloat(a);
            \\            const ub: u64 = @intFromFloat(b);
            \\            return @floatFromInt(ua % ub);
            \\        }
            \\        return @rem(a, b);
            \\    }
            \\
        },

        .{
            "NativeMath.remConst(",
            \\    inline fn remConst(a: f64, comptime d: u64) f64 {
            \\        if (!std.math.signbit(a) and a < 9007199254740992.0 and @trunc(a) == a) {
            \\            const ua: u64 = @intFromFloat(a);
            \\            return @floatFromInt(ua % d);
            \\        }
            \\        return @rem(a, @as(f64, @floatFromInt(d)));
            \\    }
            \\
        },

        .{
            "NativeMath.bnot(",
            \\    inline fn bnot(x: f64) f64 {
            \\        return @floatFromInt(~i32Of(x));
            \\    }
            \\
        },

        .{
            "NativeMath.band(",
            \\    inline fn band(a: f64, b: f64) f64 {
            \\        return @floatFromInt(i32Of(a) & i32Of(b));
            \\    }
            \\
        },

        .{
            "NativeMath.bor(",
            \\    inline fn bor(a: f64, b: f64) f64 {
            \\        return @floatFromInt(i32Of(a) | i32Of(b));
            \\    }
            \\
        },

        .{
            "NativeMath.bxor(",
            \\    inline fn bxor(a: f64, b: f64) f64 {
            \\        return @floatFromInt(i32Of(a) ^ i32Of(b));
            \\    }
            \\
        },

        .{
            "NativeMath.shl(",
            \\    inline fn shl(a: f64, b: f64) f64 {
            \\        return @floatFromInt(i32Of(a) << @as(u5, @truncate(u32Of(b))));
            \\    }
            \\
        },

        .{
            "NativeMath.shr(",
            \\    inline fn shr(a: f64, b: f64) f64 {
            \\        return @floatFromInt(i32Of(a) >> @as(u5, @truncate(u32Of(b))));
            \\    }
            \\
        },

        .{
            "NativeMath.ushr(",
            \\    inline fn ushr(a: f64, b: f64) f64 {
            \\        return @floatFromInt(u32Of(a) >> @as(u5, @truncate(u32Of(b))));
            \\    }
            \\
        },

        .{
            "NativeMath.imul(",
            \\    inline fn imul(a: f64, b: f64) f64 {
            \\        return @floatFromInt(i32Of(a) *% i32Of(b));
            \\    }
            \\
        },

        .{
            "NativeMath.clz32(",
            \\    inline fn clz32(x: f64) f64 {
            \\        return @floatFromInt(@clz(u32Of(x)));
            \\    }
            \\
        },

        .{
            "NativeMath.sign(",
            \\    fn sign(x: f64) f64 {
            \\        if (x > 0.0) return 1.0;
            \\        if (x < 0.0) return -1.0;
            \\        return x;
            \\    }
            \\
        },

        .{
            "NativeMath.fround(",
            \\    fn fround(x: f64) f64 {
            \\        if (std.math.isNan(x) or std.math.isInf(x) or x == 0.0) return x;
            \\        return @floatCast(@as(f32, @floatCast(x)));
            \\    }
            \\
        },

        .{
            "NativeMath.round(",
            \\    fn round(x: f64) f64 {
            \\        if (x >= -0.5 and x < 0.0) return -0.0;
            \\        if (std.math.isNan(x) or std.math.isInf(x) or x == 0.0) return x;
            \\        const low = @floor(x);
            \\        return if (x - low >= 0.5) low + 1.0 else low;
            \\    }
            \\
        },

        .{
            "NativeMath.min2(",
            \\    fn min2(a: f64, b: f64) f64 {
            \\        if (std.math.isNan(a) or std.math.isNan(b)) return std.math.nan(f64);
            \\        if (a == 0.0 and b == 0.0) {
            \\            if (std.math.signbit(a) or std.math.signbit(b)) return -0.0;
            \\            return 0.0;
            \\        }
            \\        return if (a < b) a else b;
            \\    }
            \\
        },

        .{
            "NativeMath.max2(",
            \\    fn max2(a: f64, b: f64) f64 {
            \\        if (std.math.isNan(a) or std.math.isNan(b)) return std.math.nan(f64);
            \\        if (a == 0.0 and b == 0.0) {
            \\            if (std.math.signbit(a) and std.math.signbit(b)) return -0.0;
            \\            return 0.0;
            \\        }
            \\        return if (a > b) a else b;
            \\    }
            \\
        },

        .{
            "NativeMath.hypot2(",
            \\    fn hypot2(a: f64, b: f64) f64 {
            \\        if (std.math.isInf(a) or std.math.isInf(b)) return std.math.inf(f64);
            \\        if (std.math.isNan(a) or std.math.isNan(b)) return std.math.nan(f64);
            \\        if (a == 0.0 and b == 0.0) return 0.0;
            \\        return std.math.hypot(a, b);
            \\    }
            \\
        },

        .{
            "NativeMath.hypotN(",
            \\    fn hypotN(xs: []const f64) f64 {
            \\        var max: f64 = 0.0;
            \\        var has_nan = false;
            \\        for (xs) |x| {
            \\            if (std.math.isInf(x)) return std.math.inf(f64);
            \\            if (std.math.isNan(x)) has_nan = true else max = @max(max, @abs(x));
            \\        }
            \\        if (has_nan) return std.math.nan(f64);
            \\        if (max == 0.0) return 0.0;
            \\        var sum: f64 = 0.0;
            \\        for (xs) |x| {
            \\            const r = x / max;
            \\            sum += r * r;
            \\        }
            \\        return max * @sqrt(sum);
            \\    }
            \\
        },
    }) |item| {
        if (uses(code, item[0])) try out.writeAll(item[1]);
    }
    try out.writeAll("};\n");
}
