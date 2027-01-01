// Native node:punycode RFC 3492 encode, decode, and IDNA domain helpers (NodePunycode).
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const Builtins = _zls.Builtins;
const Collection = _zls.Collection;
const Flow = _zls.Flow;
const NumberBuiltin = _zls.NumberBuiltin;
const RtHelpers = _zls.RtHelpers;
const String = _zls.String;
const V = _zls.V;
const WebGlobals = _zls.WebGlobals;
const fail = _zls.fail;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
// @jex-zls:end

// @jex-rt:begin
pub const NodePunycode = struct {
    const base: u32 = 36;
    const tmin: u32 = 1;
    const tmax: u32 = 26;
    const skew: u32 = 38;
    const damp: u32 = 700;
    const initial_bias: u32 = 72;
    const initial_n: u32 = 128;
    const delimiter: u8 = '-';
    const max_int: u32 = 2147483647;

    const TextArg = struct {
        slice: []const u8,
        owned: bool,

        fn deinit(self: TextArg) void {
            if (self.owned) allocator.free(self.slice);
        }
    };

    const RawErr = enum { overflow, invalid };

    const RawResult = union(enum) { ok: []u8, err: RawErr };

    fn version(args: []const V) V {
        defer Builtins.release(args);
        return str("2.3.1");
    }

    fn readText(args: []const V) TextArg {
        const v = Builtins.arg(args, 0);
        if (v.isStr()) return .{ .slice = v.asStr().bytes, .owned = false };
        if (v.isUndef()) return .{ .slice = "", .owned = false };
        return .{ .slice = WebGlobals.toStringOwned(v), .owned = true };
    }

    fn throwRawErr(err: RawErr) V {
        return switch (err) {
            .overflow => Flow.throwError("RangeError", "Overflow: input needs wider integers to process"),
            .invalid => Flow.throwError("RangeError", "Invalid input"),
        };
    }

    fn adapt(delta_in: u32, num_points: u32, first_time: bool) u32 {
        var delta = if (first_time) delta_in / damp else delta_in >> 1;
        delta += delta / num_points;
        var k: u32 = 0;
        const lim = ((base - tmin) * tmax) >> 1;
        while (delta > lim) : (k += base) {
            delta /= base - tmin;
        }
        return k + ((base - tmin + 1) * delta) / (delta + skew);
    }

    fn digitToBasic(digit: u32) u8 {
        if (digit < 26) {
            return @intCast('a' + digit);
        } else {
            return @intCast('0' + (digit - 26));
        }
    }

    fn basicToDigit(ch: u8) ?u32 {
        if (ch >= '0' and ch <= '9') return ch - '0' + 26;
        if (ch >= 'A' and ch <= 'Z') return ch - 'A';
        if (ch >= 'a' and ch <= 'z') return ch - 'a';
        return null;
    }

    fn decodeUtf8Points(bytes: []const u8) std.ArrayList(u32) {
        var cps: std.ArrayList(u32) = .empty;
        var i: usize = 0;
        while (i < bytes.len) {
            const n = std.unicode.utf8ByteSequenceLength(bytes[i]) catch fail("invalid UTF-8");
            if (i + n > bytes.len) fail("invalid UTF-8");
            const cp = std.unicode.utf8Decode(bytes[i..][0..n]) catch fail("invalid UTF-8");
            cps.append(allocator, cp) catch @panic("out of memory");
            i += n;
        }
        return cps;
    }

    fn ucs2Decode(args: []const V) V {
        defer Builtins.release(args);
        const text = readText(args);
        defer text.deinit();
        var cps = decodeUtf8Points(text.slice);
        defer cps.deinit(allocator);
        var out: std.ArrayList(V) = .empty;
        defer out.deinit(allocator);
        for (cps.items) |cp| {
            out.append(allocator, num(@floatFromInt(cp))) catch @panic("out of memory");
        }
        return Collection.make(true, out.items);
    }

    fn ucs2Encode(args: []const V) V {
        defer Builtins.release(args);
        const arr = Builtins.arg(args, 0);
        if (!arr.isCol() or arr.asCol().kind != .array) {
            return RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"array\" argument must be an instance of Array",
            );
        }
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(allocator);
        for (arr.asCol().items) |el| {
            const n = NumberBuiltin.toNumber(el);
            if (!std.math.isFinite(n) or @trunc(n) != n or n < 0 or n > 0x10FFFF) {
                return Flow.throwError("RangeError", "Invalid code point");
            }
            const cp: u21 = @intFromFloat(n);
            if (cp >= 0xD800 and cp <= 0xDFFF) {
                return Flow.throwError("RangeError", "Invalid code point");
            }
            var enc: [4]u8 = undefined;
            const len = std.unicode.utf8Encode(cp, &enc) catch
                return Flow.throwError("RangeError", "Invalid code point");
            out.appendSlice(allocator, enc[0..len]) catch @panic("out of memory");
        }
        return String.adopt(out.toOwnedSlice(allocator) catch @panic("out of memory"));
    }

    fn encodeRaw(input: []const u8) RawResult {
        var cps = decodeUtf8Points(input);
        defer cps.deinit(allocator);
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(allocator);
        for (cps.items) |cp| {
            if (cp < 0x80) out.append(allocator, @intCast(cp)) catch @panic("out of memory");
        }
        const basic_len: u32 = @intCast(out.items.len);
        var handled: u32 = basic_len;
        if (basic_len > 0) out.append(allocator, delimiter) catch @panic("out of memory");
        var n: u32 = initial_n;
        var delta: u64 = 0;
        var bias: u32 = initial_bias;
        while (handled < cps.items.len) {
            var m: u32 = max_int;
            for (cps.items) |cp| {
                if (cp >= n and cp < m) m = cp;
            }
            const step = @as(u64, m - n) * (@as(u64, handled) + 1);
            if (step > max_int or delta + step > max_int) return .{ .err = .overflow };
            delta += step;
            n = m;
            for (cps.items) |cp| {
                if (cp < n) {
                    delta += 1;
                    if (delta > max_int) return .{ .err = .overflow };
                } else if (cp == n) {
                    var q: u32 = @intCast(delta);
                    var k: u32 = base;
                    while (true) : (k += base) {
                        const t: u32 =
                            if (k <= bias)
                                tmin
                            else if (k >= bias + tmax)
                                tmax
                            else
                                k - bias;
                        if (q < t) break;
                        const q_minus_t = q - t;
                        const base_minus_t = base - t;
                        out.append(allocator, digitToBasic(t + (q_minus_t % base_minus_t))) catch
                            @panic("out of memory");
                        q = q_minus_t / base_minus_t;
                    }
                    out.append(allocator, digitToBasic(q)) catch @panic("out of memory");
                    bias = adapt(@intCast(delta), handled + 1, handled == basic_len);
                    delta = 0;
                    handled += 1;
                }
            }
            delta += 1;
            n += 1;
        }
        return .{ .ok = out.toOwnedSlice(allocator) catch @panic("out of memory") };
    }

    fn decodeRaw(input: []const u8) RawResult {
        const basic: usize = std.mem.lastIndexOfScalar(u8, input, delimiter) orelse 0;
        var out_cps: std.ArrayList(u32) = .empty;
        defer out_cps.deinit(allocator);
        for (input[0..basic]) |b| {
            if (b >= 0x80) return .{ .err = .invalid };
            out_cps.append(allocator, b) catch @panic("out of memory");
        }
        var index: usize = if (basic > 0) basic + 1 else 0;
        var n: u32 = initial_n;
        var i: u64 = 0;
        var bias: u32 = initial_bias;
        while (index < input.len) {
            if (i > max_int) return .{ .err = .overflow };
            const oldi = i;
            var w: u64 = 1;
            var k: u32 = base;
            while (true) : (k += base) {
                if (index >= input.len) return .{ .err = .invalid };
                const digit = basicToDigit(input[index]) orelse return .{ .err = .invalid };
                index += 1;
                if (digit > (max_int - i) / w) return .{ .err = .overflow };
                i += @as(u64, digit) * w;
                const t: u32 =
                    if (k <= bias)
                        tmin
                    else if (k >= bias + tmax)
                        tmax
                    else
                        k - bias;
                if (digit < t) break;
                const base_minus_t: u64 = base - t;
                if (w > max_int / base_minus_t) return .{ .err = .overflow };
                w *= base_minus_t;
            }
            const out_len: u64 = out_cps.items.len + 1;
            bias = adapt(@intCast(i - oldi), @intCast(out_len), oldi == 0);
            const n_inc = i / out_len;
            if (n_inc > max_int - n) return .{ .err = .overflow };
            n += @intCast(n_inc);
            if (n > 0x10FFFF or (n >= 0xD800 and n <= 0xDFFF)) return .{ .err = .invalid };
            i %= out_len;
            out_cps.insert(allocator, @intCast(i), n) catch @panic("out of memory");
            i += 1;
        }
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(allocator);
        for (out_cps.items) |cp| {
            var enc: [4]u8 = undefined;
            const len = std.unicode.utf8Encode(@intCast(cp), &enc) catch return .{ .err = .invalid };
            out.appendSlice(allocator, enc[0..len]) catch @panic("out of memory");
        }
        return .{ .ok = out.toOwnedSlice(allocator) catch @panic("out of memory") };
    }

    fn encode(args: []const V) V {
        defer Builtins.release(args);
        const text = readText(args);
        defer text.deinit();
        return switch (encodeRaw(text.slice)) {
            .ok => |bytes| String.adopt(bytes),
            .err => |err| throwRawErr(err),
        };
    }

    fn decode(args: []const V) V {
        defer Builtins.release(args);
        const text = readText(args);
        defer text.deinit();
        return switch (decodeRaw(text.slice)) {
            .ok => |bytes| String.adopt(bytes),
            .err => |err| throwRawErr(err),
        };
    }

    fn sepLenAt(s: []const u8, pos: usize) usize {
        if (s[pos] == '.') return 1;
        if (pos + 2 < s.len) {
            if (s[pos] == 0xE3 and s[pos + 1] == 0x80 and s[pos + 2] == 0x82) return 3;
            if (s[pos] == 0xEF and s[pos + 1] == 0xBC and s[pos + 2] == 0x8E) return 3;
            if (s[pos] == 0xEF and s[pos + 1] == 0xBD and s[pos + 2] == 0xA1) return 3;
        }
        return 0;
    }

    fn hasNonAscii(s: []const u8) bool {
        for (s) |b| {
            if (b >= 0x80) return true;
        }
        return false;
    }

    fn toAsciiLowerCopy(s: []const u8) []u8 {
        const out = allocator.dupe(u8, s) catch @panic("out of memory");
        for (out) |*b| {
            if (b.* >= 'A' and b.* <= 'Z') b.* = std.ascii.toLower(b.*);
        }
        return out;
    }

    fn mapDomain(input: []const u8, to_ascii: bool) RawResult {
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(allocator);
        var domain = input;
        if (std.mem.indexOfScalar(u8, input, '@')) |at_pos| {
            out.appendSlice(allocator, input[0 .. at_pos + 1]) catch @panic("out of memory");
            domain = input[at_pos + 1 ..];
        }
        var label_start: usize = 0;
        var pos: usize = 0;
        while (pos <= domain.len) {
            const slen: usize = if (pos < domain.len) sepLenAt(domain, pos) else 0;
            if (pos == domain.len or slen > 0) {
                const label = domain[label_start..pos];
                if (to_ascii) {
                    if (hasNonAscii(label)) {
                        const lowered = toAsciiLowerCopy(label);
                        defer allocator.free(lowered);
                        switch (encodeRaw(lowered)) {
                            .ok => |enc| {
                                defer allocator.free(enc);
                                out.appendSlice(allocator, "xn--") catch @panic("out of memory");
                                out.appendSlice(allocator, enc) catch @panic("out of memory");
                            },
                            .err => |err| return .{ .err = err },
                        }
                    } else {
                        out.appendSlice(allocator, label) catch @panic("out of memory");
                    }
                } else {
                    if (label.len >= 4 and std.ascii.eqlIgnoreCase(label[0..4], "xn--")) {
                        const lowered = toAsciiLowerCopy(label[4..]);
                        defer allocator.free(lowered);
                        switch (decodeRaw(lowered)) {
                            .ok => |dec| {
                                defer allocator.free(dec);
                                out.appendSlice(allocator, dec) catch @panic("out of memory");
                            },
                            .err => |err| return .{ .err = err },
                        }
                    } else {
                        out.appendSlice(allocator, label) catch @panic("out of memory");
                    }
                }
                if (pos == domain.len) break;
                out.append(allocator, '.') catch @panic("out of memory");
                pos += slen;
                label_start = pos;
                continue;
            }
            pos += 1;
        }
        return .{ .ok = out.toOwnedSlice(allocator) catch @panic("out of memory") };
    }

    fn toASCII(args: []const V) V {
        defer Builtins.release(args);
        const text = readText(args);
        defer text.deinit();
        return switch (mapDomain(text.slice, true)) {
            .ok => |bytes| String.adopt(bytes),
            .err => |err| throwRawErr(err),
        };
    }

    fn toUnicode(args: []const V) V {
        defer Builtins.release(args);
        const text = readText(args);
        defer text.deinit();
        return switch (mapDomain(text.slice, false)) {
            .ok => |bytes| String.adopt(bytes),
            .err => |err| throwRawErr(err),
        };
    }
};
// @jex-rt:end
