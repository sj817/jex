// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const use_arc = _zls.use_arc;
const feat = _zls.feat;
const globals = _zls.globals;
const BigIntBuiltin = _zls.BigIntBuiltin;
const Callable = _zls.Callable;
const CallablePool = _zls.CallablePool;
const Collection = _zls.Collection;
const CycleGc = _zls.CycleGc;
const NumberBuiltin = _zls.NumberBuiltin;
const Ops = _zls.Ops;
const SlicePool = _zls.SlicePool;
const String = _zls.String;
const ValueNanbox = _zls.ValueNanbox;
const ValueOps = _zls.ValueOps;
const boolean = _zls.boolean;
const fail = _zls.fail;
const num = _zls.num;
const str = _zls.str;
// @jex-zls:end
pub const std = @import("std");

const _jex_sa_globals = struct {
    extern var jex_globals_ptr: ?*anyopaque;
    extern var jex_globals_len: usize;
    extern fn jex_init_lazy_global(idx: usize) callconv(.c) u64;
};

pub fn globalSlot(i: usize) *V {
    if (comptime @hasDecl(@import("root"), "jex_rt_standalone")) {
        if (_jex_sa_globals.jex_globals_len == 0) unreachable;
        const slots: [*]?V = @ptrCast(@alignCast(_jex_sa_globals.jex_globals_ptr.?));
        if (slots[i]) |*v| return v;
        const lazy_bits = _jex_sa_globals.jex_init_lazy_global(i);
        if (lazy_bits != V.BITS_UNDEF) {
            slots[i] = .{ .bits = lazy_bits };
            return &slots[i].?;
        }
        fail("module variable used before initialization");
    }
    if (globals.len == 0) unreachable;
    if (globals[i]) |*v| return v;
    if (comptime @hasDecl(@This(), "initLazyGlobal")) {
        if (@This().initLazyGlobal(i)) |v| {
            return v;
        }
    }
    fail("module variable used before initialization");
}

pub fn dropGlobals() void {
    if (comptime @hasDecl(@import("root"), "jex_rt_standalone")) {
        if (_jex_sa_globals.jex_globals_len == 0) return;
        const slots: [*]?V = @ptrCast(@alignCast(_jex_sa_globals.jex_globals_ptr.?));
        for (slots[0.._jex_sa_globals.jex_globals_len]) |slot| {
            if (slot) |v| v.drop();
        }
        return;
    }
    for (globals) |slot| if (slot) |v| v.drop();
}

pub const ascii_chars: [128]u8 = std.simd.iota(u8, 128);
const one_byte = &ValueNanbox.ONE_BYTE;
const two_ascii = &ValueNanbox.TWO_ASCII;

