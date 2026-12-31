// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const use_arc = _zls.use_arc;
const report_memory = _zls.report_memory;
const feat = _zls.feat;
const globals = _zls.globals;
const entry = _zls.entry;
const AsyncHooksRuntime = _zls.AsyncHooksRuntime;
const BigIntBuiltin = _zls.BigIntBuiltin;
const Builtins = _zls.Builtins;
const CallStack = _zls.CallStack;
const CallableProps = _zls.CallableProps;
const Collection = _zls.Collection;
const CollectionPool = _zls.CollectionPool;
const ConsoleExtra = _zls.ConsoleExtra;
const EventLoop = _zls.EventLoop;
const FsFdTable = _zls.FsFdTable;
const Microtasks = _zls.Microtasks;
const NodeFs37 = _zls.NodeFs37;
const NodeHttpAgent = _zls.NodeHttpAgent;
const NodeModuleHooks = _zls.NodeModuleHooks;
const NodeNapi = _zls.NodeNapi;
const NodeNetWt39 = _zls.NodeNetWt39;
const NodeProcessBinding = _zls.NodeProcessBinding;
const NodeSqlite = _zls.NodeSqlite;
const NodeTtyStreams = _zls.NodeTtyStreams;
const NodeZlibBrotli = _zls.NodeZlibBrotli;
const NumberBuiltin = _zls.NumberBuiltin;
const ObjectUrlRegistry = _zls.ObjectUrlRegistry;
const Objects = _zls.Objects;
const Ops = _zls.Ops;
const PerfHist = _zls.PerfHist;
const PerfHooks = _zls.PerfHooks;
const ProcessBuiltin = _zls.ProcessBuiltin;
const ProcessEvents = _zls.ProcessEvents;
const ProcessExtra = _zls.ProcessExtra;
const ProcessExtra39 = _zls.ProcessExtra39;
const ProxyOps = _zls.ProxyOps;
const RegexCache = _zls.RegexCache;
const SymbolRuntime = _zls.SymbolRuntime;
const TestRuntime = _zls.TestRuntime;
const WeakRuntime = _zls.WeakRuntime;
const WorkerBuiltin = _zls.WorkerBuiltin;
// @jex-zls:end
pub const std = @import("std");
pub fn globalSlot(i: usize) *V {
    if (globals.len == 0) unreachable;
    if (globals[i]) |*value| return value;
    if (comptime @hasDecl(@This(), "initLazyGlobal")) if (@This().initLazyGlobal(i)) |value| return value;
    fail("module variable used before initialization");
}
fn dropGlobals() void {
    for (globals) |slot| if (slot) |value| value.drop();
}
pub const ascii_chars: [128]u8 = std.simd.iota(u8, 128);
pub const String = struct {
    const Header = extern struct { refs: u32, raw_hash: u32 = 0, alloc_len: usize };
    const ExtHeader = extern struct { refs: u32, raw_hash: u32 = 0, base_ptr: [*]u8, alloc_len: usize };
    const max_shared_alloc: usize = 4096;
    const len_shift = @bitSizeOf(usize) - 2;
    const len_mask: usize = (@as(usize, 1) << len_shift) - 1;
    inline fn isAscii(s: String) bool {
        if (use_arc and s.owner != 0) {
            const addr, const is_inl = .{ s.owner & ~@as(usize, 1), (s.owner & 1) != 0 };
            const rp: *usize = if (is_inl) &@as(*Header, @ptrFromInt(addr)).alloc_len else &@as(*ExtHeader, @ptrFromInt(addr)).alloc_len;
            const f, const plen = .{ rp.* >> len_shift, rp.* & len_mask };
            if (f == 1) return true;
            if (f == 0) {
                const ok = Builtins.isAscii((if (is_inl) @as([*]const u8, @ptrFromInt(addr + @sizeOf(Header))) else @as(*ExtHeader, @ptrFromInt(addr)).base_ptr)[0..plen]);
                rp.* = plen | (@as(usize, if (ok) 1 else 2) << len_shift);
                if (ok or s.bytes.len == plen) return ok;
            }
        }
        return Builtins.isAscii(s.bytes);
    }
    bytes: []const u8,
    owner: if (use_arc) usize else bool = if (use_arc) 0 else false,
    const slab_classes = 4;
    const slab_max_mag: usize = 256;
    const slab_caps = [slab_classes]usize{ 32, 64, 128, 256 };
    var slab_heads: [slab_classes]?*anyopaque = @splat(null);
    var slab_counts: [slab_classes]usize = @splat(0);
    inline fn setAllocLen(owner: usize, v: usize) void {
        @as(*Header, @ptrFromInt(owner & ~@as(usize, 1))).alloc_len = v;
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
    fn allocInline(len: usize) struct { dst: []u8, owner: usize } {
        const base: [*]align(@alignOf(Header)) u8 = if (len <= slab_caps[slab_classes - 1]) blk: {
            const cls = slabClass(len);
            if (slab_heads[cls]) |h| {
                slab_heads[cls], slab_counts[cls] = .{ @as(*?*anyopaque, @ptrCast(@alignCast(h))).*, slab_counts[cls] - 1 };
                break :blk @ptrCast(@alignCast(h));
            }
            break :blk (allocator.alignedAlloc(u8, .fromByteUnits(@alignOf(Header)), @sizeOf(Header) + slab_caps[cls]) catch @panic("out of memory")).ptr;
        } else (allocator.alignedAlloc(u8, .fromByteUnits(@alignOf(Header)), @sizeOf(Header) + len) catch @panic("out of memory")).ptr;
        @as(*Header, @ptrCast(base)).* = .{ .refs = 1, .raw_hash = 0, .alloc_len = len };
        trackAlloc(len);
        return .{ .dst = base[@sizeOf(Header)..][0..len], .owner = @intFromPtr(base) | 1 };
    }
    fn copy(src: []const u8) V {
        if (src.len == 0 or (src.len == 1 and src[0] < 128)) return if (src.len == 0) str("") else str(ascii_chars[src[0]..][0..1]);
        if (!use_arc) return adopt(allocator.dupe(u8, src) catch @panic("out of memory"));
        const mem = allocInline(src.len);
        @memcpy(mem.dst, src);
        return .{ .str = .{ .bytes = mem.dst, .owner = mem.owner } };
    }
    fn concat(left: []const u8, right: []const u8) V {
        const total = left.len + right.len;
        if (total == 0 or (total == 1 and (if (left.len == 1) left[0] else right[0]) < 128)) return if (total == 0) str("") else str(ascii_chars[if (left.len == 1) left[0] else right[0]..][0..1]);
        if (!use_arc) return adopt(std.mem.concat(allocator, u8, &.{ left, right }) catch @panic("out of memory"));
        const mem = allocInline(total);
        if (left.len > 0) @memcpy(mem.dst[0..left.len], left);
        if (right.len > 0) @memcpy(mem.dst[left.len..], right);
        return .{ .str = .{ .bytes = mem.dst, .owner = mem.owner } };
    }
    fn adopt(bytes: []u8) V {
        if (bytes.len == 0 or (bytes.len == 1 and bytes[0] < 128)) {
            defer allocator.free(bytes);
            return if (bytes.len == 0) str("") else str(ascii_chars[bytes[0]..][0..1]);
        }
        var s = String{ .bytes = bytes };
        if (use_arc) {
            const ext = allocator.create(ExtHeader) catch @panic("out of memory");
            ext.*, s.owner = .{ .{ .refs = 1, .raw_hash = 0, .base_ptr = bytes.ptr, .alloc_len = bytes.len }, @intFromPtr(ext) };
        } else s.owner = true;
        trackAlloc(bytes.len);
        return .{ .str = s };
    }
    inline fn sliceOf(base: String, sub: []const u8) V {
        if (sub.len == 0 or (sub.len == 1 and sub[0] < 128)) return if (sub.len == 0) str("") else str(ascii_chars[sub[0]..][0..1]);
        if (!use_arc) return if (!base.owner) str(sub) else @call(.never_inline, copy, .{sub});
        if (base.owner == 0) return str(sub);
        const addr = base.owner & ~@as(usize, 1);
        const alloc_len = (if ((base.owner & 1) != 0) @as(*const Header, @ptrFromInt(addr)).alloc_len else @as(*const ExtHeader, @ptrFromInt(addr)).alloc_len) & len_mask;
        if (alloc_len <= max_shared_alloc or sub.len >= (alloc_len + 3) / 4) {
            @as(*u32, @ptrFromInt(addr)).* += 1;
            return .{ .str = .{ .bytes = sub, .owner = base.owner } };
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
            const addr, const is_inl = .{ s.owner & ~@as(usize, 1), (s.owner & 1) != 0 };
            const hp, const plen, const bp = .{ @as(*u32, if (is_inl) &@as(*Header, @ptrFromInt(addr)).raw_hash else &@as(*ExtHeader, @ptrFromInt(addr)).raw_hash), (if (is_inl) @as(*const Header, @ptrFromInt(addr)).alloc_len else @as(*const ExtHeader, @ptrFromInt(addr)).alloc_len) & len_mask, if (is_inl) @as([*]const u8, @ptrFromInt(addr + @sizeOf(Header))) else @as(*const ExtHeader, @ptrFromInt(addr)).base_ptr };
            if (s.bytes.len == plen and s.bytes.ptr == bp) {
                if (hp.* == 0) hp.* = @max(1, @as(u32, @truncate(std.hash.Wyhash.hash(2, s.bytes))));
                return hp.*;
            }
        }
        return @max(1, @as(u32, @truncate(std.hash.Wyhash.hash(2, s.bytes))));
    }
    fn concatValues(a: V, b: V) V {
        if (a.str.bytes.len == 0 or b.str.bytes.len == 0) return if (a.str.bytes.len == 0) (if (Flow.ignore(a) == .undef) b else unreachable) else if (Flow.ignore(b) == .undef) a else unreachable;
        if (Ops.tryAppendInPlace(a, b)) |res| return res;
        defer a.drop();
        defer b.drop();
        return concat(a.str.bytes, b.str.bytes);
    }
    fn dropZero(s: String) void {
        if (!use_arc) return allocator.free(blk: {
            trackFree(s.bytes.len);
            break :blk s.bytes;
        });
        if ((s.owner & 1) != 0) {
            const base: [*]align(@alignOf(Header)) u8, const alloc_len = .{ @ptrFromInt(s.owner & ~@as(usize, 1)), @as(*const Header, @ptrFromInt(s.owner & ~@as(usize, 1))).alloc_len & len_mask };
            trackFree(alloc_len);
            if (alloc_len <= slab_caps[slab_classes - 1]) {
                const cls = slabClass(alloc_len);
                if (slab_counts[cls] < slab_max_mag) {
                    @as(*?*anyopaque, @ptrCast(base)).* = slab_heads[cls];
                    slab_heads[cls], slab_counts[cls] = .{ base, slab_counts[cls] + 1 };
                    return;
                } else return allocator.free(base[0 .. @sizeOf(Header) + slab_caps[cls]]);
            }
            allocator.free(base[0 .. @sizeOf(Header) + alloc_len]);
        } else {
            const ext: *ExtHeader = @ptrFromInt(s.owner);
            trackFree(ext.alloc_len & len_mask);
            allocator.free(ext.base_ptr[0 .. ext.alloc_len & len_mask]);
            allocator.destroy(ext);
        }
    }
    pub inline fn isStatic(v: V) bool {
        return v.isStr() and (if (use_arc) v.asStr().owner == 0 else !v.asStr().owner);
    }
    pub inline fn finishInline(mem: anytype, len: usize, flag: u2) V {
        if (comptime use_arc) if (flag != 0) setAllocLen(mem.owner, len | (@as(usize, flag) << len_shift));
        return V.makeStr(.{ .bytes = mem.dst[0..len], .owner = mem.owner });
    }
    pub inline fn dropInline(mem: anytype) void {
        V.makeStr(.{ .bytes = mem.dst, .owner = mem.owner }).drop();
    }
    pub inline fn tryAppend(a: *V, right_bytes: []const u8) bool {
        if (comptime !use_arc) return false;
        const left = a.asStr();
        if ((left.owner & 1) == 0) return false;
        const base: [*]align(@alignOf(Header)) u8, const hdr: *Header = .{ @ptrFromInt(left.owner & ~@as(usize, 1)), @ptrFromInt(left.owner & ~@as(usize, 1)) };
        const cur, const total = .{ hdr.alloc_len & len_mask, left.bytes.len + right_bytes.len };
        if (hdr.refs != 1 or cur != left.bytes.len or left.bytes.ptr != base + @sizeOf(Header) or cur > slab_caps[slab_classes - 1] or total > slab_caps[slabClass(cur)]) return false;
        @memcpy(base[@sizeOf(Header) + cur ..][0..right_bytes.len], right_bytes);
        hdr.raw_hash, hdr.alloc_len = .{ 0, total };
        if (report_memory) live_bytes, peak_bytes = .{ live_bytes + total - cur, @max(peak_bytes, live_bytes + total - cur) };
        a.* = V.makeStr(.{ .bytes = base[@sizeOf(Header)..][0..total], .owner = left.owner });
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
var allocated: usize = 0;
var freed: usize = 0;
pub var live_bytes: usize = 0;
pub var peak_bytes: usize = 0;
pub const Frame = struct {
    receiver: V = .undef,
    args: []const V,
    env: []const V = &.{},
    self_env: ?*Collection = null,
    fn releaseExtra(self: Frame, arity: usize) void {
        if (self.args.len > arity) Builtins.release(self.args[arity..]);
    }
    fn take(self: Frame, cursor: *usize, i: usize) V {
        cursor.* = i + 1;
        return Builtins.arg(self.args, i);
    }
};
pub const Callable = struct {
    const FnKind = enum(u8) { normal, async_fn, gen_fn, async_gen_fn };
    code: *const fn (Frame) V,
    env: ?*Collection,
    named: u32,
    arity: u16,
    fn_kind: FnKind = .normal,
    fn make(code: *const fn (Frame) V, arity: usize, named: usize, values: []const V) V {
        return makeKind(code, arity, named, values, .normal);
    }
    fn makeKind(code: *const fn (Frame) V, arity: usize, named: usize, values: []const V, kind: FnKind) V {
        const env = if (named == 0) Collection.make(true, values).collection else null;
        return .{ .callable = .{ .code = code, .arity = @intCast(@min(arity, 65535)), .named = @intCast(named), .env = env, .fn_kind = kind } };
    }
    fn call(self: Callable, args: []const V) V {
        return self.code(.{ .args = args, .env = if (self.env) |e| e.items else &.{}, .self_env = self.env });
    }
    fn callWithReceiver(self: Callable, receiver: V, args: []const V) V {
        return self.code(.{ .receiver = receiver, .args = args, .env = if (self.env) |e| e.items else &.{}, .self_env = self.env });
    }
    fn invoke(value: V, args: []const V) V {
        defer value.drop();
        if (comptime feat.proxy) if (ProxyOps.isProxy(value)) return ProxyOps.trapApply(value, .undef, args);
        if (value != .callable) fail("expected callable value");
        return value.callable.call(args);
    }
    fn callback(self: Callable, borrowed: []const V) V {
        const len = @min(self.arity, borrowed.len);
        if (len <= 16) {
            var args: [16]V = undefined;
            for (borrowed[0..len], 0..) |v, i| args[i] = v.read();
            return self.call(args[0..len]);
        }
        const args = allocator.alloc(V, len) catch @panic("out of memory");
        defer allocator.free(args);
        for (borrowed[0..len], 0..) |v, i| args[i] = v.read();
        return self.call(args);
    }
};
pub const V = union(enum) {
    undef,
    nil,
    num: f64,
    boolean: bool,
    str: String,
    collection: *Collection,
    callable: Callable,
    pub inline fn isNum(self: V) bool {
        return self == .num;
    }
    pub inline fn isStr(self: V) bool {
        return self == .str;
    }
    pub inline fn isCol(self: V) bool {
        return self == .collection;
    }
    pub inline fn isCall(self: V) bool {
        return self == .callable;
    }
    pub inline fn isBool(self: V) bool {
        return self == .boolean;
    }
    pub inline fn isNil(self: V) bool {
        return self == .nil;
    }
    pub inline fn isUndef(self: V) bool {
        return self == .undef;
    }
    pub inline fn asNum(self: V) f64 {
        return self.num;
    }
    pub inline fn asStr(self: V) String {
        return self.str;
    }
    pub inline fn asCol(self: V) *Collection {
        return self.collection;
    }
    pub inline fn asCall(self: V) Callable {
        return self.callable;
    }
    pub inline fn asBool(self: V) bool {
        return self.boolean;
    }
    pub const View = V;
    pub inline fn view(self: V) View {
        return self;
    }
    pub inline fn makeCol(p: *Collection) V {
        return .{ .collection = p };
    }
    pub inline fn makeCall(c: Callable) V {
        return .{ .callable = c };
    }
    pub inline fn makeStr(s: String) V {
        return .{ .str = s };
    }
    pub inline fn makeNum(n: f64) V {
        return .{ .num = n };
    }
    pub inline fn makeBool(b: bool) V {
        return .{ .boolean = b };
    }
    pub inline fn strBytes(self: V) []const u8 {
        return self.str.bytes;
    }
    fn storage(v: V) ?*Collection {
        return if (v == .collection) v.collection else if (v == .callable) v.callable.env else null;
    }
    fn readNoArc(v: V) V {
        return if (v != .callable) (if (v == .collection) v.collection.read() else if (v == .str and v.str.owner) String.concat(v.str.bytes, "") else v) else .{ .callable = .{ .code = v.callable.code, .env = if (v.callable.env) |e| e.read().collection else null, .named = v.callable.named, .arity = v.callable.arity, .fn_kind = v.callable.fn_kind } };
    }
    fn dropNoArc(v: V) void {
        if (v.storage()) |node| return node.dropZero();
        if (v == .str and v.str.owner) String.dropZero(v.str);
    }
    fn read(v: V) V {
        if (comptime !use_arc) return @call(.never_inline, readNoArc, .{v});
        if (@intFromEnum(std.meta.activeTag(v)) >= @intFromEnum(std.meta.Tag(V).str)) switch (v) {
            .str => |s| if (s.owner != 0) blk: {
                @as(*u32, @ptrFromInt(s.owner & ~@as(usize, 1))).* += 1;
                break :blk;
            },
            .collection => |c| c.refs += 1,
            .callable => |c| if (c.env) |env| blk: {
                env.refs += 1;
                break :blk;
            },
            else => unreachable,
        };
        return v;
    }
    fn drop(v: V) void {
        if (comptime !use_arc) return @call(.never_inline, dropNoArc, .{v});
        if (@intFromEnum(std.meta.activeTag(v)) >= @intFromEnum(std.meta.Tag(V).str)) switch (v) {
            .str => |s| if (s.owner != 0) {
                const cnt: *u32 = @ptrFromInt(s.owner & ~@as(usize, 1));
                cnt.* -= 1;
                if (cnt.* == 0) @call(.never_inline, String.dropZero, .{s});
            },
            .collection => |c| c.drop(),
            .callable => |c| if (c.env) |env| env.drop(),
            else => unreachable,
        };
    }
    fn stepCell(cell: V, inc: bool, prefix: bool) V {
        defer cell.drop();
        return step(&cell.collection.items[0], inc, prefix);
    }
    fn step(slot: *V, inc: bool, prefix: bool) V {
        if (comptime feat.bigint) if (slot.* == .collection and slot.collection.kind == .bigint) {
            const old, const next = .{ slot.read(), BigIntBuiltin.stepOne(slot.collection, inc) };
            slot.replace(next.read());
            (if (prefix) old else next).drop();
            return if (prefix) next else old;
        };
        const old = slot.numeric();
        const next = num(if (inc) old + 1 else old - 1);
        slot.replace(next);
        return if (prefix) next else num(old);
    }
    fn replace(slot: *V, next: V) void {
        const old = slot.*;
        slot.* = next;
        old.drop();
    }
    fn truth(v: V) bool {
        defer v.drop();
        return v.truthy();
    }
    fn truthy(v: V) bool {
        return switch (v) {
            .nil, .undef => false,
            .num => |x| x != 0 and !std.math.isNan(x),
            .boolean => |x| x,
            .str => |s| s.bytes.len > 0,
            .collection => |c| if (comptime feat.bigint) (if (c.kind == .bigint) !c.data.bigint.?.isZero() else true) else true,
            .callable => true,
        };
    }
    fn number(v: V) f64 {
        defer v.drop();
        return v.numeric();
    }
    fn numeric(v: V) f64 {
        return switch (v) {
            .num => |x| x,
            .boolean => |b| if (b) 1 else 0,
            .nil => 0,
            .undef => std.math.nan(f64),
            .str => NumberBuiltin.toNumber(v),
            .collection => |c| if (c.kind == .date) c.data.time_ms else NumberBuiltin.objectToNumber(v),
            .callable => fail("function coercion"),
        };
    }
    fn equal(a: V, b: V) bool {
        defer a.drop();
        defer b.drop();
        return same(a, b);
    }
    fn same(a: V, b: V) bool {
        if (std.meta.activeTag(a) != std.meta.activeTag(b)) return false;
        return switch (a) {
            .nil, .undef => true,
            .num => |n| n == b.num,
            .boolean => |x| x == b.boolean,
            .str => |s| String.eql(s.bytes, b.str.bytes),
            .collection => |c| blk: {
                if (comptime feat.bigint) if (c.kind == .bigint) break :blk b.collection.kind == .bigint and c.data.bigint.?.eql(b.collection.data.bigint.?);
                if (comptime feat.symbol) if (c.kind == .symbol) break :blk b.collection.kind == .symbol and c.data.symbol.?.id == b.collection.data.symbol.?.id;
                break :blk c.id == b.collection.id;
            },
            .callable => |c| if (c.env) |env| b.callable.env != null and c.code == b.callable.code and env.id == b.callable.env.?.id else c.named == b.callable.named,
        };
    }
    fn sameValueZero(a: V, b: V) bool {
        return (a == .num and b == .num and std.math.isNan(a.num) and std.math.isNan(b.num)) or same(a, b);
    }
    fn sameValue(a: V, b: V) bool {
        return if (a == .num and b == .num) (std.math.isNan(a.num) and std.math.isNan(b.num)) or (if (a.num == 0 and b.num == 0) std.math.signbit(a.num) == std.math.signbit(b.num) else a.num == b.num) else same(a, b);
    }
    fn text(v: V, buf: *[64]u8) []const u8 {
        return switch (v) {
            .undef => "undefined",
            .nil => "null",
            .boolean => |b| if (b) "true" else "false",
            .str => |s| s.bytes,
            .collection => "[object Object]",
            .callable => "function () { [native code] }",
            .num => |n| blk: {
                if (std.math.isNan(n) or std.math.isInf(n) or n == 0) return if (std.math.isNan(n)) "NaN" else if (std.math.isInf(n)) (if (n < 0) "-Infinity" else "Infinity") else if (std.math.signbit(n)) "-0" else "0";
                if (@abs(n) >= 1e21 or @abs(n) < 1e-6) {
                    const s = std.fmt.bufPrint(buf, "{e}", .{n}) catch unreachable;
                    const i = std.mem.indexOfScalar(u8, s, 'e') orelse return s;
                    if (s[i + 1] == '-' or s[i + 1] == '+') return s;
                    std.mem.copyBackwards(u8, buf[i + 2 .. s.len + 1], s[i + 1 ..]);
                    buf[i + 1] = '+';
                    break :blk buf[0 .. s.len + 1];
                }
                break :blk std.fmt.bufPrint(buf, "{d}", .{n}) catch unreachable;
            },
        };
    }
};
pub var pending: ?V = null;
pub var process_exiting: bool = false;
pub var process_exit_code: u8 = 0;
pub var process_exit_emitted: bool = false;
pub const Flow = struct {
    kind: enum { normal, returned, stop, next } = .normal,
    label: usize = 0,
    value: V = .undef,
    saved: ?V = null,
    fn abrupt(self: *const Flow) bool {
        return process_exiting or pending != null or self.kind != .normal;
    }
    fn pause(self: *Flow) Flow {
        var prior = self.*;
        prior.saved, pending, self.* = .{ pending, null, .{} };
        return prior;
    }
    fn restore(self: *Flow, prior: Flow) void {
        if (self.abrupt()) {
            prior.value.drop();
            if (prior.saved) |v| v.drop();
        } else self.*, pending, self.saved = .{ prior, prior.saved, null };
    }
    fn caught() V {
        defer pending = null;
        return pending.?;
    }
    fn checked(value: V) ?V {
        if (!process_exiting and pending == null) return value;
        return if (Flow.ignore(value) == .undef) null else null;
    }
    fn ignore(value: V) V {
        value.drop();
        return .undef;
    }
    const typeNameBorrowed = Ops.typeNameBorrowed;
    const typeName = Ops.typeName;
    const isError = Ops.isError;
    const isDomException = Ops.isDomException;
    const isEventTarget = Ops.isEventTarget;
    const isKind = Ops.isKind;
    const isEvent = Ops.isEvent;
    const isTagged = Ops.isTagged;
    const isBufferInstance = Ops.isBufferInstance;
    const isTextCodec = Ops.isTextCodec;
    const isBlob = Ops.isBlob;
    const isTypedArray = Ops.isTypedArray;
    const isStream = Ops.isStream;
    const isWebStream = Ops.isWebStream;
    const isCryptoKey = Ops.isCryptoKey;
    const isObjectInstance = Ops.isObjectInstance;
    const makeNamedError = Ops.makeNamedError;
    const makeError = Ops.makeError;
    const throwError = Ops.throwError;
    const report = Ops.report;
};
pub fn fail(msg: []const u8) noreturn {
    std.debug.print("Jex 0.1 unsupported: {s}\n", .{msg});
    std.process.exit(2);
}
pub fn num(n: f64) V {
    return .{ .num = n };
}
pub fn boolean(b: bool) V {
    return .{ .boolean = b };
}
pub fn str(s: []const u8) V {
    return .{ .str = .{ .bytes = s } };
}
pub var allocator: std.mem.Allocator = undefined;
pub var global_io: std.Io = undefined;
pub var output: *std.Io.Writer = undefined;
comptime {
    if (@sizeOf(Callable) != 24 or @sizeOf(V) != 32 or @offsetOf(String.Header, "refs") != 0 or @sizeOf(String.Header) != 16 or @offsetOf(String.ExtHeader, "refs") != 0 or @sizeOf(String.ExtHeader) != 24) @compileError("runtime layout mismatch");
}
var raw_args: std.process.Args = undefined;
pub var argv: []const [:0]const u8 = &.{};
var argv_ready: bool = false;
var argv_arena: ?std.heap.ArenaAllocator = null;
pub fn ensureArgv() []const [:0]const u8 {
    if (!argv_ready) {
        argv_arena = std.heap.ArenaAllocator.init(allocator);
        argv = raw_args.toSlice(argv_arena.?.allocator()) catch @panic("out of memory");
        argv_ready = true;
    }
    return argv;
}
fn freeArgv() void {
    argv_arena, argv, argv_ready = blk: {
        if (argv_arena) |*arena| arena.deinit();
        break :blk .{ null, &.{}, false };
    };
}
fn argument(i: usize) V {
    const args = ensureArgv();
    return if (i < args.len) str(args[i]) else .undef;
}
fn runCleanup() void {
    dropGlobals();
    inline for (.{ .{ feat.proc_more, ProcessExtra39 }, .{ feat.process_binding, NodeProcessBinding }, .{ feat.napi, NodeNapi }, .{ feat.async_rt, PerfHist }, .{ feat.http_node, NodeHttpAgent }, .{ feat.net or feat.mc, NodeNetWt39 }, .{ feat.sqlite, NodeSqlite }, .{ feat.brotli, NodeZlibBrotli }, .{ feat.events, ProcessEvents }, .{ feat.binary, ObjectUrlRegistry }, .{ feat.fs_os, NodeFs37 }, .{ feat.fs_os, FsFdTable }, .{ feat.regex, RegexCache }, .{ feat.proxy, ProxyOps }, .{ feat.weak, WeakRuntime }, .{ feat.symbol, SymbolRuntime }, .{ feat.util_web, ConsoleExtra }, .{ feat.util_web, NodeTtyStreams }, .{ feat.als_diag, AsyncHooksRuntime }, .{ feat.mod_builtin, NodeModuleHooks }, .{ @hasDecl(ProcessBuiltin, "cleanup"), ProcessBuiltin }, .{ true, CallStack }, .{ true, Objects }, .{ true, CallableProps }, .{ true, CollectionPool }, .{ true, Collection }, .{ true, String } }) |entry_c| if (comptime entry_c[0]) entry_c[1].cleanup();
}
pub fn main(init: std.process.Init.Minimal) !void {
    allocator, raw_args = .{ std.heap.smp_allocator, init.args };
    const needs_threaded_io = feat.async_rt or feat.http_node or feat.net or feat.fetch or feat.http_web or feat.child_proc or feat.cp_ipc or feat.mc or feat.fs_os or feat.crypto or feat.crypto_asym or feat.tls or feat.ws or feat.http2 or feat.sqlite;
    var threaded_io: std.Io.Threaded = if (comptime needs_threaded_io) .init(allocator, .{ .environ = init.environ }) else .init_single_threaded;
    global_io = threaded_io.io();
    if (comptime @hasDecl(ProcessBuiltin, "initMinimal")) ProcessBuiltin.initMinimal(init.environ);
    if (comptime feat.mc) WorkerBuiltin.initWorkerSide();
    if (comptime feat.async_rt) {
        EventLoop.initClock();
        PerfHooks.init();
    }
    if (comptime (feat.net or feat.mc or feat.test_rt or feat.util_web or feat.cp_ipc or feat.proc_more)) _ = ensureArgv();
    var buf: [4096]u8 = undefined;
    var file = std.Io.File.Writer.init(.stdout(), global_io, &buf);
    output = &file.interface;
    entry().drop();
    if (comptime feat.async_rt) if (!process_exiting and pending == null) EventLoop.run() else {
        EventLoop.cleanup();
        Microtasks.cleanup();
    };
    if (comptime feat.proc_more) if (!process_exiting and pending != null) {
        const err = Flow.caught();
        if (ProcessExtra39.tryHandleUncaught(err)) {
            err.drop();
            if (comptime feat.async_rt) if (!process_exiting and pending == null) EventLoop.run();
        } else if (pending == null) pending = err else err.drop();
    };
    if (comptime feat.events) if (pending == null and !process_exit_emitted) ProcessEvents.emitExit(blk: {
        process_exit_emitted = true;
        break :blk if (process_exiting) process_exit_code else ProcessExtra.exit_code orelse 0;
    });
    if (comptime report_memory) runCleanup();
    const failed = !process_exiting and pending != null;
    if (failed) if (comptime feat.mc) (if (WorkerBuiltin.isMainThread()) Flow.report(Flow.caught()) else Flow.caught().drop()) else Flow.report(Flow.caught()) else if (pending != null) Flow.caught().drop();
    const exit_fail = failed or (!process_exiting and (if (comptime feat.test_rt) TestRuntime.hasFailure() else false));
    output.flush() catch {};
    if (comptime !report_memory) std.process.exit(if (process_exiting) process_exit_code else if (exit_fail) 1 else ProcessExtra.exit_code orelse 0);
    freeArgv();
    if (comptime needs_threaded_io) threaded_io.deinit();
    std.debug.print("JEX_MEMORY mode={s} allocated={d} freed={d} live_bytes={d} peak_bytes={d}\n", .{ if (use_arc) "arc" else "no-arc", allocated, freed, live_bytes, peak_bytes });
    if (Collection.created > 0) std.debug.print("JEX_COLLECTIONS created={d} destroyed={d} peak_live={d}\n", .{ Collection.created, Collection.destroyed, Collection.peak });
    if (allocated != freed or live_bytes != 0 or Collection.created != Collection.destroyed) std.process.exit(3);
    if (process_exiting) return if (process_exit_code != 0) std.process.exit(process_exit_code) else {};
    if (exit_fail) std.process.exit(1);
    if (ProcessExtra.exit_code) |code| if (code != 0) std.process.exit(code);
}
