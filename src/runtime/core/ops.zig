// Unified arithmetic, bitwise and relational operators with comptime-pruned BigInt dispatch.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const feat = _zls.feat;
const BigIntBuiltin = _zls.BigIntBuiltin;
const ConsoleExtra = _zls.ConsoleExtra;
const Flow = _zls.Flow;
const LangOps = _zls.LangOps;
const NumberBuiltin = _zls.NumberBuiltin;
const OpsPred = _zls.OpsPred;
const String = _zls.String;
const SymbolRuntime = _zls.SymbolRuntime;
const V = _zls.V;
const boolean = _zls.boolean;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var output: *std.Io.Writer = undefined;
var pending: ?V = null;
// @jex-zls:end
pub const Ops = struct {
    pub const isError = OpsPred.isError;
    pub const isDomException = OpsPred.isDomException;
    pub const isEventTarget = OpsPred.isEventTarget;
    pub const isKind = OpsPred.isKind;
    pub const isEvent = OpsPred.isEvent;
    pub const isTagged = OpsPred.isTagged;
    pub const isBufferInstance = OpsPred.isBufferInstance;
    pub const isTextCodec = OpsPred.isTextCodec;
    pub const isBlob = OpsPred.isBlob;
    pub const isTypedArray = OpsPred.isTypedArray;
    pub const isStream = OpsPred.isStream;
    pub const isWebStream = OpsPred.isWebStream;
    pub const isCryptoKey = OpsPred.isCryptoKey;
    pub const isObjectInstance = OpsPred.isObjectInstance;

    fn tryAppendInPlace(a: V, b: V) ?V {
        var lhs = a;
        if (!String.tryAppend(&lhs, b.asStr().bytes)) {
            return null;
        }
        b.drop();
        return lhs;
    }

    inline fn isBig(v: V) bool {
        return (comptime feat.bigint) and v.isCol() and v.asCol().kind == .bigint;
    }

    pub fn truth(v: V) bool {
        const t = v.tag16();
        if (t >= V.TAG_SLICE_STR and t <= V.TAG_CALL) {
            return @call(.never_inline, truthRefSlow, .{v});
        }
        if (v.isNum()) {
            return v.asNum() != 0 and !std.math.isNan(v.asNum());
        }
        if (t == V.TAG_CONST) {
            return v.bits == V.BITS_TRUE;
        }
        return t != V.TAG_EMPTY_STR;
    }

    noinline fn truthRefSlow(v: V) bool {
        defer v.drop();
        if (v.isStr()) {
            return v.asStr().bytes.len > 0;
        }
        return v.truthy();
    }

    inline fn sub(a: V, b: V) V {
        @setEvalBranchQuota(100_000);
        if (a.isNum() and b.isNum()) {
            return num(a.asNum() - b.asNum());
        }
        if ((comptime feat.bigint) and (isBig(a) or isBig(b))) {
            return BigIntBuiltin.sub(a, b);
        }
        return num(a.number() - b.number());
    }

    inline fn mul(a: V, b: V) V {
        @setEvalBranchQuota(100_000);
        if (a.isNum() and b.isNum()) {
            return num(a.asNum() * b.asNum());
        }
        if ((comptime feat.bigint) and (isBig(a) or isBig(b))) {
            return BigIntBuiltin.mul(a, b);
        }
        return num(a.number() * b.number());
    }

    inline fn div(a: V, b: V) V {
        @setEvalBranchQuota(100_000);
        if (a.isNum() and b.isNum()) {
            return num(a.asNum() / b.asNum());
        }
        if ((comptime feat.bigint) and (isBig(a) or isBig(b))) {
            return BigIntBuiltin.div(a, b);
        }
        return num(a.number() / b.number());
    }

    inline fn rem(a: V, b: V) V {
        @setEvalBranchQuota(100_000);
        if (a.isNum() and b.isNum()) {
            return num(@rem(a.asNum(), b.asNum()));
        }
        if ((comptime feat.bigint) and (isBig(a) or isBig(b))) {
            return BigIntBuiltin.rem(a, b);
        }
        return num(@rem(a.number(), b.number()));
    }

    fn pow(a: V, b: V) V {
        if ((comptime feat.bigint) and (isBig(a) or isBig(b))) {
            return BigIntBuiltin.pow(a, b);
        }
        return powOp(a.number(), b.number());
    }

    pub inline fn addInPlace(acc: *V, rhs: V) void {
        if (acc.isNum() and rhs.isNum()) {
            acc.* = V.makeNum(acc.asNum() + rhs.asNum());
            return;
        }

        const old = acc.*;
        acc.* = .undef;
        if (old.isStr() and rhs.isNum()) {
            var nbuf: [64]u8 = undefined;
            const nb = NumberBuiltin.fastNumText(rhs.asNum(), &nbuf);
            var lhs = old;
            if (String.tryAppend(&lhs, nb)) {
                acc.* = lhs;
                return;
            }
        }

        acc.* = plus(old, rhs);
    }

    inline fn band(a: V, b: V) V {
        if (a.isNum() and b.isNum()) return num(@floatFromInt(toInt32(a.asNum()) & toInt32(b.asNum())));
        if ((comptime feat.bigint) and (isBig(a) or isBig(b))) return BigIntBuiltin.bitAnd(a, b);
        return num(@floatFromInt(toInt32(a.number()) & toInt32(b.number())));
    }

    inline fn bor(a: V, b: V) V {
        if (a.isNum() and b.isNum()) return num(@floatFromInt(toInt32(a.asNum()) | toInt32(b.asNum())));
        if ((comptime feat.bigint) and (isBig(a) or isBig(b))) return BigIntBuiltin.bitOr(a, b);
        return num(@floatFromInt(toInt32(a.number()) | toInt32(b.number())));
    }

    inline fn bxor(a: V, b: V) V {
        if (a.isNum() and b.isNum()) return num(@floatFromInt(toInt32(a.asNum()) ^ toInt32(b.asNum())));
        if ((comptime feat.bigint) and (isBig(a) or isBig(b))) return BigIntBuiltin.bitXor(a, b);
        return num(@floatFromInt(toInt32(a.number()) ^ toInt32(b.number())));
    }

    inline fn shl(a: V, b: V) V {
        if (a.isNum() and b.isNum()) return bitShift(0, a.asNum(), b.asNum());
        if ((comptime feat.bigint) and (isBig(a) or isBig(b))) return BigIntBuiltin.bitShl(a, b);
        return bitShift(0, a.number(), b.number());
    }

    inline fn shr(a: V, b: V) V {
        if (a.isNum() and b.isNum()) return bitShift(1, a.asNum(), b.asNum());
        if ((comptime feat.bigint) and (isBig(a) or isBig(b))) return BigIntBuiltin.bitShr(a, b);
        return bitShift(1, a.number(), b.number());
    }

    inline fn ushr(a: V, b: V) V {
        if (a.isNum() and b.isNum()) return bitShift(2, a.asNum(), b.asNum());
        if ((comptime feat.bigint) and (isBig(a) or isBig(b))) return BigIntBuiltin.bitUshr(a, b);
        return bitShift(2, a.number(), b.number());
    }

    inline fn neg(a: V) V {
        if (a.isNum()) {
            return num(-a.asNum());
        }
        if ((comptime feat.bigint) and isBig(a)) {
            return BigIntBuiltin.neg(a);
        }
        return num(-a.number());
    }

    inline fn pos(a: V) V {
        if (a.isNum()) {
            return a;
        }
        if ((comptime feat.bigint) and isBig(a)) {
            return BigIntBuiltin.pos(a);
        }
        return num(a.number());
    }

    inline fn bnot(a: V) V {
        if (a.isNum()) return num(@floatFromInt(~toInt32(a.asNum())));
        if ((comptime feat.bigint) and isBig(a)) return BigIntBuiltin.bitNot(a);
        return num(@floatFromInt(~toInt32(a.number())));
    }

    fn lt(a: V, b: V) V {
        if (a.isNum() and b.isNum()) {
            return boolean(a.asNum() < b.asNum());
        }
        if ((comptime feat.bigint) and (isBig(a) or isBig(b))) {
            return BigIntBuiltin.compare(a, b, .lt);
        }
        return boolean(a.number() < b.number());
    }

    fn le(a: V, b: V) V {
        if (a.isNum() and b.isNum()) {
            return boolean(a.asNum() <= b.asNum());
        }
        if ((comptime feat.bigint) and (isBig(a) or isBig(b))) {
            return BigIntBuiltin.compare(a, b, .le);
        }
        return boolean(a.number() <= b.number());
    }

    fn gt(a: V, b: V) V {
        if (a.isNum() and b.isNum()) {
            return boolean(a.asNum() > b.asNum());
        }
        if ((comptime feat.bigint) and (isBig(a) or isBig(b))) {
            return BigIntBuiltin.compare(a, b, .gt);
        }
        return boolean(a.number() > b.number());
    }

    fn ge(a: V, b: V) V {
        if (a.isNum() and b.isNum()) {
            return boolean(a.asNum() >= b.asNum());
        }
        if ((comptime feat.bigint) and (isBig(a) or isBig(b))) {
            return BigIntBuiltin.compare(a, b, .ge);
        }
        return boolean(a.number() >= b.number());
    }

    pub const typeNameBorrowed = OpsPred.typeNameBorrowed;
    pub const typeName = OpsPred.typeName;
    pub const makeNamedError = OpsPred.makeNamedError;
    pub const makeError = OpsPred.makeError;
    pub const throwError = OpsPred.throwError;
    pub const report = OpsPred.report;

    pub fn colToStringAlloc(v: V, depth: usize) ?[]u8 {
        if (depth > 16 or !v.isCol()) {
            return null;
        }
        const c = v.asCol();
        if (c.is_error) {
            const name_s: []const u8 = if (c.lookup("name")) |sl| blk: {
                break :blk if (sl.isStr()) sl.asStr().bytes else "";
            } else LangOps.builtinErrorName(c) orelse "Error";
            const msg_v: V = if (c.lookup("message")) |sl| sl.* else V.undef;
            var mbuf: [64]u8 = undefined;
            const msg_s: []const u8 = if (msg_v.isUndef())
                ""
            else
                msg_v.text(&mbuf);
            if (name_s.len == 0) {
                return allocator.dupe(u8, msg_s) catch null;
            }
            if (msg_s.len == 0) {
                return allocator.dupe(u8, name_s) catch null;
            }
            return std.fmt.allocPrint(allocator, "{s}: {s}", .{ name_s, msg_s }) catch null;
        }
        if (comptime feat.regex) {
            if (c.kind == .regexp) {
                if (c.data.regex) |re| {
                    return std.fmt.allocPrint(allocator, "/{s}/{s}", .{ re.source, re.flags_str }) catch null;
                }
                return null;
            }
        }
        if (c.kind == .array) {
            var out: std.ArrayList(u8) = .empty;
            defer out.deinit(allocator);
            for (c.items, 0..) |sl, i| {
                if (i > 0) {
                    out.append(allocator, ',') catch return null;
                }
                const el = sl.read();
                defer el.drop();
                if (el.isNil() or el.isUndef()) {
                    continue;
                }
                if (el.isCol()) {
                    if (colToStringAlloc(el, depth + 1)) |nested| {
                        defer allocator.free(nested);
                        out.appendSlice(allocator, nested) catch return null;
                    } else {
                        out.appendSlice(allocator, "[object Object]") catch return null;
                    }
                } else {
                    var tbuf: [64]u8 = undefined;
                    out.appendSlice(allocator, el.text(&tbuf)) catch return null;
                }
            }
            return out.toOwnedSlice(allocator) catch null;
        }
        return null;
    }

    pub fn colToNumber(v: V) f64 {
        return colToNumberDepth(v, 0);
    }

    fn colToNumberDepth(v: V, depth: usize) f64 {
        if (depth > 16 or !v.isCol()) {
            return std.math.nan(f64);
        }
        const c = v.asCol();
        if (c.kind == .date) {
            return c.data.time_ms;
        }
        if (c.kind == .array) {
            if (c.items.len == 0) {
                return 0;
            }
            if (c.items.len == 1) {
                const el = c.items[0].read();
                defer el.drop();
                if (el.isNil() or el.isUndef()) {
                    return 0;
                }
                if (el.isCol()) {
                    return colToNumberDepth(el, depth + 1);
                }
                return el.numeric();
            }
            return std.math.nan(f64);
        }
        if (c.kind == .object) {
            if (comptime feat.symbol) {
                if (c.lookupSymbol(SymbolRuntime.TO_PRIMITIVE_ID)) |tp| {
                    if (tp.*.isCall()) {
                        const pv = tp.asCall().callWithReceiver(v, &.{str("number")});
                        defer pv.drop();
                        if (pending != null) {
                            return std.math.nan(f64);
                        }
                        if (!pv.isCol() and !pv.isCall()) {
                            return NumberBuiltin.toNumber(pv);
                        }
                        _ = Flow.throwError("TypeError", "Cannot convert object to primitive value");
                        return std.math.nan(f64);
                    }
                }
            }
            if (comptime feat.async_rt) {
                if (c.lookup("\x00timer_id")) |id_sl| {
                    if (id_sl.*.isNum()) {
                        return id_sl.asNum();
                    }
                    return std.math.nan(f64);
                }
            }
        }
        return std.math.nan(f64);
    }
};

