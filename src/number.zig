// Native Number, Boolean, String conversions, parseInt/parseFloat, toFixed/toString and Math extensions.
const NumberBuiltin = struct {
    const eq = std.mem.eql;
    const nan = std.math.nan(f64);
    const inf = std.math.inf(f64);
    const spaces = [_]u16{ 9, 10, 11, 12, 13, 32, 160, 0x1680, 0x2000, 0x2001, 0x2002, 0x2003, 0x2004, 0x2005, 0x2006, 0x2007, 0x2008, 0x2009, 0x200a, 0x2028, 0x2029, 0x202f, 0x205f, 0x3000, 0xfeff };
    var rng_seeded: bool = false;
    var rng_state: [4]u64 = .{ 0, 0, 0, 0 };

    fn seedRng() void {
        var raw: [32]u8 = undefined;
        global_io.randomSecure(&raw) catch global_io.random(&raw);
        for (0..4) |i| rng_state[i] = std.mem.readInt(u64, raw[i * 8 ..][0..8], .little);
        if ((rng_state[0] | rng_state[1] | rng_state[2] | rng_state[3]) == 0) {
            var z: u64 = @truncate(@as(u96, @bitCast(std.Io.Clock.awake.now(global_io).nanoseconds)));
            for (&rng_state) |*w| {
                z +%= 0x9e3779b97f4a7c15;
                var x = z;
                x = (x ^ (x >> 30)) *% 0xbf58476d1ce4e5b9;
                x = (x ^ (x >> 27)) *% 0x94d049bb133111eb;
                w.* = x ^ (x >> 31);
            }
        }
        rng_seeded = true;
    }
    fn mathRandom() V {
        if (!rng_seeded) seedRng();
        const sum = rng_state[0] +% rng_state[3];
        const result = ((sum << 23) | (sum >> 41)) +% rng_state[0];
        const t = rng_state[1] << 17;
        rng_state[2] ^= rng_state[0];
        rng_state[3] ^= rng_state[1];
        rng_state[1] ^= rng_state[2];
        rng_state[0] ^= rng_state[3];
        rng_state[2] ^= t;
        rng_state[3] = (rng_state[3] << 45) | (rng_state[3] >> 19);
        return num(@as(f64, @floatFromInt(result >> 11)) * (1.0 / 9007199254740992.0));
    }

    fn isSpaceUnit(u: u16) bool {
        for (spaces) |sp| if (u == sp) return true;
        return false;
    }
    fn trimUtf8(bytes: []const u8) []const u8 {
        var start: usize = 0;
        while (start < bytes.len) {
            const len = std.unicode.utf8ByteSequenceLength(bytes[start]) catch break;
            if (start + len > bytes.len) break;
            const cp = std.unicode.utf8Decode(bytes[start..][0..len]) catch break;
            if (cp > 0xFFFF or !isSpaceUnit(@intCast(cp))) break;
            start += len;
        }
        var end = bytes.len;
        while (end > start) {
            var pos = end - 1;
            while (pos > start and (bytes[pos] & 0xC0) == 0x80) pos -= 1;
            const len = std.unicode.utf8ByteSequenceLength(bytes[pos]) catch break;
            if (pos + len != end) break;
            const cp = std.unicode.utf8Decode(bytes[pos..end]) catch break;
            if (cp > 0xFFFF or !isSpaceUnit(@intCast(cp))) break;
            end = pos;
        }
        return bytes[start..end];
    }
    fn trimStartUtf8(bytes: []const u8) []const u8 {
        var start: usize = 0;
        while (start < bytes.len) {
            const len = std.unicode.utf8ByteSequenceLength(bytes[start]) catch break;
            if (start + len > bytes.len) break;
            const cp = std.unicode.utf8Decode(bytes[start..][0..len]) catch break;
            if (cp > 0xFFFF or !isSpaceUnit(@intCast(cp))) break;
            start += len;
        }
        return bytes[start..];
    }
    fn digitValue(c: u8) ?u8 {
        if (c >= '0' and c <= '9') return c - '0';
        if (c >= 'a' and c <= 'z') return c - 'a' + 10;
        if (c >= 'A' and c <= 'Z') return c - 'A' + 10;
        return null;
    }
    fn parseRadixUnsigned(s: []const u8, radix: u8) f64 {
        if (s.len == 0) return nan;
        var val: f64 = 0;
        const base: f64 = @floatFromInt(radix);
        for (s) |c| {
            const d = digitValue(c) orelse return nan;
            if (d >= radix) return nan;
            val = val * base + @as(f64, @floatFromInt(d));
        }
        return val;
    }
    fn validDecimal(s: []const u8) bool {
        var i: usize = 0;
        if (i < s.len and (s[i] == '+' or s[i] == '-')) i += 1;
        const int_start = i;
        while (i < s.len and s[i] >= '0' and s[i] <= '9') i += 1;
        const has_int = i > int_start;
        var has_frac = false;
        if (i < s.len and s[i] == '.') {
            i += 1;
            const frac_start = i;
            while (i < s.len and s[i] >= '0' and s[i] <= '9') i += 1;
            has_frac = i > frac_start;
        }
        if (!has_int and !has_frac) return false;
        if (i < s.len and (s[i] == 'e' or s[i] == 'E')) {
            i += 1;
            if (i < s.len and (s[i] == '+' or s[i] == '-')) i += 1;
            const exp_start = i;
            while (i < s.len and s[i] >= '0' and s[i] <= '9') i += 1;
            if (i == exp_start) return false;
        }
        return i == s.len;
    }
    fn stringToNumber(bytes: []const u8) f64 {
        const s = trimUtf8(bytes);
        if (s.len == 0) return 0.0;
        if (eq(u8, s, "Infinity") or eq(u8, s, "+Infinity")) return inf;
        if (eq(u8, s, "-Infinity")) return -inf;
        if (s.len >= 2 and s[0] == '0') {
            if (s[1] == 'x' or s[1] == 'X') return parseRadixUnsigned(s[2..], 16);
            if (s[1] == 'b' or s[1] == 'B') return parseRadixUnsigned(s[2..], 2);
            if (s[1] == 'o' or s[1] == 'O') return parseRadixUnsigned(s[2..], 8);
        }
        if (!validDecimal(s)) return nan;
        return std.fmt.parseFloat(f64, s) catch nan;
    }
    fn objectToNumber(v: V) f64 {
        const c = v.collection;
        if (c.kind == .object) {
            if (comptime feat.symbol) {
                if (c.lookupSymbol(SymbolRuntime.TO_PRIMITIVE_ID)) |tp| if (tp.* == .callable) {
                    const pv = tp.callable.callWithReceiver(v, &.{str("number")});
                    defer pv.drop();
                    if (pending != null) return nan;
                    if (pv != .collection and pv != .callable) return toNumber(pv);
                    _ = Flow.throwError("TypeError", "Cannot convert object to primitive value");
                    return nan;
                };
            }
            if (comptime feat.async_rt) {
                if (c.lookup("\x00timer_id")) |id_sl| if (id_sl.* == .num) return id_sl.num;
            }
        }
        fail("collection coercion");
    }
    fn toNumber(v: V) f64 {
        return switch (v) {
            .str => |s| stringToNumber(s.bytes),
            else => v.numeric(),
        };
    }
    fn toUint32(x: f64) u32 {
        if (!std.math.isFinite(x) or x == 0) return 0;
        return @intFromFloat(@mod(@trunc(x), 4294967296.0));
    }

    fn booleanCall(args: []const V) V {
        defer Builtins.release(args);
        return boolean(Builtins.arg(args, 0).truthy());
    }
    fn stringCall(args: []const V) V {
        defer Builtins.release(args);
        if (args.len == 0) return str("");
        const v = args[0];
        if (v == .str) return v.read();
        if (comptime feat.bigint) if (v == .collection and v.collection.kind == .bigint) return String.adopt(v.collection.data.bigint.?.toDecimalAlloc());
        if (comptime feat.symbol) if (v == .collection and v.collection.kind == .symbol) return String.adopt(v.collection.data.symbol.?.toStringAlloc());
        if (comptime feat.regex) if (v == .collection and v.collection.kind == .regexp) return RegexBuiltin.formatRegex(v.collection.data.regex.?);
        if (comptime feat.url) {
            if (v == .collection and v.collection.kind == .url) return String.adopt(v.collection.data.url.?.formatHref());
            if (v == .collection and v.collection.kind == .search_params) return String.adopt(v.collection.data.search_params.?.serialize());
        }
        if (comptime feat.binary) if (v == .collection and v.collection.kind == .bytes) {
            const view = v.collection.data.bytes.?;
            return if (view.is_buffer) BufferBuiltin.decodeBytes(view.slice(), .utf8) else BufferOps.joinBytes(view.slice(), .undef);
        };
        if (v == .collection and v.collection.kind == .object) {
            if (comptime feat.symbol) {
                if (v.collection.lookupSymbol(SymbolRuntime.TO_PRIMITIVE_ID)) |tp| if (tp.* == .callable) {
                    const pv = tp.callable.callWithReceiver(v, &.{str("string")});
                    if (pending != null) {
                        pv.drop();
                        return .undef;
                    }
                    if (pv != .collection and pv != .callable) return stringCall(&.{pv});
                    pv.drop();
                    return Flow.throwError("TypeError", "Cannot convert object to primitive value");
                };
            }
            if (comptime feat.async_rt) {
                if (v.collection.lookup("\x00timer_id")) |id_sl| if (id_sl.* == .num) {
                    var tbuf: [64]u8 = undefined;
                    return String.adopt(allocator.dupe(u8, Builtins.asText(id_sl.*, &tbuf)) catch @panic("out of memory"));
                };
            }
        }
        var buf: [64]u8 = undefined;
        return String.adopt(allocator.dupe(u8, Builtins.asText(v, &buf)) catch @panic("out of memory"));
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
        return boolean(v == .num and std.math.isNan(v.num));
    }
    fn numberIsFinite(args: []const V) V {
        defer Builtins.release(args);
        const v = Builtins.arg(args, 0);
        return boolean(v == .num and std.math.isFinite(v.num));
    }
    fn numberIsInteger(args: []const V) V {
        defer Builtins.release(args);
        const v = Builtins.arg(args, 0);
        return boolean(v == .num and std.math.isFinite(v.num) and @trunc(v.num) == v.num);
    }
    fn numberIsSafeInteger(args: []const V) V {
        defer Builtins.release(args);
        const v = Builtins.arg(args, 0);
        return boolean(v == .num and std.math.isFinite(v.num) and @trunc(v.num) == v.num and @abs(v.num) <= 9007199254740991.0);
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
        const raw_radix: i32 = if (args.len < 2 or args[1] == .undef) 0 else @bitCast(toUint32(toNumber(args[1])));
        var radix: u8 = 10;
        if (raw_radix == 0) {
            if (s.len >= 2 and s[0] == '0' and (s[1] == 'x' or s[1] == 'X')) {
                radix = 16;
                s = s[2..];
            }
        } else {
            if (raw_radix < 2 or raw_radix > 36) return num(nan);
            radix = @intCast(raw_radix);
            if (radix == 16 and s.len >= 2 and s[0] == '0' and (s[1] == 'x' or s[1] == 'X')) s = s[2..];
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
        if (std.mem.startsWith(u8, raw[i..], "Infinity")) return num(if (neg) -inf else inf);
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
        if (std.math.isInf(n)) return str(if (n < 0) "-Infinity" else "Infinity");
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
        const mant: u64 = if (raw_exp == 0) raw_mant else (@as(u64, 1) << 52) | raw_mant;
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
        const raw = if (args.len == 0 or args[0] == .undef) 0.0 else Builtins.integer(args[0]);
        if (!std.math.isFinite(raw) or raw < 0 or raw > 100)
            return Flow.throwError("RangeError", "toFixed() digits argument must be between 0 and 100");
        if (std.math.isNan(n)) return str("NaN");
        if (std.math.isInf(n)) return str(if (n < 0) "-Infinity" else "Infinity");
        if (@abs(n) >= 1e21) {
            var buf: [64]u8 = undefined;
            return String.adopt(allocator.dupe(u8, num(n).text(&buf)) catch @panic("out of memory"));
        }
        return formatFixed(n, @intFromFloat(raw));
    }
    fn numberMethod(comptime name: []const u8, n: f64, args: []const V) V {
        if (comptime eq(u8, name, "toFixed")) return toFixed(n, args);
        if (comptime feat.obj_extra) {
            if (comptime eq(u8, name, "toExponential")) return NumberFmt.toExponential(n, args);
            if (comptime eq(u8, name, "toPrecision")) return NumberFmt.toPrecision(n, args);
        }
        if (comptime eq(u8, name, "toString")) {
            const raw = if (args.len == 0 or args[0] == .undef) 10.0 else Builtins.integer(args[0]);
            if (!std.math.isFinite(raw) or raw < 2 or raw > 36)
                return Flow.throwError("RangeError", "toString() radix must be between 2 and 36");
            const radix: u8 = @intFromFloat(raw);
            if (radix == 10) {
                if (n == 0) return str("0");
                var buf: [64]u8 = undefined;
                return String.adopt(allocator.dupe(u8, num(n).text(&buf)) catch @panic("out of memory"));
            }
            return formatRadix(n, radix);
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
                if (std.math.isNan(x)) has_nan = true else if (x > max_val) max_val = x;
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
        if (comptime eq(u8, name, "cbrt")) return num(std.math.cbrt(x));
        if (comptime eq(u8, name, "expm1")) return num(std.math.expm1(x));
        if (comptime eq(u8, name, "log1p")) return num(std.math.log1p(x));
        if (comptime eq(u8, name, "tan")) return num(@tan(x));
        if (comptime eq(u8, name, "asin")) return num(std.math.asin(x));
        if (comptime eq(u8, name, "acos")) return num(std.math.acos(x));
        if (comptime eq(u8, name, "atan")) return num(std.math.atan(x));
        if (comptime eq(u8, name, "atan2")) return num(std.math.atan2(x, Builtins.arg(args, 1).numeric()));
        if (comptime eq(u8, name, "sinh")) return num(std.math.sinh(x));
        if (comptime eq(u8, name, "cosh")) return num(std.math.cosh(x));
        if (comptime eq(u8, name, "tanh")) return num(std.math.tanh(x));
        if (comptime eq(u8, name, "asinh")) return num(std.math.asinh(x));
        if (comptime eq(u8, name, "acosh")) return num(std.math.acosh(x));
        if (comptime eq(u8, name, "atanh")) return num(std.math.atanh(x));
        fail("unknown Math function");
    }
};
