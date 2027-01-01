// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const use_arc = _zls.use_arc;
const feat = _zls.feat;
const globals = _zls.globals;
const BigIntBuiltin = _zls.BigIntBuiltin;
const Builtins = _zls.Builtins;
const CallablePool = _zls.CallablePool;
const Collection = _zls.Collection;
const CycleGc = _zls.CycleGc;
const NumberBuiltin = _zls.NumberBuiltin;
const Ops = _zls.Ops;
const ProxyOps = _zls.ProxyOps;
const SlicePool = _zls.SlicePool;
const String = _zls.String;
const ValueNanbox = _zls.ValueNanbox;
const boolean = _zls.boolean;
const fail = _zls.fail;
const num = _zls.num;
const str = _zls.str;
// @jex-zls:end
pub const std = @import("std");

pub fn globalSlot(i: usize) *V {
    if (globals.len == 0) unreachable;
    if (globals[i]) |*v| return v;
    if (comptime @hasDecl(@This(), "initLazyGlobal")) if (@This().initLazyGlobal(i)) |v| return v;
    fail("module variable used before initialization");
}

pub fn dropGlobals() void {
    for (globals) |slot| if (slot) |v| v.drop();
}

pub const ascii_chars: [128]u8 = std.simd.iota(u8, 128);
const one_byte = &ValueNanbox.ONE_BYTE;
const two_ascii = &ValueNanbox.TWO_ASCII;