pub fn toInt32(x: f64) i32 {
    return @bitCast(NumberBuiltin.toUint32(x));
}

fn bitShift(comptime op: u2, a: f64, b: f64) V {
    const sh: u5 = @truncate(NumberBuiltin.toUint32(b));
    return num(@floatFromInt(switch (op) {
        0 => toInt32(a) << sh,
        1 => toInt32(a) >> sh,
        else => NumberBuiltin.toUint32(a) >> sh,
    }));
}

pub fn powOp(x: f64, y: f64) V {
    if (std.math.isNan(y) or (@abs(x) == 1 and std.math.isInf(y))) {
        return num(std.math.nan(f64));
    }
    return num(std.math.pow(f64, x, y));
}

fn plusSlow(a: V, b: V) V {
    @branchHint(.cold);
    if (!a.isStr() and !b.isStr()) {
        if (comptime feat.bigint) {
            if (Ops.isBig(a) or Ops.isBig(b)) {
                return BigIntBuiltin.add(a, b);
            }
        }
        return num(a.number() + b.number());
    }
    defer b.drop();
    if (comptime feat.symbol) {
        const a_sym = a.isCol() and a.asCol().kind == .symbol;
        const b_sym = b.isCol() and b.asCol().kind == .symbol;
        if (a_sym or b_sym) {
            a.drop();
            return Flow.throwError("TypeError", "Cannot convert a Symbol value to a string");
        }
    }
    var x: [64]u8 = undefined;
    var y: [64]u8 = undefined;
    var owned_a: ?[]u8 = null;
    var owned_b: ?[]u8 = null;
    defer if (owned_a) |oa| allocator.free(oa);
    defer if (owned_b) |ob| allocator.free(ob);
    const sa: []const u8 = if (Ops.isBig(a)) blk: {
        owned_a = if (comptime feat.bigint)
            a.asCol().data.bigint.?.toDecimalAlloc()
        else
            unreachable;
        break :blk owned_a.?;
    } else if (a.isCol()) blk: {
        owned_a = Ops.colToStringAlloc(a, 0);
        break :blk owned_a orelse a.text(&x);
    } else if (a.isNum())
        NumberBuiltin.fastNumText(a.asNum(), &x)
    else
        a.text(&x);
    const sb: []const u8 = if (Ops.isBig(b)) blk: {
        owned_b = if (comptime feat.bigint)
            b.asCol().data.bigint.?.toDecimalAlloc()
        else
            unreachable;
        break :blk owned_b.?;
    } else if (b.isCol()) blk: {
        owned_b = Ops.colToStringAlloc(b, 0);
        break :blk owned_b orelse b.text(&y);
    } else if (b.isNum())
        NumberBuiltin.fastNumText(b.asNum(), &y)
    else
        b.text(&y);
    if (a.isHeapStr() and owned_a == null) {
        var lhs = a;
        if (String.tryAppend(&lhs, sb)) {
            return lhs;
        }
    }
    defer a.drop();
    return String.concat(sa, sb);
}

