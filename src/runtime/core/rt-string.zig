// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const report_memory = _zls.report_memory;
const Builtins = _zls.Builtins;
const CallableObj = _zls.CallableObj;
const Ops = _zls.Ops;
const SliceObj = _zls.SliceObj;
const V = _zls.V;
const ValueNanbox = _zls.ValueNanbox;
const str = _zls.str;
var allocated: usize = 0;
var allocator: std.mem.Allocator = undefined;
var freed: usize = 0;
var live_bytes: usize = 0;
var peak_bytes: usize = 0;
// @jex-zls:end
pub const SlicePool = struct {
    const P = ValueNanbox.RtSlabPool(SliceObj, 512);
    inline fn alloc(v: SliceObj) *SliceObj {
        return P.alloc(allocator, v);
    }
    inline fn recycle(o: *SliceObj) void {
        P.recycle(allocator, o);
    }
    fn cleanup() void {
        P.cleanup(allocator);
    }
};
pub const CallablePool = struct {
    const P = ValueNanbox.RtSlabPool(CallableObj, 256);
    inline fn alloc(v: CallableObj) *CallableObj {
        return P.alloc(allocator, v);
    }
    inline fn recycle(o: *CallableObj) void {
        P.recycle(allocator, o);
    }
    fn cleanup() void {
        P.cleanup(allocator);
    }
};
pub const String = struct {
    const Header = extern struct { refs: u32, raw_hash: u32 = 0, alloc_len: usize };
    const ExtHeader = extern struct { refs: u32, raw_hash: u32 = 0, base_ptr: [*]u8, alloc_len: usize };
    const max_shared_alloc: usize = 4096;
    const len_shift = @bitSizeOf(usize) - 2;
    const len_mask: usize = (@as(usize, 1) << len_shift) - 1;
    bytes: []const u8,
    owner: usize = 0,
    const slab_classes = 4;
    const slab_max_mag: usize = 256;
    const slab_caps = [slab_classes]usize{ 32, 64, 128, 256 };
    var slab_heads: [slab_classes]?*anyopaque = @splat(null);
    var slab_counts: [slab_classes]usize = @splat(0);
    inline fn hdrPtr(owner: usize) *Header {
        return @ptrFromInt(owner & ~@as(usize, 1));
    }
    inline fn extPtr(owner: usize) *ExtHeader {
        return @ptrFromInt(owner & ~@as(usize, 1));
    }
    inline fn ownerLen(owner: usize) usize {
        return (if ((owner & 1) != 0) hdrPtr(owner).alloc_len else extPtr(owner).alloc_len) & len_mask;
    }
    inline fn ownerBase(owner: usize) [*]const u8 {
        return if ((owner & 1) != 0) @ptrFromInt((owner & ~@as(usize, 1)) + @sizeOf(Header)) else extPtr(owner).base_ptr;
    }
    inline fn isAscii(s: String) bool {
        if (s.owner != 0) {
            const rp = if ((s.owner & 1) != 0) &hdrPtr(s.owner).alloc_len else &extPtr(s.owner).alloc_len;
            const f, const plen = .{ rp.* >> len_shift, rp.* & len_mask };
            if (f == 1) return true;
            if (f == 0) {
                const ok = Builtins.isAscii(ownerBase(s.owner)[0..plen]);
                rp.* = plen | (@as(usize, if (ok) 1 else 2) << len_shift);
                if (ok or s.bytes.len == plen) return ok;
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
        if (b.len == 2 and b[0] < 128 and b[1] < 128) return V.mk(V.TAG_CHAR2_STR, (@as(u64, b[0]) << 7) | b[1]);
        return null;
    }

    fn allocInline(len: usize) struct { dst: []u8, owner: usize } {
        const base: [*]align(@alignOf(Header)) u8 = if (len <= slab_caps[slab_classes - 1]) blk: {
            const cls = slabClass(len);
            if (slab_heads[cls]) |h| {
                slab_heads[cls] = @as(*?*anyopaque, @ptrCast(@alignCast(h))).*;
                slab_counts[cls] -= 1;
                break :blk @ptrCast(@alignCast(h));
            }
            break :blk (allocator.alignedAlloc(u8, .fromByteUnits(@alignOf(Header)), @sizeOf(Header) + slab_caps[cls]) catch @panic("out of memory")).ptr;
        } else (allocator.alignedAlloc(u8, .fromByteUnits(@alignOf(Header)), @sizeOf(Header) + len) catch @panic("out of memory")).ptr;
        @as(*Header, @ptrCast(base)).* = .{ .refs = 1, .raw_hash = 0, .alloc_len = len };
        trackAlloc(len);
        return .{ .dst = base[@sizeOf(Header)..][0..len], .owner = @intFromPtr(base) | 1 };
    }

    fn copy(src: []const u8) V {
        if (immShort(src)) |v| return v;
        const mem = allocInline(src.len);
        @memcpy(mem.dst, src);
        return V.mk(V.TAG_HEAP_STR, mem.owner);
    }

    fn concat(left: []const u8, right: []const u8) V {
        const total = left.len + right.len;
        if (total == 0) return V.empty_str;
        if (total == 1) return V.mk(V.TAG_CHAR1_STR, if (left.len == 1) left[0] else right[0]);
        if (total == 2) {
            const b0, const b1 = .{ if (left.len > 0) left[0] else right[0], if (left.len == 2) left[1] else if (left.len == 1) right[0] else right[1] };
            if (b0 < 128 and b1 < 128) return V.mk(V.TAG_CHAR2_STR, (@as(u64, b0) << 7) | b1);
        }

        const mem = allocInline(total);
        if (left.len > 0) @memcpy(mem.dst[0..left.len], left);
        if (right.len > 0) @memcpy(mem.dst[left.len..], right);
        return V.mk(V.TAG_HEAP_STR, mem.owner);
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
        defer a.drop();
        defer b.drop();
        return concat(ab, bb);
    }
    inline fn decOwner(owner: usize) void {
        const cnt: *u32 = @ptrFromInt(owner & ~@as(usize, 1));
        cnt.* -= 1;
        if (cnt.* == 0) @call(.never_inline, dropOwnerZero, .{owner});
    }

    fn dropOwnerZero(owner: usize) void {
        const addr = owner & ~@as(usize, 1);
        if ((owner & 1) != 0) {
            const len = hdrPtr(owner).alloc_len & len_mask;
            trackFree(len);
            if (len <= slab_caps[slab_classes - 1]) {
                const cls = slabClass(len);
                if (slab_counts[cls] < slab_max_mag) {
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
        const len = ext.alloc_len & len_mask;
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
        hdrPtr(mem.owner).alloc_len = len | (@as(usize, flag) << len_shift);
        return V.mk(V.TAG_HEAP_STR, mem.owner);
    }
    pub inline fn dropInline(mem: anytype) void {
        dropOwnerZero(mem.owner);
    }
    pub inline fn tryAppend(a: *V, right_bytes: []const u8) bool {
        if (comptime !use_arc) return false;
        if (!a.isHeapStr() or (a.bits & 1) == 0) return false;
        const owner: usize = @intCast(a.bits & V.PTR_MASK);
        const hdr = hdrPtr(owner);
        if (hdr.refs != 1) return false;
        const cur = hdr.alloc_len & len_mask;
        if (cur > slab_caps[slab_classes - 1]) return false;
        const total = cur + right_bytes.len;
        if (total > slab_caps[slabClass(cur)]) return false;
        const base: [*]u8 = @ptrFromInt((owner & ~@as(usize, 1)) + @sizeOf(Header));
        @memcpy(base[cur..total], right_bytes);
        hdr.raw_hash, hdr.alloc_len = .{ 0, total };
        if (report_memory) live_bytes, peak_bytes = .{ live_bytes + right_bytes.len, @max(peak_bytes, live_bytes + right_bytes.len) };
        return true;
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
