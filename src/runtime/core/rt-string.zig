// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const report_memory = _zls.report_memory;
const Builtins = _zls.Builtins;
const Ops = _zls.Ops;
const SlicePool = _zls.SlicePool;
const StringExt = _zls.StringExt;
const V = _zls.V;
const ValueNanbox = _zls.ValueNanbox;
var allocated: usize = 0;
var allocator: std.mem.Allocator = undefined;
var freed: usize = 0;
var live_bytes: usize = 0;
var peak_bytes: usize = 0;
// @jex-zls:end
pub const String = struct {
    const Header = extern struct { refs: u32, raw_hash: u32 = 0, alloc_len: usize };
    const ExtHeader = extern struct { refs: u32, raw_hash: u32 = 0, base_ptr: [*]u8, alloc_len: usize, cap: usize = 0 };
    const max_shared_alloc: usize = 4096;
    const len_shift = @bitSizeOf(usize) - 2;
    const full_mask: usize = (@as(usize, 1) << len_shift) - 1;
    const has_frontier = @bitSizeOf(usize) >= 64;
    const len_mask: usize = if (has_frontier) 0xFFFFFFFF else full_mask;
    const frontier_shift: u6 = 32;
    const cls_shift: u6 = 48;
    const cls_mask: usize = if (has_frontier) (@as(usize, 0xF) << cls_shift) else 0;
    bytes: []const u8,
    owner: usize = 0,
    ascii_lit: bool = false,
    const slab_classes = 8;
    const slab_caps = [slab_classes]usize{ 32, 64, 128, 256, 512, 1024, 2048, 4096 };
    const slab_max_mags = [slab_classes]usize{ 1024, 1024, 1024, 256, 256, 128, 128, 128 };
    var slab_heads: [slab_classes]?*anyopaque = @splat(null);
    var slab_counts: [slab_classes]usize = @splat(0);

    inline fn hdrPtr(owner: usize) *Header {
        return @ptrFromInt(owner & ~@as(usize, 1));
    }

    inline fn extPtr(owner: usize) *ExtHeader {
        return @ptrFromInt(owner & ~@as(usize, 1));
    }

    inline fn ownerLen(owner: usize) usize {
        return if ((owner & 1) != 0) hdrPtr(owner).alloc_len & len_mask else extPtr(owner).alloc_len & full_mask;
    }

    inline fn hdrFrontier(hdr: *const Header) usize {
        return if (has_frontier) (hdr.alloc_len >> frontier_shift) & 0xFFFF else 0;
    }

    inline fn hdrSlabClass(hdr: *const Header, len: usize) usize {
        const c = if (has_frontier) (hdr.alloc_len >> cls_shift) & 0xF else 0;
        return if (c != 0) c - 1 else slabClass(len);
    }

    inline fn setHdrLen(hdr: *Header, len: usize, flag: u2) void {
        hdr.alloc_len = len | (if (has_frontier and len <= max_shared_alloc) len << frontier_shift else 0) | (hdr.alloc_len & cls_mask) | (@as(usize, flag) << len_shift);
    }

    inline fn ownerBase(owner: usize) [*]const u8 {
        return if ((owner & 1) != 0) @ptrFromInt((owner & ~@as(usize, 1)) + @sizeOf(Header)) else extPtr(owner).base_ptr;
    }
    pub const digits2 = "00010203040506070809101112131415161718192021222324252627282930313233343536373839404142434445464748495051525354555657585960616263646566676869707172737475767778798081828384858687888990919293949596979899";

    pub inline fn isAsciiKnown(s: String) bool {
        if (s.owner == 0) return false;
        const rp = if ((s.owner & 1) != 0) &hdrPtr(s.owner).alloc_len else &extPtr(s.owner).alloc_len;
        return (rp.* >> len_shift) == 1;
    }

    pub inline fn isAsciiValue(v: V) bool {
        if (!v.isStr()) return false;
        if (v.isHeapStr() or v.isSliceStr()) return isAsciiKnown(v.asStr());
        const sv = v.asStr();
        return sv.ascii_lit or sv.bytes.len == 0 or (sv.bytes.len == 1 and sv.bytes[0] < 128) or (sv.bytes.len == 2 and sv.bytes[0] < 128 and sv.bytes[1] < 128);
    }

    inline fn shortAscii(b: []const u8) bool {
        if (b.len > 16) return false;
        var mask: u8 = 0;
        for (b) |ch| mask |= ch;
        return (mask & 0x80) == 0;
    }

    inline fn isAscii(s: String) bool {
        if (s.ascii_lit) return true;
        if (s.owner != 0) {
            const is_inl = (s.owner & 1) != 0;
            const rp = if (is_inl) &hdrPtr(s.owner).alloc_len else &extPtr(s.owner).alloc_len;
            const f = rp.* >> len_shift;
            if (f == 1) return true;
            if (f == 0) {
                const plen = rp.* & (if (is_inl) len_mask else full_mask);
                const span = if (is_inl and has_frontier) @max(plen, hdrFrontier(hdrPtr(s.owner))) else plen;
                const ok = Builtins.isAscii(ownerBase(s.owner)[0..span]);
                rp.* = (rp.* & full_mask) | (@as(usize, if (ok) 1 else 2) << len_shift);
                if (ok or s.bytes.len == span) return ok;
            }
        }
        return Builtins.isAscii(s.bytes);
    }

    inline fn slabClass(len: usize) usize {
        return if (len <= 32) 0 else (@bitSizeOf(usize) - 5) - @clz(len - 1);
    }

    inline fn trackAlloc(n: usize) void {
        if (report_memory) allocated, live_bytes, peak_bytes = .{ allocated + 1, live_bytes + n, @max(peak_bytes, live_bytes + n) };
    }
    inline fn trackFree(n: usize) void {
        if (report_memory) freed, live_bytes = .{ freed + 1, live_bytes - n };
    }

    inline fn immShort(b: []const u8) ?V {
        if (b.len == 0) return V.empty_str;
        if (b.len == 1) return V.mk(V.TAG_CHAR1_STR, b[0]);
        return if (b.len == 2 and b[0] < 128 and b[1] < 128) V.mk(V.TAG_CHAR2_STR, (@as(u64, b[0]) << 7) | b[1]) else null;
    }
    const InlineMem = struct { dst: []u8, owner: usize };
    inline fn allocInline(len: usize) InlineMem {
        return allocInlineCap(len, len);
    }
    fn allocInlineCap(len: usize, cap_hint: usize) InlineMem {
        const use_cap = if (has_frontier and cap_hint > len and cap_hint <= max_shared_alloc) cap_hint else len;
        const cls_bits: usize = if (has_frontier and use_cap != len) (@as(usize, slabClass(use_cap) + 1) << cls_shift) else 0;
        const base: [*]align(@alignOf(Header)) u8 = if (use_cap <= slab_caps[slab_classes - 1]) blk: {
            const cls = slabClass(use_cap);
            if (slab_heads[cls]) |h| {
                slab_heads[cls], slab_counts[cls] = .{ @as(*?*anyopaque, @ptrCast(@alignCast(h))).*, slab_counts[cls] - 1 };
                break :blk @ptrCast(@alignCast(h));
            }
            break :blk (allocator.alignedAlloc(u8, .fromByteUnits(@alignOf(Header)), @sizeOf(Header) + slab_caps[cls]) catch @panic("out of memory")).ptr;
        } else (allocator.alignedAlloc(u8, .fromByteUnits(@alignOf(Header)), @sizeOf(Header) + len) catch @panic("out of memory")).ptr;
        const hdr: *Header = @ptrCast(base);
        hdr.refs, hdr.raw_hash, hdr.alloc_len = .{ 1, 0, len | (if (has_frontier and len <= max_shared_alloc) len << frontier_shift else 0) | cls_bits };
        trackAlloc(len);
        return .{ .dst = base[@sizeOf(Header)..][0..len], .owner = @intFromPtr(base) | 1 };
    }
    pub inline fn formatI32(iv: i32, buf: *[16]u8) []const u8 {
        const neg = iv < 0;
        var n: u32 = if (neg) @as(u32, @bitCast(-%iv)) else @intCast(iv);
        var pos: usize = 16;
        while (n >= 100) : (n /= 100) {
            pos -= 2;
            @memcpy(buf[pos..][0..2], digits2[@as(usize, @intCast(n % 100)) * 2 ..][0..2]);
        }
        if (n >= 10) {
            pos -= 2;
            @memcpy(buf[pos..][0..2], digits2[@as(usize, @intCast(n)) * 2 ..][0..2]);
        } else {
            pos -= 1;
            buf[pos] = '0' + @as(u8, @intCast(n));
        }
        if (neg) {
            pos -= 1;
            buf[pos] = '-';
        }
        return buf[pos..16];
    }
    pub fn copyAscii(src: []const u8) V {
        if (immShort(src)) |v| return v;
        const mem = allocInline(src.len);
        @memcpy(mem.dst, src);
        setHdrLen(hdrPtr(mem.owner), src.len, 1);
        return V.mk(V.TAG_HEAP_STR, mem.owner);
    }
    pub fn fromI32(iv: i32) V {
        if (iv >= 0 and iv < 10) return V.mk(V.TAG_CHAR1_STR, @as(u64, '0' + @as(u8, @intCast(iv))));
        if (iv >= 10 and iv < 100) {
            const idx = @as(usize, @intCast(iv)) * 2;
            return V.mk(V.TAG_CHAR2_STR, (@as(u64, digits2[idx]) << 7) | digits2[idx + 1]);
        }

        var buf: [16]u8 = undefined;
        return copyAscii(formatI32(iv, &buf));
    }
    pub inline fn fromFloatInt(f: f64) ?V {
        if (f >= -2147483648.0 and f <= 2147483647.0) {
            const iv: i32 = @intFromFloat(f);
            if (@as(f64, @floatFromInt(iv)) == f and !(iv == 0 and std.math.signbit(f))) return fromI32(iv);
        }

        return null;
    }

    fn copy(src: []const u8) V {
        if (immShort(src)) |v| return v;
        const mem = allocInline(src.len);
        @memcpy(mem.dst, src);
        return V.mk(V.TAG_HEAP_STR, mem.owner);
    }

    inline fn concatWithFlag(left: []const u8, right: []const u8, known_ascii: bool) V {
        return concatWithFlagCap(left, right, known_ascii, left.len + right.len);
    }
    fn concatWithFlagCap(left: []const u8, right: []const u8, known_ascii: bool, cap_hint: usize) V {
        const total = left.len + right.len;
        if (total == 0) return V.empty_str;
        if (total == 1) return V.mk(V.TAG_CHAR1_STR, if (left.len == 1) left[0] else right[0]);
        if (total == 2) {
            const b0, const b1 = .{ if (left.len > 0) left[0] else right[0], if (left.len == 2) left[1] else if (left.len == 1) right[0] else right[1] };
            if (b0 < 128 and b1 < 128) return V.mk(V.TAG_CHAR2_STR, (@as(u64, b0) << 7) | b1);
        }

        const mem = allocInlineCap(total, cap_hint);
        if (left.len > 0) @memcpy(mem.dst[0..left.len], left);
        if (right.len > 0) @memcpy(mem.dst[left.len..], right);
        if (known_ascii) setHdrLen(hdrPtr(mem.owner), total, 1);
        return V.mk(V.TAG_HEAP_STR, mem.owner);
    }

    fn concat(left: []const u8, right: []const u8) V {
        return concatWithFlag(left, right, shortAscii(left) and shortAscii(right));
    }
    fn adopt(bytes: []u8) V {
        if (immShort(bytes)) |v| {
            defer allocator.free(bytes);
            return v;
        }

        const ext = allocator.create(ExtHeader) catch @panic("out of memory");
        ext.* = .{ .refs = 1, .base_ptr = bytes.ptr, .alloc_len = bytes.len, .cap = bytes.len };
        trackAlloc(bytes.len);
        return V.mk(V.TAG_HEAP_STR, @intFromPtr(ext));
    }
    pub inline fn sliceAscii(base: String, sub: []const u8) V {
        if (sub.len == 0) return V.empty_str;
        if (sub.len == 1) return V.mk(V.TAG_CHAR1_STR, sub[0]);
        if (sub.len == 2) return V.mk(V.TAG_CHAR2_STR, (@as(u64, sub[0]) << 7) | sub[1]);
        if (!use_arc or base.owner == 0) {
            if (base.owner == 0) {
                if (ValueNanbox.internStatic(sub)) |ss| return V.mk(V.TAG_STATIC_STR, @intFromPtr(ss));
                return V.mk(V.TAG_SLICE_STR, @intFromPtr(SlicePool.alloc(.{ .ptr = sub.ptr, .len = sub.len, .owner = 0 })));
            }
            return copyAscii(sub);
        }
        const plen = ownerLen(base.owner);
        if (plen <= max_shared_alloc or sub.len >= (plen + 3) / 4) {
            @as(*u32, @ptrFromInt(base.owner & ~@as(usize, 1))).* += 1;
            if (sub.ptr == ownerBase(base.owner) and sub.len == plen) return V.mk(V.TAG_HEAP_STR, base.owner);
            return V.mk(V.TAG_SLICE_STR, @intFromPtr(SlicePool.alloc(.{ .ptr = sub.ptr, .len = sub.len, .owner = base.owner })));
        }

        return copyAscii(sub);
    }
    inline fn sliceOf(base: String, sub: []const u8) V {
        if (immShort(sub)) |v| return v;
        if (!use_arc or base.owner == 0) {
            if (base.owner == 0) {
                if (ValueNanbox.internStatic(sub)) |ss| return V.mk(V.TAG_STATIC_STR, @intFromPtr(ss));
                return V.mk(V.TAG_SLICE_STR, @intFromPtr(SlicePool.alloc(.{ .ptr = sub.ptr, .len = sub.len, .owner = 0 })));
            }
            return @call(.never_inline, copy, .{sub});
        }
        const plen = ownerLen(base.owner);
        if (plen <= max_shared_alloc or sub.len >= (plen + 3) / 4) {
            @as(*u32, @ptrFromInt(base.owner & ~@as(usize, 1))).* += 1;
            if (sub.ptr == ownerBase(base.owner) and sub.len == plen) return V.mk(V.TAG_HEAP_STR, base.owner);
            return V.mk(V.TAG_SLICE_STR, @intFromPtr(SlicePool.alloc(.{ .ptr = sub.ptr, .len = sub.len, .owner = base.owner })));
        }

        return @call(.never_inline, copy, .{sub});
    }
    inline fn eql(a: []const u8, b: []const u8) bool {
        const n = a.len;
        if (n != b.len) return false;
        if (n == 0 or a.ptr == b.ptr) return true;
        if (n >= 8) return std.mem.readInt(u64, a[0..8], .little) == std.mem.readInt(u64, b[0..8], .little) and (n == 8 or (std.mem.readInt(u64, a[n - 8 ..][0..8], .little) == std.mem.readInt(u64, b[n - 8 ..][0..8], .little) and (n <= 16 or std.mem.eql(u8, a[8 .. n - 8], b[8 .. n - 8]))));
        if (n >= 4) return ((std.mem.readInt(u32, a[0..4], .little) ^ std.mem.readInt(u32, b[0..4], .little)) | (std.mem.readInt(u32, a[n - 4 ..][0..4], .little) ^ std.mem.readInt(u32, b[n - 4 ..][0..4], .little))) == 0;
        return ((a[0] ^ b[0]) | (a[n - 1] ^ b[n - 1]) | (a[n >> 1] ^ b[n >> 1])) == 0;
    }
    inline fn hash(s: String) u32 {
        if (s.bytes.len == 0 or (s.bytes.len == 1 and s.bytes[0] < 128)) return if (s.bytes.len == 0) 0x811c9dc5 else (@as(u32, s.bytes[0]) *% 0x01000193) ^ 0x811c9dc5;
        if (use_arc and s.owner != 0) {
            const hp = if ((s.owner & 1) != 0) &hdrPtr(s.owner).raw_hash else &extPtr(s.owner).raw_hash;
            if (s.bytes.len == ownerLen(s.owner) and s.bytes.ptr == ownerBase(s.owner)) {
                if (hp.* == 0) hp.* = @max(1, @as(u32, @truncate(std.hash.Wyhash.hash(2, s.bytes))));
                return hp.*;
            }
        }

        return @max(1, @as(u32, @truncate(std.hash.Wyhash.hash(2, s.bytes))));
    }
    fn concatValues(a: V, b: V) V {
        const ab, const bb = .{ a.asStr().bytes, b.asStr().bytes };
        if (ab.len == 0) {
            a.drop();
            return b;
        }
        if (bb.len == 0) {
            b.drop();
            return a;
        }

        if (Ops.tryAppendInPlace(a, b)) |res| return res;
        const ascii_a, const ascii_b = .{ isAsciiValue(a) or (a.asStr().owner == 0 and shortAscii(ab)), isAsciiValue(b) or (b.asStr().owner == 0 and shortAscii(bb)) };
        const cap_hint = if ((a.isHeapStr() or a.isSliceStr()) and ab.len + bb.len <= max_shared_alloc) @min(@as(usize, max_shared_alloc), @max(ab.len + bb.len, ab.len * 2)) else ab.len + bb.len;
        defer {
            a.drop();
            b.drop();
        }
        return concatWithFlagCap(ab, bb, ascii_a and ascii_b, cap_hint);
    }
    inline fn decOwner(owner: usize) void {
        const cnt: *u32 = @ptrFromInt(owner & ~@as(usize, 1));
        cnt.* -= 1;
        if (cnt.* == 0) @call(.never_inline, dropOwnerZero, .{owner});
    }
    const Utf16LenSlot = struct { ptr: ?[*]const u8 = null, byte_len: usize = 0, u16_len: usize = 0, owner: usize = 0 };
    const Utf8CurSlot = struct { ptr: ?[*]const u8 = null, byte_len: usize = 0, u16_idx: usize = 0, byte_off: usize = 0, owner: usize = 0 };
    var utf16_len_cache: [2]Utf16LenSlot = .{ .{}, .{} };
    var utf16_len_next: u1 = 0;
    var utf8_cur_cache: [2]Utf8CurSlot = .{ .{}, .{} };
    var utf8_cur_next: u1 = 0;

    inline fn invalidateUtf8Caches(owner: usize) void {
        inline for (0..2) |k| {
            if (utf16_len_cache[k].owner == owner) utf16_len_cache[k].ptr = null;
            if (utf8_cur_cache[k].owner == owner) utf8_cur_cache[k].ptr = null;
        }
    }

    pub fn utf16Len(s: String) usize {
        if (isAscii(s)) return s.bytes.len;
        inline for (0..2) |k| {
            if (utf16_len_cache[k].ptr == s.bytes.ptr and utf16_len_cache[k].byte_len == s.bytes.len) return utf16_len_cache[k].u16_len;
        }
        const n = std.unicode.calcUtf16LeLen(s.bytes) catch @panic("invalid UTF-8");
        const idx: usize = utf16_len_next;
        utf16_len_next +%= 1;
        utf16_len_cache[idx] = .{ .ptr = s.bytes.ptr, .byte_len = s.bytes.len, .u16_len = n, .owner = s.owner };
        return n;
    }

    fn decodeAtU16(s: String, target_u16: usize, comptime as_cp: bool) ?(if (as_cp) u21 else u16) {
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
                    slot.* = .{ .ptr = bytes.ptr, .byte_len = bytes.len, .u16_idx = u, .byte_off = i, .owner = s.owner };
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
                    slot.* = .{ .ptr = bytes.ptr, .byte_len = bytes.len, .u16_idx = u, .byte_off = i, .owner = s.owner };
                    return @intCast(cp);
                }
                i += seq_len;
                u += 1;
            } else {
                if (u == target_u16) {
                    slot.* = .{ .ptr = bytes.ptr, .byte_len = bytes.len, .u16_idx = u, .byte_off = i, .owner = s.owner };
                    return if (comptime as_cp) cp else @intCast(0xD800 + ((cp - 0x10000) >> 10));
                }
                if (u + 1 == target_u16) {
                    slot.* = .{ .ptr = bytes.ptr, .byte_len = bytes.len, .u16_idx = u, .byte_off = i, .owner = s.owner };
                    return @intCast(0xDC00 + ((cp - 0x10000) & 0x3FF));
                }
                i += seq_len;
                u += 2;
            }
        }
        return null;
    }

    pub inline fn charCodeAtUsize(s: String, target_u16: usize) ?u16 {
        if (isAscii(s)) return if (target_u16 < s.bytes.len) s.bytes[target_u16] else null;
        return decodeAtU16(s, target_u16, false);
    }

    pub inline fn codePointAtUsize(s: String, target_u16: usize) ?u21 {
        if (isAscii(s)) return if (target_u16 < s.bytes.len) s.bytes[target_u16] else null;
        return decodeAtU16(s, target_u16, true);
    }

    fn dropOwnerZero(owner: usize) void {
        invalidateUtf8Caches(owner);
        const addr = owner & ~@as(usize, 1);
        if ((owner & 1) != 0) {
            const hdr = hdrPtr(owner);
            const len = hdr.alloc_len & len_mask;
            trackFree(len);
            if (len <= slab_caps[slab_classes - 1]) {
                const cls = hdrSlabClass(hdr, len);
                if (slab_counts[cls] < slab_max_mags[cls]) {
                    const sl: *?*anyopaque = @ptrFromInt(addr);
                    sl.* = slab_heads[cls];
                    slab_heads[cls] = @ptrFromInt(addr);
                    slab_counts[cls] += 1;
                    return;
                }
                allocator.free(@as([*]align(@alignOf(Header)) u8, @ptrFromInt(addr))[0 .. @sizeOf(Header) + slab_caps[cls]]);
                return;
            }
            allocator.free(@as([*]align(@alignOf(Header)) u8, @ptrFromInt(addr))[0 .. @sizeOf(Header) + len]);
            return;
        }

        const ext = extPtr(owner);
        const free_cap = if (ext.cap != 0) ext.cap else ext.alloc_len & full_mask;
        trackFree(free_cap);
        allocator.free(ext.base_ptr[0..free_cap]);
        allocator.destroy(ext);
    }
    fn dropZero(s: String) void {
        if (s.owner != 0) dropOwnerZero(s.owner);
    }
    pub inline fn isStatic(v: V) bool {
        return v.isStr() and !v.isHeapStr() and !v.isSliceStr();
    }
    pub inline fn finishInline(mem: anytype, len: usize, flag: u2) V {
        if (immShort(mem.dst[0..len])) |v| {
            dropInline(mem);
            return v;
        }

        if (len != mem.dst.len) {
            const same_slab = mem.dst.len <= slab_caps[slab_classes - 1] and len <= slab_caps[slab_classes - 1] and slabClass(len) == slabClass(mem.dst.len);
            if (!same_slab) {
                const v = copy(mem.dst[0..len]);
                dropInline(mem);
                return v;
            }
        }
        setHdrLen(hdrPtr(mem.owner), len, flag);
        return V.mk(V.TAG_HEAP_STR, mem.owner);
    }
    pub inline fn dropInline(mem: anytype) void {
        dropOwnerZero(mem.owner);
    }

    const tryAppendExt = StringExt.tryAppendExt;
    pub const tryAppend = StringExt.tryAppend;
    const fmtNumPart = StringExt.fmtNumPart;
    const concatChainSlow = StringExt.concatChainSlow;
    const chainEstLen = StringExt.chainEstLen;
    const chainChunk = StringExt.chainChunk;
    pub const concatLitIntLit = StringExt.concatLitIntLit;
    pub const concatChain = StringExt.concatChain;
    const cleanup = StringExt.cleanup;
};
