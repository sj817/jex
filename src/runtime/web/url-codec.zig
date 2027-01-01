// Punycode / IDNA domain encoding helpers for URL API.
// @jex-rt:begin
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const feat = _zls.feat;
const Builtins = _zls.Builtins;
const NodePunycode = _zls.NodePunycode;
const RtHelpers = _zls.RtHelpers;
const String = _zls.String;
const UrlObject = _zls.UrlObject;
const V = _zls.V;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
// @jex-zls:end
pub const UrlCodec = struct {
    fn isForbiddenDomainByte(b: u8) bool {
        return b <= 0x20 or b == 0x7F or std.mem.indexOfScalar(u8, "#%/:<>?@[\\]^|", b) != null;
    }

    fn punyAdapt(delta_in: u32, num_points: u32, first: bool) u32 {
        var delta = if (first) delta_in / 700 else delta_in >> 1;
        delta += delta / num_points;
        var k: u32 = 0;
        while (delta > 455) : (k += 36) delta /= 35;
        return k + (36 * delta) / (delta + 38);
    }

    fn punyDigit(d: u32) u8 {
        return if (d < 26)
            @intCast('a' + d)
        else
            @intCast('0' + (d - 26));
    }

    fn encodePunyLabel(label: []const u8, out: *std.ArrayList(u8)) bool {
        var cps: std.ArrayList(u32) = .empty;
        defer cps.deinit(allocator);
        var idx: usize = 0;
        while (idx < label.len) {
            const n = std.unicode.utf8ByteSequenceLength(label[idx]) catch return false;
            if (idx + n > label.len) return false;
            const cp = std.unicode.utf8Decode(label[idx..][0..n]) catch return false;
            const low: u32 = if (cp >= 'A' and cp <= 'Z') cp + 32 else cp;
            cps.append(allocator, low) catch @panic("out of memory");
            idx += n;
        }

        UrlObject.push(out, "xn--");
        var basic_len: u32 = 0;
        for (cps.items) |cp| if (cp < 0x80) {
            UrlObject.pushCh(out, @intCast(cp));
            basic_len += 1;
        };
        var handled: u32 = basic_len;
        if (basic_len > 0) UrlObject.pushCh(out, '-');
        var cur_n: u32 = 128;
        var delta: u64 = 0;
        var bias: u32 = 72;
        while (handled < cps.items.len) {
            var min_cp: u32 = 0x7FFFFFFF;
            for (cps.items) |cp| if (cp >= cur_n and cp < min_cp) {
                min_cp = cp;
            };
            const step = @as(u64, min_cp - cur_n) * (@as(u64, handled) + 1);
            if (step > 0x7FFFFFFF or delta + step > 0x7FFFFFFF) return false;
            delta += step;
            cur_n = min_cp;
            for (cps.items) |cp| {
                if (cp < cur_n) {
                    delta += 1;
                    if (delta > 0x7FFFFFFF) return false;
                } else if (cp == cur_n) {
                    var q: u32 = @intCast(delta);
                    var k: u32 = 36;
                    while (true) : (k += 36) {
                        const t: u32 = if (k <= bias)
                            1
                        else if (k >= bias + 26)
                            26
                        else
                            k - bias;
                        if (q < t) break;
                        UrlObject.pushCh(out, punyDigit(t + ((q - t) % (36 - t))));
                        q = (q - t) / (36 - t);
                    }

                    UrlObject.pushCh(out, punyDigit(q));
                    bias = punyAdapt(@intCast(delta), handled + 1, handled == basic_len);
                    delta = 0;
                    handled += 1;
                }
            }

            delta += 1;
            cur_n += 1;
        }

        return true;
    }

    fn dotSepLen(s: []const u8, pos: usize) usize {
        if (s[pos] == '.') return 1;
        if (pos + 2 < s.len) {
            if (s[pos] == 0xE3 and s[pos + 1] == 0x80 and s[pos + 2] == 0x82) {
                return 3;
            }

            if (s[pos] == 0xEF and s[pos + 1] == 0xBC and s[pos + 2] == 0x8E) {
                return 3;
            }

            if (s[pos] == 0xEF and s[pos + 1] == 0xBD and s[pos + 2] == 0xA1) {
                return 3;
            }
        }

        return 0;
    }

    fn hostToAscii(raw: []const u8) ?[]u8 {
        for (raw) |b| if (isForbiddenDomainByte(b)) return null;
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(allocator);
        var start: usize = 0;
        var pos: usize = 0;
        while (pos <= raw.len) {
            const slen: usize = if (pos < raw.len) dotSepLen(raw, pos) else 0;
            if (pos == raw.len or slen > 0) {
                const label = raw[start..pos];
                var non_ascii = false;
                for (label) |b| if (b >= 0x80) {
                    non_ascii = true;
                    break;
                };
                if (non_ascii) {
                    if (!encodePunyLabel(label, &out)) return null;
                } else {
                    for (label) |b| UrlObject.pushCh(&out, std.ascii.toLower(b));
                }

                if (pos == raw.len) break;
                UrlObject.pushCh(&out, '.');
                pos += slen;
                start = pos;
                continue;
            }

            pos += 1;
        }

        return out.toOwnedSlice(allocator) catch @panic("out of memory");
    }

    fn convertDomain(args: []const V, comptime to_ascii: bool) V {
        defer Builtins.release(args);
        const a0 = Builtins.arg(args, 0);
        if (a0.isUndef()) return str("");
        const raw = RtHelpers.toWebString(a0);
        defer allocator.free(raw);
        if (raw.len == 0) return str("");
        for (raw) |b| if (isForbiddenDomainByte(b)) return str("");
        if (comptime feat.util_web) {
            const mapped = switch (NodePunycode.mapDomain(raw, to_ascii)) {
                .ok => |bytes| bytes,
                .err => return str(""),
            };
            for (mapped) |*b| {
                if (b.* >= 'A' and b.* <= 'Z') b.* = std.ascii.toLower(b.*);
            }

            return String.adopt(mapped);
        }

        return str("");
    }

    fn domainToASCII(args: []const V) V {
        return convertDomain(args, true);
    }

    fn domainToUnicode(args: []const V) V {
        return convertDomain(args, false);
    }
};
// @jex-rt:end
