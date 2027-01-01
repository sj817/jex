// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const report_memory = _zls.report_memory;
const NumberBuiltin = _zls.NumberBuiltin;
const SliceObj = _zls.SliceObj;
const SlicePool = _zls.SlicePool;
const String = _zls.String;
const V = _zls.V;
const plus = _zls.plus;
var allocator: std.mem.Allocator = undefined;
var live_bytes: usize = 0;
var peak_bytes: usize = 0;
var pending: ?V = null;
// @jex-zls:end
pub const StringExt = struct {
    const hdrFrontier = String.hdrFrontier;
    const hdrSlabClass = String.hdrSlabClass;
    const setHdrLen = String.setHdrLen;
    const shortAscii = String.shortAscii;

    const allocInlineCap = String.allocInlineCap;
    const immShort = String.immShort;
    const copy = String.copy;
    const copyAscii = String.copyAscii;

    const dropOwnerZero = String.dropOwnerZero;

    fn tryAppendExt(a: *V, ext: *String.ExtHeader, right_bytes: []const u8) bool {
        _ = a;
        if (ext.refs != 1) return false;
        const cur, const old_flag = .{ ext.alloc_len & String.full_mask, ext.alloc_len >> String.len_shift };
        const cap = if (ext.cap != 0) ext.cap else cur;
        const total = cur + right_bytes.len;
        const next_flag: u2 = if (old_flag == 1 and shortAscii(right_bytes))
            1
        else if (old_flag == 2)
            2
        else
            0;

        if (total <= cap) {
            @memcpy(ext.base_ptr[cur..total], right_bytes);
            ext.raw_hash, ext.alloc_len = .{ 0, total | (@as(usize, next_flag) << String.len_shift) };
            return true;
        }
        const new_cap = @max(total, cap * 2);
        const buf = allocator.alloc(u8, new_cap) catch @panic("out of memory");
        @memcpy(buf[0..cur], ext.base_ptr[0..cur]);
        @memcpy(buf[cur..total], right_bytes);
        allocator.free(ext.base_ptr[0..cap]);
        if (report_memory) {
            live_bytes = live_bytes - cap + new_cap;
            peak_bytes = @max(peak_bytes, live_bytes);
        }
        ext.base_ptr, ext.raw_hash, ext.cap = .{ buf.ptr, 0, new_cap };
        ext.alloc_len = total | (@as(usize, next_flag) << String.len_shift);
        return true;
    }

    pub inline fn tryAppend(a: *V, right_bytes: []const u8) bool {
        if (comptime !use_arc) return false;
        const is_heap, const sv = .{ a.isHeapStr(), a.asStr() };
        if (!is_heap and !a.isSliceStr()) return false;
        if (right_bytes.len == 0) return true;
        if ((sv.owner & 1) == 0) return is_heap and tryAppendExt(a, String.extPtr(sv.owner), right_bytes);

        const hdr = String.hdrPtr(sv.owner);
        const cur_raw, const hdr_len = .{ hdr.alloc_len, hdr.alloc_len & String.len_mask };
        if (hdr_len > String.max_shared_alloc) return false;
        const base: [*]u8 = @ptrFromInt((sv.owner & ~@as(usize, 1)) + @sizeOf(String.Header));
        const cap = String.slab_caps[hdrSlabClass(hdr, hdr_len)];
        const cur = sv.bytes.len;
        const old_flag = cur_raw >> String.len_shift;
        const next_flag: u2 = if (old_flag == 1 and shortAscii(right_bytes))
            1
        else if (old_flag == 2)
            2
        else
            0;
        const total = cur + right_bytes.len;
        if (is_heap and hdr.refs == 1) {
            if (total <= cap) {
                @memcpy(base[cur..total], right_bytes);
                const front = if (String.has_frontier and total <= String.max_shared_alloc)
                    total << String.frontier_shift
                else
                    0;
                hdr.raw_hash = 0;
                const fbits = @as(usize, next_flag) << String.len_shift;
                hdr.alloc_len = total | front | (cur_raw & String.cls_mask) | fbits;
                if (report_memory) {
                    live_bytes += right_bytes.len;
                    peak_bytes = @max(peak_bytes, live_bytes);
                }
                return true;
            }
            if (total > String.max_shared_alloc) {
                const new_cap = @max(total, @max(@as(usize, 8192), cur * 2));
                const buf = allocator.alloc(u8, new_cap) catch @panic("out of memory");
                @memcpy(buf[0..cur], base[0..cur]);
                @memcpy(buf[cur..total], right_bytes);
                const ext = allocator.create(String.ExtHeader) catch @panic("out of memory");
                ext.* = .{
                    .refs = 1,
                    .raw_hash = 0,
                    .base_ptr = buf.ptr,
                    .alloc_len = total | (@as(usize, next_flag) << String.len_shift),
                    .cap = new_cap,
                };
                String.trackAlloc(new_cap);
                dropOwnerZero(sv.owner);
                a.* = V.mk(V.TAG_HEAP_STR, @intFromPtr(ext));
                return true;
            }
            const cap_h = @min(@as(usize, String.max_shared_alloc), @max(total, cur * 2));
            const mem = allocInlineCap(total, cap_h);
            @memcpy(mem.dst[0..cur], base[0..cur]);
            @memcpy(mem.dst[cur..total], right_bytes);
            setHdrLen(String.hdrPtr(mem.owner), total, next_flag);
            dropOwnerZero(sv.owner);
            a.* = V.mk(V.TAG_HEAP_STR, mem.owner);
            return true;
        }
        if (comptime String.has_frontier) {
            if (sv.bytes.ptr == base and cur == hdrFrontier(hdr) and total <= cap) {
                @memcpy(base[cur..total], right_bytes);
                hdr.alloc_len = (hdr.alloc_len & (String.len_mask | String.cls_mask)) |
                    (@as(usize, total) << String.frontier_shift) |
                    (@as(usize, next_flag) << String.len_shift);
                if (!is_heap and hdr.refs == 1) {
                    @as(*SliceObj, @ptrFromInt(a.ptrInt())).len = total;
                    return true;
                }
                hdr.refs += 1;
                a.drop();
                const sl = SlicePool.alloc(.{ .ptr = base, .len = total, .owner = sv.owner });
                a.* = V.mk(V.TAG_SLICE_STR, @intFromPtr(sl));
                return true;
            }
        }
        return false;
    }

    inline fn fmtNumPart(f: f64, ibuf: *[16]u8, nbuf: *[64]u8) []const u8 {
        if (f >= -2147483648.0 and f <= 2147483647.0) {
            const iv: i32 = @intFromFloat(f);
            if (@as(f64, @floatFromInt(iv)) == f and !(iv == 0 and std.math.signbit(f))) {
                return String.formatI32(iv, ibuf);
            }
        }
        return NumberBuiltin.fastNumText(f, nbuf);
    }

    fn concatChainSlow(parts: []const V, prefix: []const u8, idx: usize) V {
        @branchHint(.cold);
        var acc = copy(prefix);
        for (parts[idx..]) |p| {
            acc = plus(acc, p.read());
            if (pending != null) {
                acc.drop();
                return .undef;
            }
        }
        return acc;
    }

    inline fn chainEstLen(parts: []const V) ?usize {
        var est: usize = 0;
        for (parts) |p| {
            if (p.isStr()) {
                est += p.asStr().bytes.len;
            } else if (p.isNum()) {
                const f = p.asNum();
                if (f >= -2147483648.0 and f <= 2147483647.0) {
                    est += 11;
                } else {
                    return null;
                }
            } else if (p.isBool()) {
                est += if (p.asBool()) 4 else 5;
            } else if (p.isNil()) {
                est += 4;
            } else if (p.isUndef()) {
                est += 9;
            } else {
                return null;
            }
            if (est > 64) return null;
        }
        return est;
    }

    inline fn chainChunk(p: V, all_ascii: *bool, ibuf: *[16]u8, nbuf: *[64]u8) ?[]const u8 {
        if (p.isStr()) {
            const b = p.asStr().bytes;
            if (all_ascii.* and !(String.isAsciiValue(p) or (p.asStr().owner == 0 and shortAscii(b)))) {
                all_ascii.* = false;
            }
            return b;
        }
        if (p.isNum()) return fmtNumPart(p.asNum(), ibuf, nbuf);
        if (p.isBool()) {
            if (p.asBool()) {
                return "true";
            }
            return "false";
        }
        if (p.isNil()) {
            return "null";
        }
        if (p.isUndef()) {
            return "undefined";
        }
        return null;
    }

    pub fn concatLitIntLit(
        pre: []const u8,
        comptime pre_ascii: bool,
        val: i32,
        post: []const u8,
        comptime post_ascii: bool,
    ) V {
        var ibuf: [16]u8 = undefined;
        const mid = String.formatI32(val, &ibuf);
        const total = pre.len + mid.len + post.len;
        if (total == 0) return V.empty_str;
        if (total <= 2) {
            var buf: [2]u8 = undefined;
            if (pre.len > 0) @memcpy(buf[0..pre.len], pre);
            @memcpy(buf[pre.len..][0..mid.len], mid);
            if (post.len > 0) @memcpy(buf[pre.len + mid.len ..][0..post.len], post);
            if (immShort(buf[0..total])) |sv| return sv;
        }
        const mem = allocInlineCap(total, total);
        if (pre.len > 0) @memcpy(mem.dst[0..pre.len], pre);
        @memcpy(mem.dst[pre.len..][0..mid.len], mid);
        if (post.len > 0) @memcpy(mem.dst[pre.len + mid.len ..], post);
        if (immShort(mem.dst[0..total])) |sv| {
            String.dropInline(mem);
            return sv;
        }
        if (comptime pre_ascii and post_ascii) setHdrLen(String.hdrPtr(mem.owner), total, 1);
        return V.mk(V.TAG_HEAP_STR, mem.owner);
    }

    pub fn concatChain(parts: []const V) V {
        defer for (parts) |p| p.drop();

        if (parts.len == 0) return V.empty_str;
        var nbuf: [64]u8, var ibuf: [16]u8, var all_ascii = .{ undefined, undefined, true };
        if (chainEstLen(parts)) |est| {
            if (est <= 2) {
                var buf: [2]u8 = undefined;
                var pos: usize = 0;
                for (parts) |p| {
                    const ch = chainChunk(p, &all_ascii, &ibuf, &nbuf).?;
                    if (ch.len > 0) @memcpy(buf[pos..][0..ch.len], ch);
                    pos += ch.len;
                }
                if (immShort(buf[0..pos])) |sv| return sv;
            }
            const cap: usize = if (est <= 32) 32 else 64;
            const mem = allocInlineCap(cap, cap);
            const hdr, var pos: usize = .{ String.hdrPtr(mem.owner), 0 };
            if (comptime String.has_frontier) {
                hdr.alloc_len = (hdr.alloc_len & ~String.cls_mask) |
                    (@as(usize, String.slabClass(cap) + 1) << String.cls_shift);
            }
            for (parts) |p| {
                const chunk = chainChunk(p, &all_ascii, &ibuf, &nbuf).?;
                if (chunk.len > 0) @memcpy(mem.dst[pos..][0..chunk.len], chunk);
                pos += chunk.len;
            }
            if (immShort(mem.dst[0..pos])) |sv| {
                String.dropInline(mem);
                return sv;
            }
            if (report_memory) live_bytes = live_bytes - cap + pos;
            setHdrLen(hdr, pos, if (all_ascii) 1 else 0);
            return V.mk(V.TAG_HEAP_STR, mem.owner);
        }

        var sbuf: [512]u8, var pos: usize, var overflow = .{ undefined, 0, false };
        for (parts, 0..) |p, idx| {
            const chunk = chainChunk(p, &all_ascii, &ibuf, &nbuf) orelse {
                if (overflow) {
                    return concatChainSlow(parts, &.{}, 0);
                }
                return concatChainSlow(parts, sbuf[0..pos], idx);
            };
            if (!overflow and pos + chunk.len <= sbuf.len) {
                if (chunk.len > 0) @memcpy(sbuf[pos..][0..chunk.len], chunk);
            } else overflow = true;
            pos += chunk.len;
        }

        if (!overflow) {
            if (all_ascii) {
                return copyAscii(sbuf[0..pos]);
            }
            return copy(sbuf[0..pos]);
        }

        const mem, var wpos: usize = .{ String.allocInline(pos), 0 };
        for (parts) |p| {
            const chunk = chainChunk(p, &all_ascii, &ibuf, &nbuf).?;
            if (chunk.len > 0) @memcpy(mem.dst[wpos..][0..chunk.len], chunk);
            wpos += chunk.len;
        }
        if (all_ascii) setHdrLen(String.hdrPtr(mem.owner), pos, 1);
        return V.mk(V.TAG_HEAP_STR, mem.owner);
    }

    var short_slice_cache: [1024]?*String.Header = @splat(null);
    var short_slice_dirty: bool = false;

    pub fn internShortAscii(sub: []const u8) V {
        if (sub.len <= 2) return copyAscii(sub);
        const idx: usize = @intCast(std.hash.Wyhash.hash(0, sub) & 1023);
        if (short_slice_cache[idx]) |hdr| {
            const ow = @intFromPtr(hdr) | 1;
            if (String.eql(String.ownerBase(ow)[0 .. hdr.alloc_len & String.len_mask], sub)) {
                hdr.refs += 1;
                return V.mk(V.TAG_HEAP_STR, ow);
            }
        }

        const v = copyAscii(sub);
        if (!v.isHeapStr()) return v;
        const new_hdr = String.hdrPtr(v.ptrInt());
        if (short_slice_cache[idx]) |old_hdr| String.decOwner(@intFromPtr(old_hdr) | 1);
        new_hdr.refs += 1;
        short_slice_cache[idx] = new_hdr;
        short_slice_dirty = true;
        return v;
    }

    pub fn internShortUtf8(sub: []const u8) V {
        var mask: u8 = 0;
        for (sub) |ch| mask |= ch;
        if ((mask & 0x80) == 0) return internShortAscii(sub);
        return copy(sub);
    }

    fn cleanup() void {
        if (short_slice_dirty) {
            for (&short_slice_cache) |*slot| {
                if (slot.*) |hdr| {
                    slot.* = null;
                    String.decOwner(@intFromPtr(hdr) | 1);
                }
            }
            short_slice_dirty = false;
        }

        inline for (0..String.slab_classes) |cls| {
            while (String.slab_heads[cls]) |n| {
                String.slab_heads[cls] = @as(*?*anyopaque, @ptrCast(@alignCast(n))).*;
                const base: [*]align(@alignOf(String.Header)) u8 = @ptrCast(@alignCast(n));
                const sz: usize = @sizeOf(String.Header) + String.slab_caps[cls];
                const slab_slice: []align(@alignOf(String.Header)) u8 = base[0..sz];
                allocator.free(slab_slice);
            }
            String.slab_counts[cls] = 0;
        }
    }

    const Utf16LenSlot = struct {
        ptr: ?[*]const u8 = null,
        byte_len: usize = 0,
        u16_len: usize = 0,
        owner: usize = 0,
    };
    const Utf8CurSlot = struct {
        ptr: ?[*]const u8 = null,
        byte_len: usize = 0,
        u16_idx: usize = 0,
        byte_off: usize = 0,
        owner: usize = 0,
    };

    var utf16_len_cache: [2]Utf16LenSlot = .{ .{}, .{} };
    var utf16_len_next: u1 = 0;
    var utf8_cur_cache: [2]Utf8CurSlot = .{ .{}, .{} };
    var utf8_cur_next: u1 = 0;

    pub inline fn invalidateUtf8Caches(owner: usize) void {
        inline for (0..2) |k| {
            if (utf16_len_cache[k].owner == owner) utf16_len_cache[k].ptr = null;
            if (utf8_cur_cache[k].owner == owner) utf8_cur_cache[k].ptr = null;
        }
    }

    pub fn utf16Len(s: String) usize {
        if (String.isAscii(s)) return s.bytes.len;
        inline for (0..2) |k| {
            if (utf16_len_cache[k].ptr == s.bytes.ptr and utf16_len_cache[k].byte_len == s.bytes.len) {
                return utf16_len_cache[k].u16_len;
            }
        }
        const n = std.unicode.calcUtf16LeLen(s.bytes) catch @panic("invalid UTF-8");
        const idx: usize = utf16_len_next;
        utf16_len_next +%= 1;
        utf16_len_cache[idx] = .{
            .ptr = s.bytes.ptr,
            .byte_len = s.bytes.len,
            .u16_len = n,
            .owner = s.owner,
        };
        return n;
    }

    pub fn decodeAtU16(
        s: String,
        target_u16: usize,
        comptime as_cp: bool,
    ) ?(if (as_cp) u21 else u16) {
        const bytes = s.bytes;

        var slot: *Utf8CurSlot = undefined;
        var hit = false;
        inline for (0..2) |k| {
            if (utf8_cur_cache[k].ptr == bytes.ptr and utf8_cur_cache[k].byte_len == bytes.len) {
                slot = &utf8_cur_cache[k];
                hit = true;
                break;
            }
        }
        if (!hit) {
            const idx: usize = utf8_cur_next;
            utf8_cur_next +%= 1;
            slot = &utf8_cur_cache[idx];
        }
        var i: usize = if (hit and target_u16 >= slot.u16_idx) slot.byte_off else 0;
        var u: usize = if (hit and target_u16 >= slot.u16_idx) slot.u16_idx else 0;
        while (i < bytes.len) {
            const b0 = bytes[i];
            if (b0 < 0x80) {
                if (u == target_u16) {
                    slot.* = .{
                        .ptr = bytes.ptr,
                        .byte_len = bytes.len,
                        .u16_idx = u,
                        .byte_off = i,
                        .owner = s.owner,
                    };
                    return b0;
                }
                i += 1;
                u += 1;
                continue;
            }
            const seq_len = std.unicode.utf8ByteSequenceLength(b0) catch return null;
            if (i + seq_len > bytes.len) return null;
            const cp = std.unicode.utf8Decode(bytes[i .. i + seq_len]) catch return null;
            if (cp < 0x10000) {
                if (u == target_u16) {
                    slot.* = .{
                        .ptr = bytes.ptr,
                        .byte_len = bytes.len,
                        .u16_idx = u,
                        .byte_off = i,
                        .owner = s.owner,
                    };
                    return @intCast(cp);
                }
                i += seq_len;
                u += 1;
            } else {
                if (u == target_u16) {
                    slot.* = .{
                        .ptr = bytes.ptr,
                        .byte_len = bytes.len,
                        .u16_idx = u,
                        .byte_off = i,
                        .owner = s.owner,
                    };
                    if (comptime as_cp) {
                        return cp;
                    }
                    return @intCast(0xD800 + ((cp - 0x10000) >> 10));
                }
                if (u + 1 == target_u16) {
                    slot.* = .{
                        .ptr = bytes.ptr,
                        .byte_len = bytes.len,
                        .u16_idx = u,
                        .byte_off = i,
                        .owner = s.owner,
                    };
                    return @intCast(0xDC00 + ((cp - 0x10000) & 0x3FF));
                }
                i += seq_len;
                u += 2;
            }
        }
        return null;
    }

    pub inline fn charCodeAtUsize(s: String, target_u16: usize) ?u16 {
        if (String.isAscii(s)) {
            return if (target_u16 < s.bytes.len) s.bytes[target_u16] else null;
        }
        return decodeAtU16(s, target_u16, false);
    }

    pub inline fn codePointAtUsize(s: String, target_u16: usize) ?u21 {
        if (String.isAscii(s)) {
            return if (target_u16 < s.bytes.len) s.bytes[target_u16] else null;
        }
        return decodeAtU16(s, target_u16, true);
    }
};
