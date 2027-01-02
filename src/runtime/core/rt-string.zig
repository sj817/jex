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
    pub const Header = extern struct { refs: u32, raw_hash: u32 = 0, alloc_len: usize };
    const ExtHeader = extern struct {
        refs: u32,
        raw_hash: u32 = 0,
        base_ptr: [*]u8,
        alloc_len: usize,
        cap: usize = 0,
    };
    const max_slab_alloc: usize = 4096;
    const max_shared_alloc: usize = 65536;
    const max_growth_cap: usize = 16 * 1024 * 1024;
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

    inline fn ownerLenPtr(owner: usize) *usize {
        if ((owner & 1) != 0) return &hdrPtr(owner).alloc_len;
        return &extPtr(owner).alloc_len;
    }

    inline fn ownerLen(owner: usize) usize {
        if ((owner & 1) != 0) return hdrPtr(owner).alloc_len & len_mask;
        return extPtr(owner).alloc_len & full_mask;
    }

    inline fn hdrFrontier(hdr: *const Header) usize {
        if (has_frontier) return (hdr.alloc_len >> frontier_shift) & 0xFFFF;
        return 0;
    }

    inline fn hdrSlabClass(hdr: *const Header, len: usize) usize {
        const c = if (has_frontier) (hdr.alloc_len >> cls_shift) & 0xF else 0;
        if (c != 0) return c - 1;
        return slabClass(len);
    }

    inline fn setHdrLen(hdr: *Header, len: usize, flag: u2) void {
        const has_f = has_frontier and len <= max_slab_alloc;
        const front: usize = if (has_f) len << frontier_shift else 0;
        hdr.alloc_len = len | front | (hdr.alloc_len & cls_mask) | (@as(usize, flag) << len_shift);
    }

    inline fn ownerBase(owner: usize) [*]const u8 {
        if ((owner & 1) != 0) return @ptrFromInt((owner & ~@as(usize, 1)) + @sizeOf(Header));
        return extPtr(owner).base_ptr;
    }
    pub const digits2 = "00010203040506070809101112131415161718192021222324252627282930313233343536373839404142434445464748495051525354555657585960616263646566676869707172737475767778798081828384858687888990919293949596979899";

    pub inline fn isAsciiKnown(s: String) bool {
        if (s.owner == 0) return false;
        const rp = ownerLenPtr(s.owner);
        return (rp.* >> len_shift) == 1;
    }

    pub inline fn isAsciiValue(v: V) bool {
        if (!v.isStr()) return false;
        if (v.isHeapStr() or v.isSliceStr()) return isAsciiKnown(v.asStr());
        const sv = v.asStr();
        if (sv.ascii_lit or sv.bytes.len == 0) return true;
        if (sv.bytes.len == 1) return sv.bytes[0] < 128;
        return sv.bytes.len == 2 and sv.bytes[0] < 128 and sv.bytes[1] < 128;
    }

    inline fn shortAscii(b: []const u8) bool {
        if (b.len > 16) return false;
        var mask: u8 = 0;
        for (b) |ch| mask |= ch;
        return (mask & 0x80) == 0;
    }

    const SliceAsciiSlot = struct { ptr: usize = 0, len: usize = 0, fp: u32 = 0, state: u2 = 0 };
    var slice_ascii_cache: [64]SliceAsciiSlot = @splat(.{});

    inline fn sliceFp(b: []const u8) u32 {
        return @as(u32, b[0]) | (@as(u32, b[b.len >> 1]) << 8) | (@as(u32, b[b.len - 1]) << 16);
    }

    inline fn isAscii(s: String) bool {
        if (s.ascii_lit) return true;
        if (s.owner != 0) {
            const is_inl = (s.owner & 1) != 0;
            const rp = ownerLenPtr(s.owner);
            const f = rp.* >> len_shift;
            if (f == 1) return true;
            if (f == 0) {
                const plen = rp.* & (if (is_inl) len_mask else full_mask);
                var span = plen;
                if (is_inl and has_frontier) span = @max(plen, hdrFrontier(hdrPtr(s.owner)));
                const ok = Builtins.isAscii(ownerBase(s.owner)[0..span]);
                const flag: usize = if (ok) 1 else 2;
                rp.* = (rp.* & full_mask) | (flag << len_shift);
                if (ok or s.bytes.len == span) return ok;
            } else if (s.bytes.len > 16) {
                const pa = @intFromPtr(s.bytes.ptr);
                const fp = sliceFp(s.bytes);
                const slot = &slice_ascii_cache[((pa >> 4) ^ s.bytes.len) & 63];
                if (slot.ptr == pa and slot.len == s.bytes.len and slot.fp == fp and slot.state != 0) {
                    return slot.state == 1;
                }
                const ok = Builtins.isAscii(s.bytes);
                const st: u2 = if (ok) 1 else 2;
                slot.* = .{ .ptr = pa, .len = s.bytes.len, .fp = fp, .state = st };
                return ok;
            }
        }
        return Builtins.isAscii(s.bytes);
    }

    inline fn slabClass(len: usize) usize {
        if (len <= 32) return 0;
        return (@bitSizeOf(usize) - 5) - @clz(len - 1);
    }

    inline fn trackAlloc(n: usize) void {
        if (report_memory) {
            allocated += 1;
            live_bytes += n;
            peak_bytes = @max(peak_bytes, live_bytes);
        }
    }

    inline fn trackFree(n: usize) void {
        if (report_memory) freed, live_bytes = .{ freed + 1, live_bytes - n };
    }

    inline fn immShort(b: []const u8) ?V {
        if (b.len == 0) return V.empty_str;
        if (b.len == 1) return V.mk(V.TAG_CHAR1_STR, b[0]);
        if (b.len == 2 and b[0] < 128 and b[1] < 128) {
            return V.mk(V.TAG_CHAR2_STR, (@as(u64, b[0]) << 7) | b[1]);
        }
        return null;
    }
    const InlineMem = struct { dst: []u8, owner: usize };
    inline fn allocInline(len: usize) InlineMem {
        return allocInlineCap(len, len);
    }

    fn allocInlineCap(len: usize, cap_hint: usize) InlineMem {
        const use_cap = if (has_frontier and cap_hint > len and cap_hint <= max_slab_alloc)
            cap_hint
        else
            len;
        const cls_bits: usize = if (has_frontier and use_cap != len)
            @as(usize, slabClass(use_cap) + 1) << cls_shift
        else
            0;
        const base: [*]align(@alignOf(Header)) u8 = if (use_cap <= slab_caps[slab_classes - 1]) blk: {
            const cls = slabClass(use_cap);
            if (slab_heads[cls]) |h| {
                const next = @as(*?*anyopaque, @ptrCast(@alignCast(h))).*;
                slab_heads[cls], slab_counts[cls] = .{ next, slab_counts[cls] - 1 };
                break :blk @ptrCast(@alignCast(h));
            }
            const mem = allocator.alignedAlloc(
                u8,
                .fromByteUnits(@alignOf(Header)),
                @sizeOf(Header) + slab_caps[cls],
            ) catch @panic("out of memory");
            break :blk mem.ptr;
        } else (allocator.alignedAlloc(
            u8,
            .fromByteUnits(@alignOf(Header)),
            @sizeOf(Header) + len,
        ) catch @panic("out of memory")).ptr;
        const hdr: *Header = @ptrCast(base);
        const front = if (has_frontier and len <= max_slab_alloc)
            len << frontier_shift
        else
            0;
        hdr.refs, hdr.raw_hash, hdr.alloc_len = .{ 1, 0, len | front | cls_bits };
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
        if (total == 1) {
            const ch = if (left.len == 1) left[0] else right[0];
            return V.mk(V.TAG_CHAR1_STR, ch);
        }
        if (total == 2) {
            const b0 = if (left.len > 0) left[0] else right[0];
            const b1 = if (left.len == 2)
                left[1]
            else if (left.len == 1)
                right[0]
            else
                right[1];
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
                const sl = SlicePool.alloc(.{ .ptr = sub.ptr, .len = sub.len, .owner = 0 });
                return V.mk(V.TAG_SLICE_STR, @intFromPtr(sl));
            }
            return copyAscii(sub);
        }
        const plen = ownerLen(base.owner);
        if (sub.len <= 24 and sub.len < (plen + 3) / 4) return StringExt.internShortAscii(sub);
        if (plen <= max_shared_alloc or sub.len >= (plen + 3) / 4) {
            @as(*u32, @ptrFromInt(base.owner & ~@as(usize, 1))).* += 1;
            if (sub.ptr == ownerBase(base.owner) and sub.len == plen) return V.mk(V.TAG_HEAP_STR, base.owner);
            const sl = SlicePool.alloc(.{ .ptr = sub.ptr, .len = sub.len, .owner = base.owner });
            return V.mk(V.TAG_SLICE_STR, @intFromPtr(sl));
        }

        return copyAscii(sub);
    }

    inline fn sliceOf(base: String, sub: []const u8) V {
        if (immShort(sub)) |v| return v;
        if (!use_arc or base.owner == 0) {
            if (base.owner == 0) {
                if (ValueNanbox.internStatic(sub)) |ss| return V.mk(V.TAG_STATIC_STR, @intFromPtr(ss));
                const sl = SlicePool.alloc(.{ .ptr = sub.ptr, .len = sub.len, .owner = 0 });
                return V.mk(V.TAG_SLICE_STR, @intFromPtr(sl));
            }
            return @call(.never_inline, copy, .{sub});
        }
        const plen = ownerLen(base.owner);
        if (sub.len >= 3 and sub.len <= 24 and sub.len < (plen + 3) / 4)
            return StringExt.internShortUtf8(sub);
        if (plen <= max_shared_alloc or sub.len >= (plen + 3) / 4) {
            @as(*u32, @ptrFromInt(base.owner & ~@as(usize, 1))).* += 1;
            if (sub.ptr == ownerBase(base.owner) and sub.len == plen) return V.mk(V.TAG_HEAP_STR, base.owner);
            const sl = SlicePool.alloc(.{ .ptr = sub.ptr, .len = sub.len, .owner = base.owner });
            return V.mk(V.TAG_SLICE_STR, @intFromPtr(sl));
        }

        return @call(.never_inline, copy, .{sub});
    }

    inline fn eql(a: []const u8, b: []const u8) bool {
        const n = a.len;
        if (n != b.len) return false;
        if (n == 0 or a.ptr == b.ptr) return true;
        if (n >= 8) {
            const a0 = std.mem.readInt(u64, a[0..8], .little);
            const b0 = std.mem.readInt(u64, b[0..8], .little);
            if (a0 != b0) return false;
            if (n == 8) return true;
            const a1 = std.mem.readInt(u64, a[n - 8 ..][0..8], .little);
            const b1 = std.mem.readInt(u64, b[n - 8 ..][0..8], .little);
            if (a1 != b1) return false;
            return n <= 16 or std.mem.eql(u8, a[8 .. n - 8], b[8 .. n - 8]);
        }
        if (n >= 4) {
            const a0 = std.mem.readInt(u32, a[0..4], .little);
            const b0 = std.mem.readInt(u32, b[0..4], .little);
            const a1 = std.mem.readInt(u32, a[n - 4 ..][0..4], .little);
            const b1 = std.mem.readInt(u32, b[n - 4 ..][0..4], .little);
            return ((a0 ^ b0) | (a1 ^ b1)) == 0;
        }
        return ((a[0] ^ b[0]) | (a[n - 1] ^ b[n - 1]) | (a[n >> 1] ^ b[n >> 1])) == 0;
    }

    inline fn hash(s: String) u32 {
        if (s.bytes.len == 0) {
            return 0x811c9dc5;
        }
        if (s.bytes.len == 1 and s.bytes[0] < 128) {
            return (@as(u32, s.bytes[0]) *% 0x01000193) ^ 0x811c9dc5;
        }
        if (use_arc and s.owner != 0) {
            const hp = if ((s.owner & 1) != 0)
                &hdrPtr(s.owner).raw_hash
            else
                &extPtr(s.owner).raw_hash;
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
        const ascii_a = isAsciiValue(a) or (a.asStr().owner == 0 and shortAscii(ab));
        const ascii_b = isAsciiValue(b) or (b.asStr().owner == 0 and shortAscii(bb));
        const total = ab.len + bb.len;
        const known_ascii = ascii_a and ascii_b;
        defer {
            a.drop();
            b.drop();
        }
        if (total > max_slab_alloc and ab.len >= 64) return StringExt.allocExtConcat(ab, bb, known_ascii);
        var cap_hint = total;
        if ((a.isHeapStr() or a.isSliceStr()) and total <= max_slab_alloc) {
            cap_hint = @min(max_slab_alloc, @max(total, ab.len * 2));
        }
        return concatWithFlagCap(ab, bb, known_ascii, cap_hint);
    }

    inline fn decOwner(owner: usize) void {
        const cnt: *u32 = @ptrFromInt(owner & ~@as(usize, 1));
        cnt.* -= 1;
        if (cnt.* == 0) @call(.never_inline, dropOwnerZero, .{owner});
    }
    const invalidateUtf8Caches = StringExt.invalidateUtf8Caches;
    pub const utf16Len = StringExt.utf16Len;
    pub const charCodeAtUsize = StringExt.charCodeAtUsize;
    pub const codePointAtUsize = StringExt.codePointAtUsize;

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
                const base: [*]align(@alignOf(Header)) u8 = @ptrFromInt(addr);
                const slab_slice: []align(@alignOf(Header)) u8 = base[0 .. @sizeOf(Header) + slab_caps[cls]];
                allocator.free(slab_slice);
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
            const max_slab = slab_caps[slab_classes - 1];
            const same_slab = mem.dst.len <= max_slab and
                len <= max_slab and
                slabClass(len) == slabClass(mem.dst.len);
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

    pub const tryAppend = StringExt.tryAppend;
    pub const concatLitIntLit = StringExt.concatLitIntLit;
    pub const concatChain = StringExt.concatChain;
    pub const concatChainMove = StringExt.concatChainMove;
    const cleanup = StringExt.cleanup;
};
