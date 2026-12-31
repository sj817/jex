// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const report_memory = _zls.report_memory;
const Builtins = _zls.Builtins;
const NumberBuiltin = _zls.NumberBuiltin;
const Ops = _zls.Ops;
const SliceObj = _zls.SliceObj;
const SlicePool = _zls.SlicePool;
const V = _zls.V;
const plus = _zls.plus;
const str = _zls.str;
var allocated: usize = 0;
var allocator: std.mem.Allocator = undefined;
var freed: usize = 0;
var live_bytes: usize = 0;
var peak_bytes: usize = 0;
var pending: ?V = null;
// @jex-zls:end
pub const String = struct {
    const Header = extern struct { refs: u32, raw_hash: u32 = 0, alloc_len: usize };
    const ExtHeader = extern struct { refs: u32, raw_hash: u32 = 0, base_ptr: [*]u8, alloc_len: usize };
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
        ext.* = .{ .refs = 1, .raw_hash = 0, .base_ptr = bytes.ptr, .alloc_len = bytes.len };
        trackAlloc(bytes.len);
        return V.mk(V.TAG_HEAP_STR, @intFromPtr(ext));
    }
    pub inline fn sliceAscii(base: String, sub: []const u8) V {
        if (sub.len == 0) return V.empty_str;
        if (sub.len == 1) return V.mk(V.TAG_CHAR1_STR, sub[0]);
        if (sub.len == 2) return V.mk(V.TAG_CHAR2_STR, (@as(u64, sub[0]) << 7) | sub[1]);
        if (!use_arc or base.owner == 0) return if (base.owner == 0) str(sub) else copyAscii(sub);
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
        if (!use_arc or base.owner == 0) return if (base.owner == 0) str(sub) else @call(.never_inline, copy, .{sub});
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
    fn dropOwnerZero(owner: usize) void {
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
        const len = ext.alloc_len & full_mask;
        trackFree(len);
        allocator.free(ext.base_ptr[0..len]);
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

    pub inline fn tryAppend(a: *V, right_bytes: []const u8) bool {
        if (comptime !use_arc) return false;
        const is_heap, const sv = .{ a.isHeapStr(), a.asStr() };
        if ((!is_heap and !a.isSliceStr()) or (sv.owner & 1) == 0) return false;
        if (right_bytes.len == 0) return true;
        const hdr = hdrPtr(sv.owner);
        const cur_raw, const hdr_len = .{ hdr.alloc_len, hdr.alloc_len & len_mask };
        if (hdr_len > max_shared_alloc) return false;
        const base: [*]u8 = @ptrFromInt((sv.owner & ~@as(usize, 1)) + @sizeOf(Header));
        const cap, const cur, const old_flag = .{ slab_caps[hdrSlabClass(hdr, hdr_len)], sv.bytes.len, cur_raw >> len_shift };
        const next_flag: u2 = if (old_flag == 1 and shortAscii(right_bytes)) 1 else if (old_flag == 2) 2 else 0;
        const total = cur + right_bytes.len;
        if (is_heap and hdr.refs == 1) {
            if (total <= cap) {
                @memcpy(base[cur..total], right_bytes);
                hdr.raw_hash, hdr.alloc_len = .{ 0, total | (if (has_frontier and total <= max_shared_alloc) total << frontier_shift else 0) | (cur_raw & cls_mask) | (@as(usize, next_flag) << len_shift) };
                if (report_memory) live_bytes, peak_bytes = .{ live_bytes + right_bytes.len, @max(peak_bytes, live_bytes + right_bytes.len) };
                return true;
            }
            if (total > max_shared_alloc) return false;
            const mem = allocInlineCap(total, @min(@as(usize, max_shared_alloc), @max(total, cur * 2)));
            @memcpy(mem.dst[0..cur], base[0..cur]);
            @memcpy(mem.dst[cur..total], right_bytes);
            setHdrLen(hdrPtr(mem.owner), total, next_flag);
            dropOwnerZero(sv.owner);
            a.* = V.mk(V.TAG_HEAP_STR, mem.owner);
            return true;
        }
        if (comptime has_frontier) {
            if (sv.bytes.ptr == base and cur == hdrFrontier(hdr) and total <= cap) {
                @memcpy(base[cur..total], right_bytes);
                hdr.alloc_len = (hdr.alloc_len & (len_mask | cls_mask)) | (@as(usize, total) << frontier_shift) | (@as(usize, next_flag) << len_shift);
                if (!is_heap and hdr.refs == 1) {
                    @as(*SliceObj, @ptrFromInt(a.ptrInt())).len = total;
                    return true;
                }
                hdr.refs += 1;
                a.drop();
                a.* = V.mk(V.TAG_SLICE_STR, @intFromPtr(SlicePool.alloc(.{ .ptr = base, .len = total, .owner = sv.owner })));
                return true;
            }
        }
        return false;
    }

    inline fn fmtNumPart(f: f64, ibuf: *[16]u8, nbuf: *[64]u8) []const u8 {
        if (f >= -2147483648.0 and f <= 2147483647.0) {
            const iv: i32 = @intFromFloat(f);
            if (@as(f64, @floatFromInt(iv)) == f and !(iv == 0 and std.math.signbit(f))) return formatI32(iv, ibuf);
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
            if (p.isStr()) est += p.asStr().bytes.len else if (p.isNum()) {
                const f = p.asNum();
                if (f >= -2147483648.0 and f <= 2147483647.0) est += 11 else return null;
            } else if (p.isBool()) est += if (p.asBool()) 4 else 5 else if (p.isNil()) est += 4 else if (p.isUndef()) est += 9 else return null;
            if (est > 64) return null;
        }
        return est;
    }
    inline fn chainChunk(p: V, all_ascii: *bool, ibuf: *[16]u8, nbuf: *[64]u8) ?[]const u8 {
        if (p.isStr()) {
            const b = p.asStr().bytes;
            if (all_ascii.* and !(isAsciiValue(p) or (p.asStr().owner == 0 and shortAscii(b)))) all_ascii.* = false;
            return b;
        }
        if (p.isNum()) return fmtNumPart(p.asNum(), ibuf, nbuf);
        return if (p.isBool()) (if (p.asBool()) "true" else "false") else if (p.isNil()) "null" else if (p.isUndef()) "undefined" else null;
    }
    pub fn concatLitIntLit(pre: []const u8, comptime pre_ascii: bool, val: i32, post: []const u8, comptime post_ascii: bool) V {
        var ibuf: [16]u8 = undefined;
        const mid = formatI32(val, &ibuf);
        const total = pre.len + mid.len + post.len;
        if (total == 0) return V.empty_str;
        const mem = allocInlineCap(total, total);
        if (pre.len > 0) @memcpy(mem.dst[0..pre.len], pre);
        @memcpy(mem.dst[pre.len..][0..mid.len], mid);
        if (post.len > 0) @memcpy(mem.dst[pre.len + mid.len ..], post);
        if (immShort(mem.dst[0..total])) |sv| {
            dropInline(mem);
            return sv;
        }
        if (comptime pre_ascii and post_ascii) setHdrLen(hdrPtr(mem.owner), total, 1);
        return V.mk(V.TAG_HEAP_STR, mem.owner);
    }

    pub fn concatChain(parts: []const V) V {
        defer for (parts) |p| p.drop();

        if (parts.len == 0) return V.empty_str;
        var nbuf: [64]u8, var ibuf: [16]u8, var all_ascii = .{ undefined, undefined, true };
        if (chainEstLen(parts)) |est| {
            const cap: usize = if (est <= 32) 32 else 64;
            const mem = allocInlineCap(cap, cap);
            const hdr, var pos: usize = .{ hdrPtr(mem.owner), 0 };
            if (comptime has_frontier) hdr.alloc_len = (hdr.alloc_len & ~cls_mask) | (@as(usize, slabClass(cap) + 1) << cls_shift);
            for (parts) |p| {
                const chunk = chainChunk(p, &all_ascii, &ibuf, &nbuf).?;
                if (chunk.len > 0) @memcpy(mem.dst[pos..][0..chunk.len], chunk);
                pos += chunk.len;
            }
            if (immShort(mem.dst[0..pos])) |sv| {
                dropInline(mem);
                return sv;
            }
            if (report_memory) live_bytes = live_bytes - cap + pos;
            setHdrLen(hdr, pos, if (all_ascii) 1 else 0);
            return V.mk(V.TAG_HEAP_STR, mem.owner);
        }

        var sbuf: [512]u8, var pos: usize, var overflow = .{ undefined, 0, false };
        for (parts, 0..) |p, idx| {
            const chunk = chainChunk(p, &all_ascii, &ibuf, &nbuf) orelse return if (overflow) concatChainSlow(parts, &.{}, 0) else concatChainSlow(parts, sbuf[0..pos], idx);
            if (!overflow and pos + chunk.len <= sbuf.len) {
                if (chunk.len > 0) @memcpy(sbuf[pos..][0..chunk.len], chunk);
            } else overflow = true;
            pos += chunk.len;
        }
        if (!overflow) return if (all_ascii) copyAscii(sbuf[0..pos]) else copy(sbuf[0..pos]);
        const mem, var wpos: usize = .{ allocInline(pos), 0 };
        for (parts) |p| {
            const chunk = chainChunk(p, &all_ascii, &ibuf, &nbuf).?;
            if (chunk.len > 0) @memcpy(mem.dst[wpos..][0..chunk.len], chunk);
            wpos += chunk.len;
        }
        if (all_ascii) setHdrLen(hdrPtr(mem.owner), pos, 1);
        return V.mk(V.TAG_HEAP_STR, mem.owner);
    }

    fn cleanup() void {
        inline for (0..slab_classes) |cls| {
            while (slab_heads[cls]) |n| {
                slab_heads[cls] = @as(*?*anyopaque, @ptrCast(@alignCast(n))).*;
                allocator.free(@as([]align(@alignOf(Header)) u8, @as([*]align(@alignOf(Header)) u8, @ptrCast(@alignCast(n)))[0 .. @sizeOf(Header) + slab_caps[cls]]));
            }
            slab_counts[cls] = 0;
        }
    }
};
