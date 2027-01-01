// Native Number, Boolean, String conversions, parseInt/parseFloat, toFixed/toString and Math extensions.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const feat = _zls.feat;
const BufferBuiltin = _zls.BufferBuiltin;
const BufferOps = _zls.BufferOps;
const Builtins = _zls.Builtins;
const Flow = _zls.Flow;
const NumberConv = _zls.NumberConv;
const NumberFmt = _zls.NumberFmt;
const RegexBuiltin = _zls.RegexBuiltin;
const String = _zls.String;
const SymbolRuntime = _zls.SymbolRuntime;
const V = _zls.V;
const boolean = _zls.boolean;
const fail = _zls.fail;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var pending: ?V = null;
// @jex-zls:end
pub const NumberBuiltin = struct {
    const eq = std.mem.eql;

    const nan = std.math.nan(f64);

    const inf = std.math.inf(f64);

    const spaces = [_]u16{
        160,    0x1680, 0x2000, 0x2001, 0x2002, 0x2003, 0x2004, 0x2005, 0x2006, 0x2007, 0x2008, 0x2009,
        0x200a, 0x2028, 0x2029, 0x202f, 0x205f, 0x3000, 0xfeff,
    };

    inline fn isAsciiWs(b: u8) bool {
        return b < 64 and ((ws_mask >> @intCast(b)) & 1) != 0;
    }

    pub inline fn isSpaceUnit(u: u16) bool {
        if (u < 64) return isAsciiWs(@intCast(u));

        for (spaces) |sp| if (u == sp) return true;

        return false;
    }

    fn booleanCall(args: []const V) V {
        defer Builtins.release(args);

        return boolean(Builtins.arg(args, 0).truthy());
    }

    fn stringCall(args: []const V) V {
        defer Builtins.release(args);

        if (args.len == 0) return str("");
        const v = args[0];
        if (v.isStr()) return v.read();
        if (v.isNum()) return fastNumStr(v.asNum());
        if (comptime feat.bigint) {
            if (v.isCol() and v.asCol().kind == .bigint) {
                return String.adopt(v.asCol().data.bigint.?.toDecimalAlloc());
            }
        }

        if (comptime feat.symbol) {
            if (v.isCol() and v.asCol().kind == .symbol) {
                return String.adopt(v.asCol().data.symbol.?.toStringAlloc());
            }
        }

        if (comptime feat.regex) {
            if (v.isCol() and v.asCol().kind == .regexp) {
                return RegexBuiltin.formatRegex(v.asCol().data.regex.?);
            }
        }

        if (comptime feat.url) {
            if (v.isCol() and v.asCol().kind == .url) {
                return String.adopt(v.asCol().data.url.?.formatHref());
            }

            if (v.isCol() and v.asCol().kind == .search_params) {
                return String.adopt(v.asCol().data.search_params.?.serialize());
            }
        }

        if (comptime feat.binary) {
            if (v.isCol() and v.asCol().kind == .bytes) {
                const view = v.asCol().data.bytes.?;
                if (view.is_buffer) {
                    return BufferBuiltin.decodeBytes(view.slice(), .utf8);
                } else {
                    return BufferOps.joinBytes(view.slice(), .undef);
                }
            }
        }

        if (v.isCol() and v.asCol().kind == .object) {
            if (comptime feat.symbol) {
                if (v.asCol().lookupSymbol(SymbolRuntime.TO_PRIMITIVE_ID)) |tp| {
                    if (tp.*.isCall()) {
                        const pv = tp.asCall().callWithReceiver(v, &.{str("string")});
                        if (pending != null) {
                            pv.drop();
                            return .undef;
                        }

                        if (!pv.isCol() and !pv.isCall()) return stringCall(&.{pv});
                        pv.drop();
                        return Flow.throwError("TypeError", "Cannot convert object to primitive value");
                    }
                }
            }

            if (comptime feat.async_rt) {
                if (v.asCol().lookup("\x00timer_id")) |id_sl| {
                    if (id_sl.*.isNum()) {
                        var tbuf: [64]u8 = undefined;
                        const txt = Builtins.asText(id_sl.*, &tbuf);
                        return String.adopt(allocator.dupe(u8, txt) catch @panic("out of memory"));
                    }
                }
            }
        }

        var buf: [64]u8 = undefined;
        return copyAscii(Builtins.asText(v, &buf));
    }

    fn numberCall(args: []const V) V {
        defer Builtins.release(args);

        if (args.len == 0) return num(0);
        return num(toNumber(args[0]));
    }

    fn globalIsNaN(args: []const V) V {
        defer Builtins.release(args);

        return boolean(std.math.isNan(toNumber(Builtins.arg(args, 0))));
    }

    fn globalIsFinite(args: []const V) V {
        defer Builtins.release(args);

        return boolean(std.math.isFinite(toNumber(Builtins.arg(args, 0))));
    }

    fn numberIsNaN(args: []const V) V {
        defer Builtins.release(args);

        const v = Builtins.arg(args, 0);
        return boolean(v.isNum() and std.math.isNan(v.asNum()));
    }

    fn numberIsFinite(args: []const V) V {
        defer Builtins.release(args);

        const v = Builtins.arg(args, 0);
        return boolean(v.isNum() and std.math.isFinite(v.asNum()));
    }

    fn numberIsInteger(args: []const V) V {
        defer Builtins.release(args);

        const v = Builtins.arg(args, 0);
        return boolean(v.isNum() and std.math.isFinite(v.asNum()) and @trunc(v.asNum()) == v.asNum());
    }

    fn numberIsSafeInteger(args: []const V) V {
        defer Builtins.release(args);

        const v = Builtins.arg(args, 0);
        if (!v.isNum()) return boolean(false);
        const x = v.asNum();
        return boolean(
            std.math.isFinite(x) and @trunc(x) == x and @abs(x) <= 9007199254740991.0,
        );
    }

    fn parseInt(args: []const V) V {
        defer Builtins.release(args);

        var buf: [64]u8 = undefined;
        var s = trimStartUtf8(Builtins.asText(Builtins.arg(args, 0), &buf));
        var neg = false;
        if (s.len > 0 and (s[0] == '-' or s[0] == '+')) {
            neg = s[0] == '-';
            s = s[1..];
        }

        const raw_radix: i32 =
            if (args.len < 2 or args[1].isUndef())
                0
            else
                @bitCast(toUint32(toNumber(args[1])));
        var radix: u8 = 10;
        if (raw_radix == 0) {
            if (s.len >= 2 and s[0] == '0' and (s[1] == 'x' or s[1] == 'X')) {
                radix = 16;
                s = s[2..];
            }
        } else {
            if (raw_radix < 2 or raw_radix > 36) return num(nan);
            radix = @intCast(raw_radix);
            if (radix == 16 and s.len >= 2 and s[0] == '0' and (s[1] == 'x' or s[1] == 'X')) {
                s = s[2..];
            }
        }

        var count: usize = 0;
        var val: f64 = 0;
        const base: f64 = @floatFromInt(radix);
        for (s) |c| {
            const d = digitValue(c) orelse break;
            if (d >= radix) break;
            val = val * base + @as(f64, @floatFromInt(d));
            count += 1;
        }

        if (count == 0) return num(nan);
        return num(if (neg) -val else val);
    }

    fn parseFloat(args: []const V) V {
        defer Builtins.release(args);

        var buf: [64]u8 = undefined;
        const raw = trimStartUtf8(Builtins.asText(Builtins.arg(args, 0), &buf));
        var i: usize = 0;
        var neg = false;
        if (i < raw.len and (raw[i] == '-' or raw[i] == '+')) {
            neg = raw[i] == '-';
            i += 1;
        }

        if (std.mem.startsWith(u8, raw[i..], "Infinity")) {
            return num(if (neg) -inf else inf);
        }
        const start = i;
        while (i < raw.len and raw[i] >= '0' and raw[i] <= '9') i += 1;
        const has_int = i > start;
        var has_frac = false;
        if (i < raw.len and raw[i] == '.') {
            i += 1;
            const frac_start = i;
            while (i < raw.len and raw[i] >= '0' and raw[i] <= '9') i += 1;
            has_frac = i > frac_start;
        }

        if (!has_int and !has_frac) return num(nan);
        var end = i;
        if (i < raw.len and (raw[i] == 'e' or raw[i] == 'E')) {
            var j = i + 1;
            if (j < raw.len and (raw[j] == '+' or raw[j] == '-')) j += 1;
            const exp_start = j;
            while (j < raw.len and raw[j] >= '0' and raw[j] <= '9') j += 1;
            if (j > exp_start) end = j;
        }

        const parsed = std.fmt.parseFloat(f64, raw[start..end]) catch return num(nan);
        return num(if (neg) -parsed else parsed);
    }

    fn formatRadix(n: f64, radix: u8) V {
        if (std.math.isNan(n)) return str("NaN");
        if (std.math.isInf(n)) {
            return str(if (n < 0) "-Infinity" else "Infinity");
        }
        if (n == 0) return str("0");
        const alphabet = "0123456789abcdefghijklmnopqrstuvwxyz";
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(allocator);

        const neg = n < 0;
        const mag = @abs(n);
        var int_part = @floor(mag);
        var frac_part = mag - int_part;
        const base: f64 = @floatFromInt(radix);
        var digits: std.ArrayList(u8) = .empty;
        defer digits.deinit(allocator);

        if (int_part == 0) {
            digits.append(allocator, '0') catch @panic("out of memory");
        } else {
            while (int_part >= 1.0) {
                const next = @floor(int_part / base);
                const rem: usize = @intFromFloat(int_part - next * base);
                digits.append(allocator, alphabet[@min(rem, 35)]) catch @panic("out of memory");
                int_part = next;
            }
        }

        if (neg) out.append(allocator, '-') catch @panic("out of memory");
        var k = digits.items.len;
        while (k > 0) {
            k -= 1;
            out.append(allocator, digits.items[k]) catch @panic("out of memory");
        }

        if (frac_part > 0) {
            out.append(allocator, '.') catch @panic("out of memory");
            var step: usize = 0;
            while (frac_part > 0 and step < 52) : (step += 1) {
                frac_part *= base;
                const d_f = @floor(frac_part);
                const d: usize = @intFromFloat(d_f);
                out.append(allocator, alphabet[@min(d, 35)]) catch @panic("out of memory");
                frac_part -= d_f;
            }
        }

        return String.adopt(out.toOwnedSlice(allocator) catch @panic("out of memory"));
    }

    fn formatFixed(n: f64, digits: usize) V {
        const Big = std.math.big.int.Managed;
        const neg = n < 0;
        const bits: u64 = @bitCast(@abs(n));
        const raw_exp: u11 = @truncate(bits >> 52);
        const raw_mant: u64 = bits & 0x000FFFFFFFFFFFFF;
        const mant: u64 =
            if (raw_exp == 0)
                raw_mant
            else
                (@as(u64, 1) << 52) | raw_mant;
        const exp: i32 = if (raw_exp == 0) -1074 else @as(i32, raw_exp) - 1075;

        var scaled = Big.initSet(allocator, mant) catch @panic("out of memory");
        defer scaled.deinit();

        if (digits > 0) {
            var ten = Big.initSet(allocator, @as(u32, 10)) catch @panic("out of memory");
            defer ten.deinit();

            var scale = Big.initSet(allocator, @as(u32, 1)) catch @panic("out of memory");
            defer scale.deinit();

            scale.pow(&ten, @intCast(digits)) catch @panic("out of memory");
            scaled.mul(&scaled, &scale) catch @panic("out of memory");
        }

        if (exp >= 0) {
            scaled.shiftLeft(&scaled, @intCast(exp)) catch @panic("out of memory");
        } else if (mant != 0) {
            const shift: usize = @intCast(-exp);
            var half = Big.initSet(allocator, @as(u32, 1)) catch @panic("out of memory");
            defer half.deinit();

            half.shiftLeft(&half, shift - 1) catch @panic("out of memory");
            scaled.add(&scaled, &half) catch @panic("out of memory");
            scaled.shiftRight(&scaled, shift) catch @panic("out of memory");
        }

        const raw_digits = scaled.toString(allocator, 10, .lower) catch @panic("out of memory");
        defer allocator.free(raw_digits);

        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(allocator);

        if (neg) out.append(allocator, '-') catch @panic("out of memory");
        if (digits == 0) {
            out.appendSlice(allocator, raw_digits) catch @panic("out of memory");
        } else if (raw_digits.len <= digits) {
            out.appendSlice(allocator, "0.") catch @panic("out of memory");
            for (0..digits - raw_digits.len) |_| out.append(allocator, '0') catch @panic("out of memory");
            out.appendSlice(allocator, raw_digits) catch @panic("out of memory");
        } else {
            const split = raw_digits.len - digits;
            out.appendSlice(allocator, raw_digits[0..split]) catch @panic("out of memory");
            out.append(allocator, '.') catch @panic("out of memory");
            out.appendSlice(allocator, raw_digits[split..]) catch @panic("out of memory");
        }

        return String.adopt(out.toOwnedSlice(allocator) catch @panic("out of memory"));
    }

    fn toFixed(n: f64, args: []const V) V {
        const raw =
            if (args.len == 0 or args[0].isUndef())
                0.0
            else
                Builtins.integer(args[0]);
        if (!std.math.isFinite(raw) or raw < 0 or raw > 100)
            return Flow.throwError("RangeError", "toFixed() digits argument must be between 0 and 100");
        if (std.math.isNan(n)) return str("NaN");
        if (std.math.isInf(n)) {
            return str(if (n < 0) "-Infinity" else "Infinity");
        }
        if (@abs(n) >= 1e21) return fastNumStr(n);
        return formatFixed(n, @intFromFloat(raw));
    }

    fn numberMethod(comptime name: []const u8, n: f64, args: []const V) V {
        if (comptime eq(u8, name, "toFixed")) return toFixed(n, args);
        if (comptime feat.obj_extra) {
            if (comptime eq(u8, name, "toExponential")) {
                return NumberFmt.toExponential(n, args);
            }

            if (comptime eq(u8, name, "toPrecision")) return NumberFmt.toPrecision(n, args);
        }

        if (comptime eq(u8, name, "toString")) {
            const raw =
                if (args.len == 0 or args[0].isUndef())
                    10.0
                else
                    Builtins.integer(args[0]);
            if (!std.math.isFinite(raw) or raw < 2 or raw > 36)
                return Flow.throwError("RangeError", "toString() radix must be between 2 and 36");
            const radix: u8 = @intFromFloat(raw);
            if (radix == 10) {
                return fastNumStr(n);
            } else {
                return formatRadix(n, radix);
            }
        }

        fail("unsupported number method");
    }

    fn mathExtra(comptime name: []const u8, args: []const V) V {
        if (comptime eq(u8, name, "random")) return mathRandom();
        if (comptime eq(u8, name, "hypot")) {
            var max_val: f64 = 0;
            var has_nan = false;
            for (args) |v| {
                const x = @abs(v.numeric());
                if (std.math.isInf(x)) return num(inf);
                if (std.math.isNan(x)) {
                    has_nan = true;
                } else if (x > max_val) max_val = x;
            }

            if (has_nan) return num(nan);
            if (max_val == 0) return num(0);
            var sum: f64 = 0;
            for (args) |v| {
                const scaled = v.numeric() / max_val;
                sum += scaled * scaled;
            }

            return num(max_val * @sqrt(sum));
        }

        const x = Builtins.arg(args, 0).numeric();
        if (comptime eq(u8, name, "clz32")) return num(@floatFromInt(@clz(toUint32(x))));
        if (comptime eq(u8, name, "imul")) {
            const a: i32 = @bitCast(toUint32(x));
            const b: i32 = @bitCast(toUint32(Builtins.arg(args, 1).numeric()));
            return num(@floatFromInt(a *% b));
        }

        if (comptime eq(u8, name, "fround")) {
            if (std.math.isNan(x) or std.math.isInf(x) or x == 0) return num(x);
            return num(@floatCast(@as(f32, @floatCast(x))));
        }

        if (comptime eq(u8, name, "f16round")) {
            if (std.math.isNan(x) or std.math.isInf(x) or x == 0) return num(x);
            return num(@floatCast(@as(f16, @floatCast(x))));
        }

        if (comptime eq(u8, name, "tan")) return num(@tan(x));
        if (comptime eq(u8, name, "atan2")) {
            return num(std.math.atan2(x, Builtins.arg(args, 1).numeric()));
        }

        const unary_fns = .{
            .{ "cbrt", std.math.cbrt },
            .{ "expm1", std.math.expm1 },
            .{ "log1p", std.math.log1p },
            .{ "asin", std.math.asin },
            .{ "acos", std.math.acos },
            .{ "atan", std.math.atan },
            .{ "sinh", std.math.sinh },
            .{ "cosh", std.math.cosh },
            .{ "tanh", std.math.tanh },
            .{ "asinh", std.math.asinh },
            .{ "acosh", std.math.acosh },
            .{ "atanh", std.math.atanh },
        };
        inline for (unary_fns) |p| {
            if (comptime eq(u8, name, p[0])) return num(p[1](x));
        }

        fail("unknown Math function");
    }

    const copyAscii = NumberConv.copyAscii;
    const dec2 = NumberConv.dec2;
    const digitValue = NumberConv.digitValue;
    const fastNumStr = NumberConv.fastNumStr;
    const fastNumText = NumberConv.fastNumText;
    const formatUint = NumberConv.formatUint;
    const mathRandom = NumberConv.mathRandom;
    const objectToNumber = NumberConv.objectToNumber;
    const parseRadixUnsigned = NumberConv.parseRadixUnsigned;
    const seedRng = NumberConv.seedRng;
    const stringToNumber = NumberConv.stringToNumber;
    const toNumber = NumberConv.toNumber;
    const toUint32 = NumberConv.toUint32;
    const trimStartUtf8 = NumberConv.trimStartUtf8;
    const trimUtf8 = NumberConv.trimUtf8;
    const validDecimal = NumberConv.validDecimal;
    const wsLenAt = NumberConv.wsLenAt;
    const ws_mask = NumberConv.ws_mask;
};
