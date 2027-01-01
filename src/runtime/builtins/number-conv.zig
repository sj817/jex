// Number string formatting, RNG, and string-to-number conversion helpers.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const feat = _zls.feat;
const Flow = _zls.Flow;
const NumberBuiltin = _zls.NumberBuiltin;
const String = _zls.String;
const SymbolRuntime = _zls.SymbolRuntime;
const V = _zls.V;
const ascii_chars = _zls.ascii_chars;
const fail = _zls.fail;
const num = _zls.num;
const str = _zls.str;
var global_io: std.Io = undefined;
var pending: ?V = null;
// @jex-zls:end
pub const NumberConv = struct {
    const isSpaceUnit = NumberBuiltin.isSpaceUnit;
    const isAsciiWs = NumberBuiltin.isAsciiWs;
    const eq = NumberBuiltin.eq;
    const inf = NumberBuiltin.inf;
    const nan = NumberBuiltin.nan;

    const ws_mask: u64 = (@as(u64, 1) << 0x09) | (@as(u64, 1) << 0x0A) |
        (@as(u64, 1) << 0x0B) | (@as(u64, 1) << 0x0C) |
        (@as(u64, 1) << 0x0D) | (@as(u64, 1) << 0x20);

    const dec2 = "00010203040506070809101112131415161718192021222324252627282930313233343536373839404142434445464748495051525354555657585960616263646566676869707172737475767778798081828384858687888990919293949596979899";

    var rng_seeded: bool = false;

    var rng_state: [4]u64 = .{ 0, 0, 0, 0 };

    fn copyAscii(src: []const u8) V {
        if (src.len <= 1) {
            if (src.len == 0) {
                return str("");
            } else {
                return str(ascii_chars[src[0]..][0..1]);
            }
        }

        if (!use_arc) return String.copy(src);
        const mem = String.allocInline(src.len);
        @memcpy(mem.dst, src);
        return String.finishInline(mem, src.len, 1);
    }

    fn formatUint(v: u64, buf: *[24]u8, neg: bool) []const u8 {
        var pos: usize = 24;
        var n = v;
        while (n >= 100) : (n /= 100) {
            pos -= 2;
            @memcpy(buf[pos..][0..2], dec2[@as(usize, @intCast(n % 100)) * 2 ..][0..2]);
        }

        if (n >= 10) {
            pos -= 2;
            @memcpy(buf[pos..][0..2], dec2[@as(usize, @intCast(n)) * 2 ..][0..2]);
        } else {
            pos -= 1;
            buf[pos] = '0' + @as(u8, @intCast(n));
        }

        if (neg) {
            pos -= 1;
            buf[pos] = '-';
        }

        return buf[pos..24];
    }

    fn fastNumText(n: f64, buf: *[64]u8) []const u8 {
        if (n == 0) return "0";
        if (n >= -9007199254740991.0 and n <= 9007199254740991.0 and @trunc(n) == n) {
            const neg = n < 0;
            const mag: u64 = @intFromFloat(@abs(n));
            if (mag < 100 and !neg) {
                if (mag < 10) {
                    return ascii_chars['0' + @as(usize, @intCast(mag)) ..][0..1];
                } else {
                    return dec2[@as(usize, @intCast(mag)) * 2 ..][0..2];
                }
            }

            return formatUint(mag, buf[0..24], neg);
        }

        return num(n).text(buf);
    }

    fn fastNumStr(n: f64) V {
        if (String.fromFloatInt(n)) |sv| return sv;
        if (n >= 0 and n < 100 and @trunc(n) == n) {
            const u: usize = @intFromFloat(n);
            const s: []const u8 =
                if (u < 10)
                    ascii_chars['0' + u ..][0..1]
                else
                    dec2[u * 2 ..][0..2];
            return String.immShort(s) orelse str(s);
        }

        var buf: [64]u8 = undefined;
        const s = fastNumText(n, &buf);
        if (std.math.isNan(n) or std.math.isInf(n)) return str(s);
        return copyAscii(s);
    }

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

    fn wsLenAt(bytes: []const u8, pos: usize) usize {
        const b = bytes[pos];
        if (b < 0x80) {
            if (isAsciiWs(b)) {
                return 1;
            } else {
                return 0;
            }
        }

        const len = std.unicode.utf8ByteSequenceLength(b) catch return 0;
        if (pos + len > bytes.len) return 0;
        const cp = std.unicode.utf8Decode(bytes[pos..][0..len]) catch return 0;
        if (cp <= 0xFFFF and isSpaceUnit(@intCast(cp))) return len;
        return 0;
    }

    fn trimStartUtf8(bytes: []const u8) []const u8 {
        var i: usize = 0;
        while (i < bytes.len) {
            const step = wsLenAt(bytes, i);
            if (step == 0) break;
            i += step;
        }

        return bytes[i..];
    }

    fn trimUtf8(bytes: []const u8) []const u8 {
        const t = trimStartUtf8(bytes);
        var end = t.len;
        while (end > 0) {
            var pos = end - 1;
            if (t[pos] < 0x80) {
                if (!isAsciiWs(t[pos])) break;
                end = pos;
                continue;
            }

            while (pos > 0 and (t[pos] & 0xC0) == 0x80) pos -= 1;
            if (wsLenAt(t[0..end], pos) != end - pos) break;
            end = pos;
        }

        return t[0..end];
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
        const c = v.asCol();
        if (c.kind == .object) {
            if (comptime feat.symbol) {
                if (c.lookupSymbol(SymbolRuntime.TO_PRIMITIVE_ID)) |tp| {
                    if (tp.*.isCall()) {
                        const pv = tp.asCall().callWithReceiver(v, &.{str("number")});
                        defer pv.drop();

                        if (pending != null) return nan;
                        if (!pv.isCol() and !pv.isCall()) return toNumber(pv);
                        _ = Flow.throwError("TypeError", "Cannot convert object to primitive value");
                        return nan;
                    }
                }
            }

            if (comptime feat.async_rt) {
                if (c.lookup("\x00timer_id")) |id_sl| {
                    if (id_sl.*.isNum()) {
                        return id_sl.asNum();
                    }
                }
            }
        }

        fail("collection coercion");
    }

    fn toNumber(v: V) f64 {
        return switch (v.view()) {
            .str => |s| stringToNumber(s.bytes),
            else => v.numeric(),
        };
    }

    fn toUint32(x: f64) u32 {
        if (!std.math.isFinite(x) or x == 0) return 0;
        return @intFromFloat(@mod(@trunc(x), 4294967296.0));
    }
};