pub inline fn plus(a: V, b: V) V {
    @setEvalBranchQuota(100_000);
    if (a.isNum() and b.isNum()) {
        return num(a.asNum() + b.asNum());
    }
    if (a.isStr() and b.isStr()) {
        return String.concatValues(a, b);
    }
    return @call(.never_inline, plusSlow, .{ a, b });
}

pub fn log(values: []const V) V {
    var buf: [64]u8 = undefined;
    if (comptime feat.util_web) {
        var d: usize = 0;
        while (d < ConsoleExtra.group_depth) : (d += 1) {
            output.writeAll("  ") catch @panic("stdout");
        }
    }
    for (values, 0..) |v, i| {
        defer v.drop();
        if (i > 0) {
            output.writeByte(' ') catch @panic("stdout");
        }
        if (comptime feat.bigint) {
            if (v.isCol() and v.asCol().kind == .bigint) {
                const s = v.asCol().data.bigint.?.toDecimalAlloc();
                defer allocator.free(s);
                output.writeAll(s) catch @panic("stdout");
                output.writeByte('n') catch @panic("stdout");
                continue;
            }
        }
        if (comptime feat.symbol) {
            if (v.isCol() and v.asCol().kind == .symbol) {
                const s = v.asCol().data.symbol.?.toStringAlloc();
                defer allocator.free(s);
                output.writeAll(s) catch @panic("stdout");
                continue;
            }
        }
        output.writeAll(v.text(&buf)) catch @panic("stdout");
    }
    output.writeByte('\n') catch @panic("stdout");
    output.flush() catch @panic("stdout");
    return .undef;
}
