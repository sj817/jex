// Standalone atomic ref-counted SharedArrayBuffer backing storage (SharedArrayBufferBuiltin).
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const ArrayBufferObj = _zls.ArrayBufferObj;
const Builtins = _zls.Builtins;
const ByteStorage = _zls.ByteStorage;
const Collection = _zls.Collection;
const Flow = _zls.Flow;
const V = _zls.V;
const boolean = _zls.boolean;
const num = _zls.num;
const str = _zls.str;
// @jex-zls:end

pub const SharedArrayBufferBuiltin = struct {
    const work_alloc = std.heap.smp_allocator;
    const tag_key = "\x00sab";
    const ptr_key = "\x00sab_ptr";
    const max_byte_len: usize = 1024 * 1024 * 1024;
    const block_align: std.mem.Alignment = .@"8";

    pub const SharedBlock = struct {
        refs: std.atomic.Value(u32),
        len: usize,
        ptr: [*]align(8) u8,

        pub fn slice(self: *const SharedBlock) []align(8) u8 {
            return self.ptr[0..self.len];
        }

        pub fn rawBytes(self: *const SharedBlock) []u8 {
            return self.ptr[0..self.len];
        }

        pub fn retain(self: *SharedBlock) *SharedBlock {
            _ = self.refs.fetchAdd(1, .acq_rel);
            return self;
        }

        pub fn release(self: *SharedBlock) void {
            if (self.refs.fetchSub(1, .acq_rel) == 1) {
                const backing_len = if (self.len == 0) @as(usize, 8) else self.len;
                const mem: []align(8) u8 = self.ptr[0..backing_len];
                work_alloc.free(mem);
                work_alloc.destroy(self);
            }
        }
    };

    const RegEntry = struct {
        addr: usize,
        blk: *SharedBlock,
        live_storages: u32,
    };

    var reg_lock: std.atomic.Value(bool) = .init(false);
    var reg_has_any: std.atomic.Value(bool) = .init(false);
    var reg_items: std.ArrayList(RegEntry) = .empty;

    fn lockReg() void {
        while (reg_lock.cmpxchgWeak(false, true, .acquire, .monotonic) != null) {
            std.atomic.spinLoopHint();
        }
    }

    fn unlockReg() void {
        reg_lock.store(false, .release);
    }

    fn registerBacking(addr: usize, blk: *SharedBlock) void {
        lockReg();
        defer unlockReg();

        for (reg_items.items) |*it| {
            if (it.addr == addr) {
                it.live_storages += 1;
                return;
            }
        }

        reg_items.append(work_alloc, .{
            .addr = addr,
            .blk = blk,
            .live_storages = 1,
        }) catch @panic("out of memory");
        reg_has_any.store(true, .release);
    }

    pub fn lookupByDataPtr(ptr: [*]const u8) ?*SharedBlock {
        if (!reg_has_any.load(.acquire)) {
            return null;
        }

        const addr = @intFromPtr(ptr);
        lockReg();
        defer unlockReg();

        for (reg_items.items) |it| {
            if (it.addr == addr) {
                return it.blk;
            }
        }

        return null;
    }

    pub fn releaseIfShared(ptr: [*]const u8) bool {
        if (!reg_has_any.load(.acquire)) {
            return false;
        }

        const addr = @intFromPtr(ptr);
        var to_release: ?*SharedBlock = null;
        lockReg();

        var i: usize = 0;
        while (i < reg_items.items.len) : (i += 1) {
            if (reg_items.items[i].addr != addr) {
                continue;
            }

            to_release = reg_items.items[i].blk;
            reg_items.items[i].live_storages -= 1;
            if (reg_items.items[i].live_storages == 0) {
                _ = reg_items.swapRemove(i);
                if (reg_items.items.len == 0) {
                    reg_items.deinit(work_alloc);
                    reg_items = .empty;
                    reg_has_any.store(false, .release);
                }
            }
            break;
        }

        unlockReg();

        if (to_release) |blk| {
            blk.release();
            return true;
        }

        return false;
    }

    pub fn allocBlock(len: usize) error{ RangeError, OutOfMemory }!*SharedBlock {
        if (len > max_byte_len) {
            return error.RangeError;
        }

        const backing_len = if (len == 0) @as(usize, 8) else len;
        const mem = try work_alloc.alignedAlloc(u8, block_align, backing_len);
        errdefer work_alloc.free(mem);
        @memset(mem, 0);

        const blk = try work_alloc.create(SharedBlock);
        blk.* = .{
            .refs = .init(1),
            .len = len,
            .ptr = mem.ptr,
        };
        return blk;
    }

    pub fn retainBlock(blk: *SharedBlock) *SharedBlock {
        return blk.retain();
    }

    pub fn releaseBlock(blk: *SharedBlock) void {
        blk.release();
    }

    pub fn adoptBlockAsArrayBuffer(blk: *SharedBlock) V {
        const st = ByteStorage.adopt(blk.rawBytes());
        const ab = ArrayBufferObj.wrap(st);
        ab.is_shared = true;
        registerBacking(@intFromPtr(blk.ptr), blk);
        return Collection.makeArrayBuffer(ab);
    }

    pub fn sliceBlock(
        src: *const SharedBlock,
        begin: usize,
        end: usize,
    ) error{ RangeError, OutOfMemory }!*SharedBlock {
        const lo = @min(begin, src.len);
        const hi = @min(end, src.len);
        const out_len = if (hi > lo) hi - lo else 0;
        const dst = try allocBlock(out_len);
        if (out_len > 0) {
            @memcpy(dst.rawBytes(), src.rawBytes()[lo..hi]);
        }

        return dst;
    }

    fn parseIndex(v: V, len: usize) usize {
        if (v.isUndef() or v.isNil() or !v.isNum()) {
            return 0;
        }

        const x = v.asNum();
        if (std.math.isNan(x)) {
            return 0;
        }

        const t = @trunc(x);
        if (t < 0) {
            const adj = @as(f64, @floatFromInt(len)) + t;
            if (adj <= 0) {
                return 0;
            }

            return @intFromFloat(@min(adj, @as(f64, @floatFromInt(len))));
        }

        return @intFromFloat(@min(t, @as(f64, @floatFromInt(len))));
    }

    pub fn parseByteLength(v: V) ?usize {
        if (v.isUndef()) {
            return 0;
        }

        if (!v.isNum()) {
            _ = Flow.throwError("RangeError", "Invalid SharedArrayBuffer length");
            return null;
        }

        const x = v.asNum();
        if (!std.math.isFinite(x)) {
            _ = Flow.throwError("RangeError", "Invalid SharedArrayBuffer length");
            return null;
        }

        const t = @trunc(x);
        if (t < 0 or t > @as(f64, @floatFromInt(max_byte_len))) {
            _ = Flow.throwError("RangeError", "SharedArrayBuffer length out of range");
            return null;
        }

        return @intFromFloat(t);
    }

    fn wrapBlock(blk: *SharedBlock) V {
        const addr: f64 = @floatFromInt(@intFromPtr(blk));
        return Collection.make(false, &.{
            str(tag_key),
            boolean(true),
            str(ptr_key),
            num(addr),
            str("byteLength"),
            num(@floatFromInt(blk.len)),
        });
    }

    pub fn getBlockFromArrayBuffer(ab: *const ArrayBufferObj) ?*SharedBlock {
        if (!ab.is_shared) {
            return null;
        }

        return lookupByDataPtr(ab.storage.data.ptr);
    }

    pub fn getBlockFromV(v: V) ?*SharedBlock {
        if (!v.isCol()) {
            return null;
        }

        const col = v.asCol();
        if (col.kind == .array_buffer) {
            return getBlockFromArrayBuffer(col.data.array_buffer.?);
        }

        if (col.kind != .object) {
            return null;
        }

        const tag = col.lookup(tag_key) orelse return null;
        if (!tag.isBool() or !tag.asBool()) {
            return null;
        }

        const ptr_v = col.lookup(ptr_key) orelse return null;
        if (!ptr_v.isNum()) {
            return null;
        }

        const raw = ptr_v.asNum();
        if (!std.math.isFinite(raw) or raw <= 0) {
            return null;
        }

        const addr: usize = @intFromFloat(raw);
        return @ptrFromInt(addr);
    }

    pub fn isSharedArrayBuffer(v: V) bool {
        if (v.isCol() and v.asCol().kind == .array_buffer) {
            return v.asCol().data.array_buffer.?.is_shared;
        }

        return getBlockFromV(v) != null;
    }

    pub fn isSharedArrayBufferV(args: []const V) V {
        defer Builtins.release(args);
        return boolean(isSharedArrayBuffer(Builtins.arg(args, 0)));
    }

    pub fn create(args: []const V) V {
        defer Builtins.release(args);
        const len = parseByteLength(Builtins.arg(args, 0)) orelse return .undef;
        const blk = allocBlock(len) catch {
            return Flow.throwError("RangeError", "Failed to allocate SharedArrayBuffer");
        };
        return adoptBlockAsArrayBuffer(blk);
    }

    pub fn byteLength(base: V) V {
        if (base.isCol() and base.asCol().kind == .array_buffer) {
            const ab = base.asCol().data.array_buffer.?;
            if (ab.is_shared) {
                return num(@floatFromInt(ab.storage.data.len));
            }
        }

        const blk = getBlockFromV(base) orelse {
            return Flow.throwError("TypeError", "Receiver is not a SharedArrayBuffer");
        };
        return num(@floatFromInt(blk.len));
    }

    pub fn slice(base: V, args: []const V) V {
        defer Builtins.release(args);
        const src = getBlockFromV(base) orelse {
            return Flow.throwError("TypeError", "Receiver is not a SharedArrayBuffer");
        };
        const begin = parseIndex(Builtins.arg(args, 0), src.len);
        const a1 = Builtins.arg(args, 1);
        const end = if (a1.isUndef()) src.len else parseIndex(a1, src.len);
        const dst = sliceBlock(src, begin, end) catch {
            return Flow.throwError("RangeError", "Failed to slice SharedArrayBuffer");
        };
        if (base.isCol() and base.asCol().kind == .array_buffer) {
            return adoptBlockAsArrayBuffer(dst);
        }

        return wrapBlock(dst);
    }

    pub fn deinitV(v: V) void {
        if (v.isCol() and v.asCol().kind == .array_buffer) {
            return;
        }

        if (getBlockFromV(v)) |blk| {
            releaseBlock(blk);
            if (v.isCol()) {
                if (v.asCol().lookup(ptr_key)) |slot| {
                    slot.* = num(0);
                }
            }
        }
    }
};