pub const StaticStr = ValueNanbox.StaticStr;
pub const SliceObj = ValueNanbox.SliceObj;
// pad doubles as CycleGc trial refcount
pub const CallableObj = struct { refs: u32 = 1, pad: u32 = 0, c: Callable };
pub var allocated: usize = 0;
pub var freed: usize = 0;
pub var live_bytes: usize = 0;
pub var peak_bytes: usize = 0;
pub const V = extern struct {
    bits: u64 = BITS_UNDEF,
    pub const TAG_SHIFT: u6 = 48;
    pub const PTR_MASK: u64 = 0x0000_FFFF_FFFF_FFFF;
    pub const TAG_NAN: u16 = 0x7FF8;
    pub const TAG_CONST: u16 = 0x7FFA;
    pub const TAG_SLICE_STR: u16 = 0x7FFB;
    pub const TAG_HEAP_STR: u16 = 0x7FFC;
    pub const TAG_COL: u16 = 0x7FFD;
    pub const TAG_CALL: u16 = 0x7FFE;
    pub const TAG_STATIC_STR: u16 = 0x7FFF;
    pub const TAG_EMPTY_STR: u16 = 0xFFF8;
    pub const TAG_CHAR1_STR: u16 = 0xFFF9;
    pub const TAG_CHAR2_STR: u16 = 0xFFFA;
    pub const BITS_UNDEF: u64 = (@as(u64, TAG_CONST) << TAG_SHIFT) | 0;
    pub const BITS_NIL: u64 = (@as(u64, TAG_CONST) << TAG_SHIFT) | 1;
    pub const BITS_FALSE: u64 = (@as(u64, TAG_CONST) << TAG_SHIFT) | 2;
    pub const BITS_TRUE: u64 = (@as(u64, TAG_CONST) << TAG_SHIFT) | 3;
    pub const undef: V = .{ .bits = BITS_UNDEF };
    pub const nil: V = .{ .bits = BITS_NIL };
    pub const empty_str: V = mk(TAG_EMPTY_STR, 0);
    pub inline fn mk(t: u16, p: u64) V {
        return .{ .bits = (@as(u64, t) << TAG_SHIFT) | p };
    }

    pub inline fn tag16(self: V) u16 {
        return @truncate(self.bits >> TAG_SHIFT);
    }

    pub inline fn ptrInt(self: V) usize {
        return @intCast(self.bits & PTR_MASK);
    }

    pub inline fn isNum(self: V) bool {
        const t = self.tag16();
        return t <= TAG_NAN or (t >= 0x8000 and t < TAG_EMPTY_STR);
    }

    pub inline fn isHeapStr(self: V) bool {
        return self.tag16() == TAG_HEAP_STR;
    }

    pub inline fn isSliceStr(self: V) bool {
        return self.tag16() == TAG_SLICE_STR;
    }

    pub inline fn isStr(self: V) bool {
        const t = self.tag16();
        return t == TAG_HEAP_STR or
            t == TAG_SLICE_STR or
            t == TAG_STATIC_STR or
            t >= TAG_EMPTY_STR;
    }

    pub inline fn isCol(self: V) bool {
        return self.tag16() == TAG_COL;
    }

    pub inline fn isCall(self: V) bool {
        return self.tag16() == TAG_CALL;
    }

    pub inline fn isBool(self: V) bool {
        return self.bits == BITS_FALSE or self.bits == BITS_TRUE;
    }

    pub inline fn isNil(self: V) bool {
        return self.bits == BITS_NIL;
    }

    pub inline fn isUndef(self: V) bool {
        return self.bits == BITS_UNDEF;
    }

    pub inline fn asNum(self: V) f64 {
        return @bitCast(self.bits);
    }

    pub inline fn asBool(self: V) bool {
        return self.bits == BITS_TRUE;
    }

    pub inline fn asCol(self: V) *Collection {
        return @ptrFromInt(self.ptrInt());
    }

    pub inline fn asCall(self: V) Callable {
        return @as(*const CallableObj, @ptrFromInt(self.ptrInt())).c;
    }

    pub inline fn strBytes(self: V) []const u8 {
        return self.asStr().bytes;
    }

    pub inline fn asStr(self: V) String {
        return switch (self.tag16()) {
            TAG_EMPTY_STR => .{ .bytes = "", .ascii_lit = true },
            TAG_CHAR1_STR => .{
                .bytes = one_byte[@as(usize, @intCast(self.bits & 0xFF))..][0..1],
                .ascii_lit = (self.bits & 0xFF) < 0x80,
            },
            TAG_CHAR2_STR => .{
                .bytes = two_ascii[@as(usize, @intCast(self.bits & 0x3FFF)) * 2 ..][0..2],
                .ascii_lit = true,
            },
            TAG_STATIC_STR => blk: {
                const ss: *const StaticStr = @ptrFromInt(self.ptrInt());
                const ab: usize = @as(usize, 1) << (@bitSizeOf(usize) - 1);
                break :blk .{ .bytes = ss.ptr[0..(ss.len & ~ab)], .ascii_lit = (ss.len & ab) != 0 };
            },
            TAG_SLICE_STR => blk: {
                const o: *const SliceObj = @ptrFromInt(self.ptrInt());
                break :blk .{ .bytes = o.ptr[0..o.len], .owner = o.owner };
            },
            TAG_HEAP_STR => blk: {
                const ow = self.ptrInt();
                break :blk .{ .bytes = String.ownerBase(ow)[0..String.ownerLen(ow)], .owner = ow };
            },
            else => unreachable,
        };
    }
    pub const View = union(enum) {
        undef,
        nil,
        num: f64,
        boolean: bool,
        str: String,
        collection: *Collection,
        callable: Callable,
    };
    pub inline fn view(self: V) View {
        if (self.isNum()) {
            return .{ .num = self.asNum() };
        }
        return switch (self.tag16()) {
            TAG_CONST => blk: {
                if (self.bits == BITS_NIL) break :blk .nil;
                if (self.bits == BITS_FALSE) break :blk .{ .boolean = false };
                if (self.bits == BITS_TRUE) break :blk .{ .boolean = true };
                break :blk .undef;
            },
            TAG_COL => .{ .collection = self.asCol() },
            TAG_CALL => .{ .callable = self.asCall() },
            else => .{ .str = self.asStr() },
        };
    }

    pub inline fn makeCol(p: *Collection) V {
        return mk(TAG_COL, @intFromPtr(p));
    }

    pub inline fn makeCall(c: Callable) V {
        return mk(TAG_CALL, @intFromPtr(CallablePool.alloc(.{ .c = c })));
    }

    pub inline fn makeNum(n: f64) V {
        if (std.math.isNan(n)) {
            return mk(TAG_NAN, 0);
        }
        return .{ .bits = @bitCast(n) };
    }

    pub inline fn makeBool(b: bool) V {
        return .{ .bits = if (b) BITS_TRUE else BITS_FALSE };
    }

    pub inline fn makeStr(s: String) V {
        if (String.immShort(s.bytes)) |v| return v;
        if (s.owner == 0) return String.copy(s.bytes);
        if (s.bytes.ptr == String.ownerBase(s.owner) and s.bytes.len == String.ownerLen(s.owner)) {
            return mk(TAG_HEAP_STR, s.owner);
        }
        const slice = SlicePool.alloc(.{
            .ptr = s.bytes.ptr,
            .len = s.bytes.len,
            .owner = s.owner,
        });
        return mk(TAG_SLICE_STR, @intFromPtr(slice));
    }

    fn storage(v: V) ?*Collection {
        if (v.isCol()) {
            return v.asCol();
        }
        if (v.isCall()) {
            return v.asCall().env;
        }
        return null;
    }

    fn readNoArc(v: V) V {
        if (v.isCol()) return v.asCol().read();
        if (v.isCall()) {
            const c = v.asCall();
            const env_copy = if (c.env) |e| e.read().asCol() else null;
            return makeCall(.{
                .code = c.code,
                .env = env_copy,
                .named = c.named,
                .arity = c.arity,
                .fn_kind = c.fn_kind,
            });
        }
        if (v.isHeapStr() or v.isSliceStr()) {
            return String.copy(v.asStr().bytes);
        }
        return v;
    }

    fn dropNoArc(v: V) void {
        if (v.isCol()) return v.asCol().dropZero();
        if (v.isCall()) {
            const o: *CallableObj = @ptrFromInt(v.ptrInt());
            if (o.c.env) |e| e.dropZero();
            CallablePool.recycle(o);
            return;
        }
        if (v.isHeapStr()) return String.dropOwnerZero(v.ptrInt());
        if (v.isSliceStr()) {
            const o: *SliceObj = @ptrFromInt(v.ptrInt());
            if (o.owner != 0) String.dropOwnerZero(o.owner);
            SlicePool.recycle(o);
        }
    }

    fn read(v: V) V {
        if (comptime !use_arc) return @call(.never_inline, readNoArc, .{v});
        switch (v.tag16()) {
            TAG_HEAP_STR => @as(*u32, @ptrFromInt(v.ptrInt() & ~@as(usize, 1))).* += 1,
            TAG_SLICE_STR => @as(*SliceObj, @ptrFromInt(v.ptrInt())).refs += 1,
            TAG_COL => v.asCol().refs += 1,
            TAG_CALL => @as(*CallableObj, @ptrFromInt(v.ptrInt())).refs += 1,
            else => {},
        }
        return v;
    }

    fn drop(v: V) void {
        if (comptime !use_arc) return @call(.never_inline, dropNoArc, .{v});
        switch (v.tag16()) {
            TAG_HEAP_STR => String.decOwner(v.ptrInt()),
            TAG_SLICE_STR => {
                const o: *SliceObj = @ptrFromInt(v.ptrInt());
                o.refs -= 1;
                if (o.refs == 0) {
                    if (o.owner != 0) String.decOwner(o.owner);
                    SlicePool.recycle(o);
                }
            },
            TAG_COL => v.asCol().drop(),
            TAG_CALL => {
                const o: *CallableObj = @ptrFromInt(v.ptrInt());
                o.refs -= 1;
                if (o.refs == 0) {
                    if (o.c.env) |e| e.drop();
                    CallablePool.recycle(o);
                } else if (o.c.env) |e| {
                    const needs_root = (e.inline_bucket & CycleGc.PURPLE_BIT) == 0 and
                        !CycleGc.isAcyclic(e);
                    if (needs_root) {
                        @branchHint(.cold);
                        CycleGc.possibleRoot(e);
                    }
                }
            },
            else => {},
        }
    }

    fn stepCell(cell: V, inc: bool, prefix: bool) V {
        defer cell.drop();
        return step(&cell.asCol().items[0], inc, prefix);
    }

    fn step(slot: *V, inc: bool, prefix: bool) V {
        if (comptime feat.bigint) {
            if (slot.isCol() and slot.asCol().kind == .bigint) {
                const old, const next = .{ slot.read(), BigIntBuiltin.stepOne(slot.asCol(), inc) };
                slot.replace(next.read());
                (if (prefix) old else next).drop();
                if (prefix) {
                    return next;
                }
                return old;
            }
        }

        const old = slot.numeric();
        const next = num(if (inc) old + 1 else old - 1);
        slot.replace(next);
        if (prefix) {
            return next;
        }
        return num(old);
    }

    fn replace(slot: *V, next: V) void {
        const old = slot.*;
        slot.* = next;
        old.drop();
    }

    pub fn truth(v: V) bool {
        const t = v.tag16();
        if (t >= TAG_SLICE_STR and t <= TAG_CALL) return @call(.never_inline, truthHeap, .{v});
        if (v.isNum()) return v.asNum() != 0 and !std.math.isNan(v.asNum());
        return t != TAG_EMPTY_STR and (t != TAG_CONST or v.bits == BITS_TRUE);
    }

    fn truthHeap(v: V) bool {
        defer v.drop();
        if (comptime feat.bigint) {
            if (v.isCol() and v.asCol().kind == .bigint) {
                return !v.asCol().data.bigint.?.isZero();
            }
        }
        return true;
    }

    pub inline fn fastAsciiLen(self: V) ?u32 {
        return switch (self.tag16()) {
            TAG_EMPTY_STR => 0,
            TAG_CHAR1_STR => if ((self.bits & 0xFF) < 0x80) 1 else null,
            TAG_CHAR2_STR => 2,
            TAG_STATIC_STR => blk: {
                const sl = @as(*const StaticStr, @ptrFromInt(self.ptrInt())).len;
                const ab: usize = @as(usize, 1) << (@bitSizeOf(usize) - 1);
                break :blk if ((sl & ab) != 0) @intCast(sl & ~ab) else null;
            },
            TAG_HEAP_STR => blk: {
                const ow = self.ptrInt();
                const raw = if ((ow & 1) != 0)
                    String.hdrPtr(ow).alloc_len
                else
                    String.extPtr(ow).alloc_len;
                if ((raw >> String.len_shift) != 1) {
                    break :blk null;
                }
                const mask = if ((ow & 1) != 0)
                    String.len_mask
                else
                    String.full_mask;
                break :blk @intCast(raw & mask);
            },
            else => null,
        };
    }

    fn truthy(v: V) bool {
        if (v.isNum()) return v.asNum() != 0 and !std.math.isNan(v.asNum());
        return switch (v.tag16()) {
            TAG_CONST => v.bits == BITS_TRUE,
            TAG_EMPTY_STR => false,
            TAG_COL => blk: {
                if (comptime feat.bigint) {
                    if (v.asCol().kind == .bigint) {
                        break :blk !v.asCol().data.bigint.?.isZero();
                    }
                }
                break :blk true;
            },
            else => true,
        };
    }

    fn number(v: V) f64 {
        defer v.drop();
        return v.numeric();
    }

    fn numeric(v: V) f64 {
        if (v.isNum()) return v.asNum();
        return switch (v.view()) {
            .num => |x| x,
            .boolean => |b| if (b) 1 else 0,
            .nil => 0,
            .undef => std.math.nan(f64),
            .str => NumberBuiltin.toNumber(v),
            .collection => |c| blk: {
                if (c.kind == .date) {
                    break :blk c.data.time_ms;
                }
                break :blk Ops.colToNumber(v);
            },
            .callable => fail("function coercion"),
        };
    }

    pub const equal = ValueOps.equal;
    pub const same = ValueOps.same;
    pub const sameValueZero = ValueOps.sameValueZero;
    pub const sameValue = ValueOps.sameValue;
    pub const text = ValueOps.text;
};

pub var pending: ?V = null;
pub var process_exiting: bool = false;
pub var process_exit_code: u8 = 0;
pub var process_exit_emitted: bool = false;

pub var allocator: std.mem.Allocator = undefined;
pub var global_io: std.Io = undefined;
pub var output: *std.Io.Writer = undefined;

comptime {
    const bad_layout = @sizeOf(Callable) != 24 or
        @sizeOf(V) != 8 or
        @sizeOf(SliceObj) != 32 or
        @sizeOf(CallableObj) != 32 or
        @offsetOf(String.Header, "refs") != 0 or
        @sizeOf(String.Header) != 16 or
        @offsetOf(String.ExtHeader, "refs") != 0 or
        @sizeOf(String.ExtHeader) != 32;
    if (bad_layout) {
        @compileError("runtime layout mismatch");
    }
}
