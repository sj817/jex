// Exact ECMA-262 Number.prototype.toExponential and Number.prototype.toPrecision formatting.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const feat = _zls.feat;
const Builtins = _zls.Builtins;
const Collection = _zls.Collection;
const Flow = _zls.Flow;
const NumberBuiltin = _zls.NumberBuiltin;
const String = _zls.String;
const V = _zls.V;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var pending: ?V = null;
// @jex-zls:end
pub const NumberFmt = struct {
    const Big = std.math.big.int.Managed;
    const SigResult = struct { digits: []u8, exp10: i32 };

    fn toIntOrInf(v: V) f64 {
        const x = NumberBuiltin.toNumber(v);
        if (std.math.isNan(x)) {
            return 0.0;
        } else {
            return @trunc(x);
        }
    }

    fn powSmall(base_val: u32, exp: usize) Big {
        var base = Big.initSet(allocator, base_val) catch @panic("out of memory");
        defer base.deinit();

        var res = Big.initSet(allocator, @as(u32, 1)) catch @panic("out of memory");
        res.pow(&base, @intCast(exp)) catch @panic("out of memory");
        return res;
    }

    fn roundSignificant(mag: f64, sig: usize) SigResult {
        const bits: u64 = @bitCast(mag);
        const raw_exp: u11 = @truncate(bits >> 52);
        const raw_mant: u64 = bits & 0x000FFFFFFFFFFFFF;
        const mant: u64 =
            if (raw_exp == 0)
                raw_mant
            else
                (@as(u64, 1) << 52) | raw_mant;
        const bin_exp: i32 = if (raw_exp == 0) -1074 else @as(i32, raw_exp) - 1075;

        var e: i32 = @intFromFloat(@floor(@log10(mag)));
        var u = Big.initSet(allocator, mant) catch @panic("out of memory");
        defer u.deinit();

        var v = Big.initSet(allocator, @as(u32, 1)) catch @panic("out of memory");
        defer v.deinit();

        const p2: i32 = bin_exp - e;
        if (p2 > 0) {
            u.shiftLeft(&u, @intCast(p2)) catch @panic("out of memory");
        } else if (p2 < 0) {
            v.shiftLeft(&v, @intCast(-p2)) catch @panic("out of memory");
        }

        const p5: i32 = -e;
        if (p5 > 0) {
            var f5 = powSmall(5, @intCast(p5));
            defer f5.deinit();

            u.mul(&u, &f5) catch @panic("out of memory");
        } else if (p5 < 0) {
            var f5 = powSmall(5, @intCast(-p5));
            defer f5.deinit();

            v.mul(&v, &f5) catch @panic("out of memory");
        }

        var ten = Big.initSet(allocator, @as(u32, 10)) catch @panic("out of memory");
        defer ten.deinit();

        while (u.order(v) == .lt) {
            e -= 1;
            u.mul(&u, &ten) catch @panic("out of memory");
        }

        var ten_v = Big.init(allocator) catch @panic("out of memory");
        defer ten_v.deinit();

        ten_v.mul(&v, &ten) catch @panic("out of memory");
        while (u.order(ten_v) != .lt) {
            e += 1;
            v.mul(&v, &ten) catch @panic("out of memory");
            ten_v.mul(&ten_v, &ten) catch @panic("out of memory");
        }

        if (sig > 1) {
            var scale = powSmall(10, sig - 1);
            defer scale.deinit();

            u.mul(&u, &scale) catch @panic("out of memory");
        }

        var q = Big.init(allocator) catch @panic("out of memory");
        defer q.deinit();

        var r = Big.init(allocator) catch @panic("out of memory");
        defer r.deinit();

        q.divTrunc(&r, &u, &v) catch @panic("out of memory");
        r.shiftLeft(&r, 1) catch @panic("out of memory");
        if (r.order(v) != .lt) {
            var one = Big.initSet(allocator, @as(u32, 1)) catch @panic("out of memory");
            defer one.deinit();

            q.add(&q, &one) catch @panic("out of memory");
        }

        const raw = q.toString(allocator, 10, .lower) catch @panic("out of memory");
        if (raw.len > sig) {
            e += 1;
            const trimmed = allocator.dupe(u8, raw[0..sig]) catch @panic("out of memory");
            allocator.free(raw);
            return .{ .digits = trimmed, .exp10 = e };
        }

        return .{ .digits = raw, .exp10 = e };
    }

    fn appendExp(out: *std.ArrayList(u8), neg: bool, digits: []const u8, exp10: i32) void {
        if (neg) out.append(allocator, '-') catch @panic("out of memory");
        out.append(allocator, digits[0]) catch @panic("out of memory");
        if (digits.len > 1) {
            out.append(allocator, '.') catch @panic("out of memory");
            out.appendSlice(allocator, digits[1..]) catch @panic("out of memory");
        }

        out.append(allocator, 'e') catch @panic("out of memory");
        const sign_ch: u8 = if (exp10 >= 0) '+' else '-';
        out.append(allocator, sign_ch) catch @panic("out of memory");
        var ebuf: [16]u8 = undefined;
        const abs_e: u32 = @abs(exp10);
        const es = std.fmt.bufPrint(&ebuf, "{d}", .{abs_e}) catch unreachable;
        out.appendSlice(allocator, es) catch @panic("out of memory");
    }

    fn toExponentialShortest(neg: bool, mag: f64) V {
        var buf: [64]u8 = undefined;
        const s = std.fmt.bufPrint(&buf, "{e}", .{mag}) catch unreachable;
        const e_idx = std.mem.indexOfScalar(u8, s, 'e') orelse unreachable;
        const exp10 = std.fmt.parseInt(i32, s[e_idx + 1 ..], 10) catch unreachable;
        var dbuf: [32]u8 = undefined;
        var dlen: usize = 0;
        for (s[0..e_idx]) |ch| {
            if (ch == '.') continue;
            dbuf[dlen] = ch;
            dlen += 1;
        }

        while (dlen > 1 and dbuf[dlen - 1] == '0') dlen -= 1;
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(allocator);

        appendExp(&out, neg, dbuf[0..dlen], exp10);
        return String.adopt(out.toOwnedSlice(allocator) catch @panic("out of memory"));
    }

    fn toExponential(n: f64, args: []const V) V {
        const has_digits = args.len > 0 and !args[0].isUndef();
        const raw_f = if (has_digits) toIntOrInf(args[0]) else 0.0;
        if (std.math.isNan(n)) return str("NaN");
        if (std.math.isInf(n)) {
            return str(if (n < 0) "-Infinity" else "Infinity");
        }
        if (has_digits and (!std.math.isFinite(raw_f) or raw_f < 0 or raw_f > 100))
            return Flow.throwError("RangeError", "toExponential() argument must be between 0 and 100");
        if (n == 0) {
            if (!has_digits or raw_f == 0) return str("0e+0");
            const d: usize = @intFromFloat(raw_f);
            var out: std.ArrayList(u8) = .empty;
            defer out.deinit(allocator);

            out.appendSlice(allocator, "0.") catch @panic("out of memory");
            for (0..d) |_| out.append(allocator, '0') catch @panic("out of memory");
            out.appendSlice(allocator, "e+0") catch @panic("out of memory");
            return String.adopt(out.toOwnedSlice(allocator) catch @panic("out of memory"));
        }

        const neg = n < 0;
        const mag = @abs(n);
        if (!has_digits) return toExponentialShortest(neg, mag);
        const d: usize = @intFromFloat(raw_f);
        const res = roundSignificant(mag, d + 1);
        defer allocator.free(res.digits);

        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(allocator);

        appendExp(&out, neg, res.digits, res.exp10);
        return String.adopt(out.toOwnedSlice(allocator) catch @panic("out of memory"));
    }

    fn toPrecision(n: f64, args: []const V) V {
        if (args.len == 0 or args[0].isUndef()) {
            if (n == 0) return str("0");
            var buf: [64]u8 = undefined;
            return String.adopt(allocator.dupe(u8, num(n).text(&buf)) catch @panic("out of memory"));
        }

        const raw_p = toIntOrInf(args[0]);
        if (std.math.isNan(n)) return str("NaN");
        if (std.math.isInf(n)) {
            return str(if (n < 0) "-Infinity" else "Infinity");
        }
        if (!std.math.isFinite(raw_p) or raw_p < 1 or raw_p > 100)
            return Flow.throwError("RangeError", "toPrecision() argument must be between 1 and 100");
        const p: usize = @intFromFloat(raw_p);
        if (n == 0) {
            if (p == 1) return str("0");
            var out: std.ArrayList(u8) = .empty;
            defer out.deinit(allocator);

            out.appendSlice(allocator, "0.") catch @panic("out of memory");
            const zeros = p - 1;
            for (0..zeros) |_| out.append(allocator, '0') catch @panic("out of memory");
            return String.adopt(out.toOwnedSlice(allocator) catch @panic("out of memory"));
        }

        const neg = n < 0;
        const res = roundSignificant(@abs(n), p);
        defer allocator.free(res.digits);

        const e = res.exp10;
        const pi: i32 = @intCast(p);
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(allocator);

        if (e < -6 or e >= pi) {
            appendExp(&out, neg, res.digits, e);
        } else if (e == pi - 1) {
            if (neg) out.append(allocator, '-') catch @panic("out of memory");
            out.appendSlice(allocator, res.digits) catch @panic("out of memory");
        } else if (e >= 0) {
            if (neg) out.append(allocator, '-') catch @panic("out of memory");
            const split: usize = @intCast(e + 1);
            out.appendSlice(allocator, res.digits[0..split]) catch @panic("out of memory");
            out.append(allocator, '.') catch @panic("out of memory");
            out.appendSlice(allocator, res.digits[split..]) catch @panic("out of memory");
        } else {
            if (neg) out.append(allocator, '-') catch @panic("out of memory");
            out.appendSlice(allocator, "0.") catch @panic("out of memory");
            const zeros: usize = @intCast(-e - 1);
            for (0..zeros) |_| out.append(allocator, '0') catch @panic("out of memory");
            out.appendSlice(allocator, res.digits) catch @panic("out of memory");
        }

        return String.adopt(out.toOwnedSlice(allocator) catch @panic("out of memory"));
    }

    fn substr(s: []const u16, args: []const V) V {
        const limit: f64 = @floatFromInt(s.len);
        const start_arg = Builtins.arg(args, 0);
        const raw_s =
            if (start_arg.isUndef())
                0.0
            else
                NumberBuiltin.toNumber(start_arg);
        var start_f: f64 = if (std.math.isNan(raw_s)) 0.0 else @trunc(raw_s);
        if (start_f < 0) {
            start_f += limit;
            if (start_f < 0) start_f = 0;
        }

        if (start_f >= limit) return V.empty_str;
        const start: usize = @intFromFloat(start_f);
        const rem = s.len - start;
        const len_arg = Builtins.arg(args, 1);
        const count: usize = blk: {
            if (len_arg.isUndef()) break :blk rem;
            const raw_l = NumberBuiltin.toNumber(len_arg);
            const len_f = if (std.math.isNan(raw_l)) 0.0 else @trunc(raw_l);
            if (len_f <= 0) break :blk 0;
            if (!std.math.isFinite(len_f)) break :blk rem;
            break :blk @min(rem, @as(usize, @intFromFloat(@min(len_f, @as(f64, @floatFromInt(rem))))));
        };
        if (count == 0) return V.empty_str;
        return Builtins.fromUnits(s[start..][0..count]);
    }

    fn appendRawValue(out: *std.ArrayList(u8), v: V) bool {
        if (v.isStr()) {
            out.appendSlice(allocator, v.asStr().bytes) catch @panic("out of memory");
            return true;
        }

        if (comptime feat.symbol) {
            if (v.isCol() and v.asCol().kind == .symbol) {
                _ = Flow.throwError("TypeError", "Cannot convert a Symbol value to a string");
                return false;
            }
        }

        const s = NumberBuiltin.stringCall(&.{v.read()});
        defer s.drop();

        if (pending != null) return false;
        out.appendSlice(allocator, s.asStr().bytes) catch @panic("out of memory");
        return true;
    }

    fn stringRaw(args: []const V) V {
        defer Builtins.release(args);

        const tmpl = Builtins.arg(args, 0);
        if (tmpl.isNil() or tmpl.isUndef())
            return Flow.throwError("TypeError", "Cannot convert undefined or null to object");
        const raw_val: V = if (tmpl.isCol() and (tmpl.asCol().kind == .object or tmpl.asCol().kind == .array))
            Collection.getBorrowed(tmpl, str("raw"))
        else
            .undef;
        defer raw_val.drop();

        if (pending != null) return .undef;
        if (raw_val.isNil() or raw_val.isUndef())
            return Flow.throwError("TypeError", "Cannot convert undefined or null to object");
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(allocator);

        if (raw_val.isCol() and raw_val.asCol().kind == .array) {
            const items = raw_val.asCol().items;
            for (items, 0..) |seg, k| {
                if (!appendRawValue(&out, seg)) return .undef;
                if (k + 1 < items.len and k + 1 < args.len) {
                    if (!appendRawValue(&out, args[k + 1])) return .undef;
                }
            }
        } else if (raw_val.isStr()) {
            const units = Builtins.units(raw_val.asStr().bytes);
            defer allocator.free(units);

            for (0..units.len) |k| {
                const seg = Builtins.fromUnits(units[k..][0..1]);
                defer seg.drop();

                out.appendSlice(allocator, seg.asStr().bytes) catch @panic("out of memory");
                if (k + 1 < units.len and k + 1 < args.len) {
                    if (!appendRawValue(&out, args[k + 1])) return .undef;
                }
            }
        } else if (raw_val.isCol() and raw_val.asCol().kind == .object) {
            const len_v = Collection.getBorrowed(raw_val, str("length"));
            defer len_v.drop();

            if (pending != null) return .undef;
            const raw_len =
                if (len_v.isUndef())
                    0.0
                else
                    NumberBuiltin.toNumber(len_v);
            const int_len = if (std.math.isNan(raw_len)) 0.0 else @trunc(raw_len);
            const count: usize =
                if (int_len <= 0)
                    0
                else if (!std.math.isFinite(int_len))
                    4294967295
                else
                    @intFromFloat(@min(int_len, 4294967295.0));
            for (0..count) |k| {
                const seg = Collection.getBorrowed(raw_val, Builtins.size(k));
                defer seg.drop();

                if (pending != null) return .undef;
                if (!appendRawValue(&out, seg)) return .undef;
                if (k + 1 < count and k + 1 < args.len) {
                    if (!appendRawValue(&out, args[k + 1])) return .undef;
                }
            }
        }

        if (out.items.len == 0) return str("");
        return String.adopt(out.toOwnedSlice(allocator) catch @panic("out of memory"));
    }
};