pub const StaticStr = ValueNanbox.StaticStr;
pub const SliceObj = ValueNanbox.SliceObj;
pub const CallableObj = struct { refs: u32 = 1, pad: u32 = 0, c: Callable }; // pad doubles as CycleGc trial refcount
pub var allocated: usize = 0;
pub var freed: usize = 0;
pub var live_bytes: usize = 0;
pub var peak_bytes: usize = 0;
pub const Frame = struct {
    receiver: V = V.undef,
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
        const env = if (named == 0) Collection.make(true, values).asCol() else null;
        return V.makeCall(.{ .code = code, .arity = @intCast(@min(arity, 65535)), .named = @intCast(named), .env = env, .fn_kind = kind });
    }
    fn call(self: Callable, args: []const V) V {
        return self.code(.{ .args = args, .env = if (self.env) |e| e.items else &.{}, .self_env = self.env });
    }
    fn callWithReceiver(self: Callable, receiver: V, args: []const V) V {
        return self.code(.{ .receiver = receiver, .args = args, .env = if (self.env) |e| e.items else &.{}, .self_env = self.env });
    }
    fn invoke(value: V, args: []const V) V {
        defer value.drop();
        if (comptime feat.proxy)
            if (ProxyOps.isProxy(value)) return ProxyOps.trapApply(value, V.undef, args);
        if (!value.isCall()) fail("expected callable value");
        return value.asCall().call(args);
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
        return t == TAG_HEAP_STR or t == TAG_SLICE_STR or t == TAG_STATIC_STR or t >= TAG_EMPTY_STR;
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
            TAG_CHAR1_STR => .{ .bytes = one_byte[@as(usize, @intCast(self.bits & 0xFF))..][0..1], .ascii_lit = (self.bits & 0xFF) < 0x80 },
            TAG_CHAR2_STR => .{ .bytes = two_ascii[@as(usize, @intCast(self.bits & 0x3FFF)) * 2 ..][0..2], .ascii_lit = true },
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
    pub const View = union(enum) { undef, nil, num: f64, boolean: bool, str: String, collection: *Collection, callable: Callable };
    pub inline fn view(self: V) View {
        return if (self.isNum()) .{ .num = self.asNum() } else switch (self.tag16()) {
            TAG_CONST => if (self.bits == BITS_NIL) .nil else if (self.bits == BITS_FALSE) .{ .boolean = false } else if (self.bits == BITS_TRUE) .{ .boolean = true } else .undef,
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
        return if (std.math.isNan(n)) mk(TAG_NAN, 0) else .{ .bits = @bitCast(n) };
    }
    pub inline fn makeBool(b: bool) V {
        return .{ .bits = if (b) BITS_TRUE else BITS_FALSE };
    }
    pub inline fn makeStr(s: String) V {
        if (String.immShort(s.bytes)) |v| return v;
        if (s.owner == 0) return String.copy(s.bytes);
        if (s.bytes.ptr == String.ownerBase(s.owner) and s.bytes.len == String.ownerLen(s.owner)) return mk(TAG_HEAP_STR, s.owner);
        return mk(TAG_SLICE_STR, @intFromPtr(SlicePool.alloc(.{ .ptr = s.bytes.ptr, .len = s.bytes.len, .owner = s.owner })));
    }
    fn storage(v: V) ?*Collection {
        return if (v.isCol()) v.asCol() else if (v.isCall()) v.asCall().env else null;
    }
    fn readNoArc(v: V) V {
        if (v.isCol()) return v.asCol().read();
        if (v.isCall()) return makeCall(.{ .code = v.asCall().code, .env = if (v.asCall().env) |e| e.read().asCol() else null, .named = v.asCall().named, .arity = v.asCall().arity, .fn_kind = v.asCall().fn_kind });
        return if (v.isHeapStr() or v.isSliceStr()) String.copy(v.asStr().bytes) else v;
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
                    if (!CycleGc.collecting and (e.inline_bucket & CycleGc.PURPLE_BIT) == 0 and !CycleGc.isAcyclic(e)) {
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
        if (comptime feat.bigint)
            if (slot.isCol() and slot.asCol().kind == .bigint) {
                const old, const next = .{ slot.read(), BigIntBuiltin.stepOne(slot.asCol(), inc) };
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

    pub fn truth(v: V) bool {
        const t = v.tag16();
        if (t >= TAG_SLICE_STR and t <= TAG_CALL) return @call(.never_inline, truthHeap, .{v});
        if (v.isNum()) return v.asNum() != 0 and !std.math.isNan(v.asNum());
        return t != TAG_EMPTY_STR and (t != TAG_CONST or v.bits == BITS_TRUE);
    }

    fn truthHeap(v: V) bool {
        defer v.drop();
        return if (comptime feat.bigint) (!v.isCol() or v.asCol().kind != .bigint or !v.asCol().data.bigint.?.isZero()) else true;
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
                const raw = if ((ow & 1) != 0) String.hdrPtr(ow).alloc_len else String.extPtr(ow).alloc_len;
                break :blk if ((raw >> String.len_shift) == 1) @intCast(raw & (if ((ow & 1) != 0) String.len_mask else String.full_mask)) else null;
            },
            else => null,
        };
    }

    fn truthy(v: V) bool {
        if (v.isNum()) return v.asNum() != 0 and !std.math.isNan(v.asNum());
        return switch (v.tag16()) {
            TAG_CONST => v.bits == BITS_TRUE,
            TAG_EMPTY_STR => false,
            TAG_COL => if (comptime feat.bigint) (if (v.asCol().kind == .bigint) !v.asCol().data.bigint.?.isZero() else true) else true,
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
            .collection => |c| if (c.kind == .date) c.data.time_ms else Ops.colToNumber(v),
            .callable => fail("function coercion"),
        };
    }

    fn equal(a: V, b: V) bool {
        defer a.drop();
        defer b.drop();
        return same(a, b);
    }

    fn same(a: V, b: V) bool {
        if (a.bits == b.bits) return if (a.isNum()) !std.math.isNan(a.asNum()) else true;
        if (a.isNum() and b.isNum()) return a.asNum() == b.asNum();
        if (a.isStr() and b.isStr()) return !(a.tag16() >= TAG_EMPTY_STR and b.tag16() >= TAG_EMPTY_STR) and String.eql(a.asStr().bytes, b.asStr().bytes);
        if (a.tag16() != b.tag16()) return false;
        if (a.isCol()) {
            const ca, const cb = .{ a.asCol(), b.asCol() };
            if (comptime feat.bigint)
                if (ca.kind == .bigint) return cb.kind == .bigint and ca.data.bigint.?.eql(cb.data.bigint.?);
            if (comptime feat.symbol)
                if (ca.kind == .symbol) return cb.kind == .symbol and ca.data.symbol.?.id == cb.data.symbol.?.id;
            return ca.id == cb.id;
        }

        if (a.isCall()) {
            const ca, const cb = .{ a.asCall(), b.asCall() };
            return if (ca.env) |env| cb.env != null and ca.code == cb.code and env.id == cb.env.?.id else ca.named == cb.named;
        }

        return false;
    }

    fn sameValueZero(a: V, b: V) bool {
        return (a.isNum() and b.isNum() and std.math.isNan(a.asNum()) and std.math.isNan(b.asNum())) or same(a, b);
    }

    fn sameValue(a: V, b: V) bool {
        return if (a.isNum() and b.isNum()) (std.math.isNan(a.asNum()) and std.math.isNan(b.asNum())) or (if (a.asNum() == 0 and b.asNum() == 0) std.math.signbit(a.asNum()) == std.math.signbit(b.asNum()) else a.asNum() == b.asNum()) else same(a, b);
    }

    fn text(v: V, buf: *[64]u8) []const u8 {
        if (v.isNum()) {
            const n = v.asNum();
            if (std.math.isNan(n) or std.math.isInf(n) or n == 0) return if (std.math.isNan(n)) "NaN" else if (std.math.isInf(n)) (if (n < 0) "-Infinity" else "Infinity") else if (std.math.signbit(n)) "-0" else "0";
            if (@abs(n) >= 1e21 or @abs(n) < 1e-6) {
                const s = std.fmt.bufPrint(buf, "{e}", .{n}) catch unreachable;
                const i = std.mem.indexOfScalar(u8, s, 'e') orelse return s;
                if (s[i + 1] == '-' or s[i + 1] == '+') return s;
                std.mem.copyBackwards(u8, buf[i + 2 .. s.len + 1], s[i + 1 ..]);
                buf[i + 1] = '+';
                return buf[0 .. s.len + 1];
            }

            return std.fmt.bufPrint(buf, "{d}", .{n}) catch unreachable;
        }

        return switch (v.tag16()) {
            TAG_CONST => if (v.bits == BITS_UNDEF) "undefined" else if (v.bits == BITS_NIL) "null" else if (v.bits == BITS_TRUE) "true" else "false",
            TAG_COL => "[object Object]",
            TAG_CALL => "function () { [native code] }",
            else => v.asStr().bytes,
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
    value: V = V.undef,
    saved: ?V = null,
    fn abrupt(self: *const Flow) bool {
        return process_exiting or pending != null or self.kind != .normal;
    }

    fn pause(self: *Flow) Flow {
        var p = self.*;
        p.saved, pending, self.* = .{ pending, null, .{} };
        return p;
    }

    fn restore(self: *Flow, p: Flow) void {
        if (self.abrupt()) {
            p.value.drop();
            if (p.saved) |v| v.drop();
        } else self.*, pending, self.saved = .{ p, p.saved, null };
    }

    fn caught() V {
        defer pending = null;
        return pending.?;
    }

    fn checked(value: V) ?V {
        if (!process_exiting and pending == null) return value;
        return if (Flow.ignore(value).isUndef()) null else null;
    }

    fn ignore(value: V) V {
        value.drop();
        return V.undef;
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

pub var allocator: std.mem.Allocator = undefined;
pub var global_io: std.Io = undefined;
pub var output: *std.Io.Writer = undefined;

comptime {
    if (@sizeOf(Callable) != 24 or @sizeOf(V) != 8 or @sizeOf(SliceObj) != 32 or @sizeOf(CallableObj) != 32 or @offsetOf(String.Header, "refs") != 0 or @sizeOf(String.Header) != 16 or @offsetOf(String.ExtHeader, "refs") != 0 or @sizeOf(String.ExtHeader) != 32) @compileError("runtime layout mismatch");
}
