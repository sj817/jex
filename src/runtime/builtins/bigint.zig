// Native ES2020 BigInt object and arithmetic/bitwise/comparison built-ins.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const Builtins = _zls.Builtins;
const Collection = _zls.Collection;
const Flow = _zls.Flow;
const NumberBuiltin = _zls.NumberBuiltin;
const ProcessBuiltin = _zls.ProcessBuiltin;
const String = _zls.String;
const V = _zls.V;
const boolean = _zls.boolean;
const fail = _zls.fail;
const num = _zls.num;
const powOp = _zls.powOp;
const str = _zls.str;
const toInt32 = _zls.toInt32;
var allocator: std.mem.Allocator = undefined;
var global_io: std.Io = undefined;
// @jex-zls:end
pub const BigIntObj = struct {
    const Big = std.math.big.int.Managed;

    val: Big,

    fn normalizeZero(m: *Big) void {
        if (m.eqlZero()) m.setSign(true);
    }
    fn createManaged(m: Big) *BigIntObj {
        var val = m;
        normalizeZero(&val);
        const obj = allocator.create(BigIntObj) catch @panic("out of memory");
        obj.* = .{ .val = val };
        return obj;
    }
    fn deinit(self: *BigIntObj) void {
        self.val.deinit();
        allocator.destroy(self);
    }
    fn clone(self: *const BigIntObj) *BigIntObj {
        return createManaged(self.val.clone() catch @panic("out of memory"));
    }
    fn fromI64(n: i64) *BigIntObj {
        return createManaged(Big.initSet(allocator, n) catch @panic("out of memory"));
    }
    fn fromU64(n: u64) *BigIntObj {
        return createManaged(Big.initSet(allocator, n) catch @panic("out of memory"));
    }
    fn fromI128(n: i128) *BigIntObj {
        return createManaged(Big.initSet(allocator, n) catch @panic("out of memory"));
    }

    fn managedFromFiniteIntF64(n: f64) Big {
        if (n == 0) return Big.init(allocator) catch @panic("out of memory");
        const neg = n < 0;
        const bits: u64 = @bitCast(@abs(n));
        const raw_exp: u11 = @truncate(bits >> 52);
        const mant: u64 = (@as(u64, 1) << 52) | (bits & 0x000FFFFFFFFFFFFF);
        const exp: i32 = @as(i32, raw_exp) - 1075;
        if (exp >= 0) {
            var m = Big.initSet(allocator, mant) catch @panic("out of memory");
            if (exp > 0) m.shiftLeft(&m, @intCast(exp)) catch @panic("out of memory");
            if (neg) m.setSign(false);
            return m;
        }
        const rshift: u6 = @intCast(-exp);
        const int_val: u64 = mant >> rshift;
        var m = Big.initSet(allocator, int_val) catch @panic("out of memory");
        if (neg and int_val != 0) m.setSign(false);
        return m;
    }

    fn fromStringBase(raw: []const u8) ?*BigIntObj {
        const s = NumberBuiltin.trimUtf8(raw);
        if (s.len == 0) return fromI64(0);
        var body = s;
        var neg = false;
        var has_sign = false;
        if (body[0] == '+' or body[0] == '-') {
            neg = body[0] == '-';
            has_sign = true;
            body = body[1..];
            if (body.len == 0) return null;
        }
        var base: u8 = 10;
        if (!has_sign and body.len >= 2 and body[0] == '0') {
            if (body[1] == 'x' or body[1] == 'X') {
                base = 16;
                body = body[2..];
            } else if (body[1] == 'o' or body[1] == 'O') {
                base = 8;
                body = body[2..];
            } else if (body[1] == 'b' or body[1] == 'B') {
                base = 2;
                body = body[2..];
            }
            if (body.len == 0) return null;
        }
        for (body) |ch| {
            const digit = NumberBuiltin.digitValue(ch) orelse return null;
            if (digit >= base) return null;
        }
        var m = Big.init(allocator) catch @panic("out of memory");
        m.setString(base, body) catch |err| {
            m.deinit();
            if (err == error.OutOfMemory) @panic("out of memory");
            return null;
        };
        if (neg and !m.eqlZero()) m.setSign(false);
        return createManaged(m);
    }

    fn isZero(self: *const BigIntObj) bool {
        return self.val.eqlZero();
    }
    fn eql(self: *const BigIntObj, other: *const BigIntObj) bool {
        return self.val.order(other.val) == .eq;
    }
    fn order(self: *const BigIntObj, other: *const BigIntObj) std.math.Order {
        return self.val.order(other.val);
    }
    fn hash(self: *const BigIntObj) u64 {
        const c = self.val.toConst();
        var n = c.limbs.len;
        while (n > 1 and c.limbs[n - 1] == 0) n -= 1;
        const limbs = c.limbs[0..n];
        const sign_byte: u8 = if ((n == 1 and limbs[0] == 0) or c.positive) 1 else 0;
        var hasher = std.hash.Wyhash.init(6);
        hasher.update(&[_]u8{sign_byte});
        hasher.update(std.mem.sliceAsBytes(limbs));
        return hasher.final();
    }
    fn toRadixAlloc(self: *const BigIntObj, radix: u8) []u8 {
        return self.val.toString(allocator, radix, .lower) catch @panic("out of memory");
    }
    fn toDecimalAlloc(self: *const BigIntObj) []u8 {
        return self.toRadixAlloc(10);
    }
    fn toU64Wrap(self: *const BigIntObj) u64 {
        if (self.isZero()) return 0;
        const c = self.val.toConst();
        const mag: u64 = if (@bitSizeOf(std.math.big.Limb) >= 64)
            @truncate(c.limbs[0])
        else blk: {
            const lo: u64 = c.limbs[0];
            const hi: u64 = if (c.limbs.len > 1) c.limbs[1] else 0;
            break :blk lo | (hi << 32);
        };
        return if (c.positive) mag else 0 -% mag;
    }
    fn toI64Wrap(self: *const BigIntObj) i64 {
        return @bitCast(self.toU64Wrap());
    }
    fn toI64Exact(self: *const BigIntObj) ?i64 {
        return self.val.toInt(i64) catch null;
    }
    fn toU64Exact(self: *const BigIntObj) ?u64 {
        return self.val.toInt(u64) catch null;
    }
    fn toF64(self: *const BigIntObj) f64 {
        if (self.isZero()) return 0.0;
        if (self.val.bitCountAbs() > 1024)
            return if (self.val.isPositive()) std.math.inf(f64) else -std.math.inf(f64);
        return self.val.toFloat(f64, .nearest_even)[0];
    }
    fn cmpNumber(self: *const BigIntObj, n: f64) ?std.math.Order {
        if (std.math.isNan(n)) return null;
        if (std.math.isInf(n)) return if (n > 0) .lt else .gt;
        if (self.val.bitCountAbs() > 1025) return if (self.val.isPositive()) .gt else .lt;
        const int_part = @trunc(n);
        const frac = n - int_part;
        var rhs = managedFromFiniteIntF64(int_part);
        defer rhs.deinit();
        const ord = self.val.order(rhs);
        if (ord != .eq) return ord;
        if (frac > 0) return .lt;
        if (frac < 0) return .gt;
        return .eq;
    }
};

pub const BigIntBuiltin = struct {
    const Big = std.math.big.int.Managed;
    const BinOp = enum { add, sub, mul, bit_and, bit_or, bit_xor };
    const CmpOp = enum { lt, le, gt, ge };
    const max_bits: usize = 1_000_000;

    fn isBigInt(v: V) bool {
        return v.isCol() and v.asCol().kind == .bigint;
    }
    fn mixErr() V {
        return Flow.throwError("TypeError", "Cannot mix BigInt and other types, use explicit conversions");
    }
    fn make(obj: *BigIntObj) V {
        return Collection.makePtr(.bigint, "bigint", obj);
    }
    fn fromI64V(n: i64) V {
        return make(BigIntObj.fromI64(n));
    }
    fn fromU64V(n: u64) V {
        return make(BigIntObj.fromU64(n));
    }

    fn literal(s: []const u8) V {
        const trimmed = if (s.len > 0 and s[s.len - 1] == 'n') s[0 .. s.len - 1] else s;
        if (std.mem.indexOfScalar(u8, trimmed, '_') == null) {
            const obj = BigIntObj.fromStringBase(trimmed) orelse fail("invalid BigInt literal");
            return make(obj);
        }
        const buf = allocator.alloc(u8, trimmed.len) catch @panic("out of memory");
        defer allocator.free(buf);
        var w: usize = 0;
        for (trimmed) |ch| {
            if (ch == '_') continue;
            buf[w] = ch;
            w += 1;
        }
        const obj = BigIntObj.fromStringBase(buf[0..w]) orelse fail("invalid BigInt literal");
        return make(obj);
    }

    fn call(args: []const V) V {
        defer Builtins.release(args);
        const v = Builtins.arg(args, 0);
        if (isBigInt(v)) return v.read();
        if (v.isBool()) return fromI64V(if (v.asBool()) 1 else 0);
        if (v.isNum()) {
            if (!std.math.isFinite(v.asNum()) or @trunc(v.asNum()) != v.asNum())
                return Flow.throwError("RangeError", "The number cannot be converted to a BigInt because it is not an integer");
            return make(BigIntObj.createManaged(BigIntObj.managedFromFiniteIntF64(v.asNum())));
        }
        if (v.isStr()) {
            const obj = BigIntObj.fromStringBase(v.asStr().bytes) orelse
                return Flow.throwError("SyntaxError", "Cannot convert string to a BigInt");
            return make(obj);
        }
        return Flow.throwError("TypeError", "Cannot convert value to a BigInt");
    }

    fn toIntNumber(v: V) ?f64 {
        if (isBigInt(v)) {
            _ = Flow.throwError("TypeError", "Cannot convert a BigInt value to a number");
            return null;
        }
        if (v.isCol() and v.asCol().kind == .symbol) {
            _ = Flow.throwError("TypeError", "Cannot convert a Symbol value to a number");
            return null;
        }
        const raw = if (v.isStr()) NumberBuiltin.stringToNumber(v.asStr().bytes) else v.numeric();
        return if (std.math.isNan(raw)) 0.0 else @trunc(raw);
    }

    fn toIndex(v: V) ?u64 {
        if (v.isUndef()) return 0;
        const idx = toIntNumber(v) orelse return null;
        if (!std.math.isFinite(idx) or idx < 0 or idx > 9007199254740991.0) {
            _ = Flow.throwError("RangeError", "Invalid index");
            return null;
        }
        return @intFromFloat(idx);
    }

    fn clampBits(args: []const V, comptime signedness: std.builtin.Signedness) V {
        defer Builtins.release(args);
        const bits = toIndex(Builtins.arg(args, 0)) orelse return .undef;
        const v = Builtins.arg(args, 1);
        if (!isBigInt(v)) return Flow.throwError("TypeError", "Cannot convert value to a BigInt");
        if (bits == 0) return fromI64V(0);
        const src = v.asCol().data.bigint.?;
        const needed: u64 = src.val.toConst().bitCountTwosCompForSignedness(signedness);
        const fits = src.isZero() or ((signedness == .signed or src.val.isPositive()) and bits >= needed);
        if (fits) return v.read();
        if (bits >= max_bits) return Flow.throwError("RangeError", "Maximum BigInt size exceeded");
        var res = Big.init(allocator) catch @panic("out of memory");
        res.truncate(&src.val, signedness, @intCast(bits)) catch @panic("out of memory");
        return make(BigIntObj.createManaged(res));
    }

    fn asIntN(args: []const V) V {
        return clampBits(args, .signed);
    }
    fn asUintN(args: []const V) V {
        return clampBits(args, .unsigned);
    }

    fn method(comptime name: []const u8, base: V, args: []const V) V {
        if (comptime std.mem.eql(u8, name, "toString")) {
            const first = Builtins.arg(args, 0);
            var radix: u8 = 10;
            if (!first.isUndef()) {
                const int_r = toIntNumber(first) orelse return .undef;
                if (!std.math.isFinite(int_r) or int_r < 2 or int_r > 36)
                    return Flow.throwError("RangeError", "toString() radix argument must be between 2 and 36");
                radix = @intFromFloat(int_r);
            }
            return String.adopt(base.asCol().data.bigint.?.toRadixAlloc(radix));
        }
        if (comptime std.mem.eql(u8, name, "valueOf")) return base.read();
        fail("unsupported BigInt method");
    }

    fn stepOne(c: *Collection, inc: bool) V {
        var res = Big.init(allocator) catch @panic("out of memory");
        res.addScalar(&c.data.bigint.?.val, if (inc) @as(i32, 1) else @as(i32, -1)) catch @panic("out of memory");
        return make(BigIntObj.createManaged(res));
    }

    fn binaryOp(a: V, b: V, comptime op: BinOp) V {
        defer a.drop();
        defer b.drop();
        if (isBigInt(a) and isBigInt(b)) {
            const av = &a.asCol().data.bigint.?.val;
            const bv = &b.asCol().data.bigint.?.val;
            var res = Big.init(allocator) catch @panic("out of memory");
            switch (op) {
                .add => res.add(av, bv) catch @panic("out of memory"),
                .sub => res.sub(av, bv) catch @panic("out of memory"),
                .mul => res.mul(av, bv) catch @panic("out of memory"),
                .bit_and => res.bitAnd(av, bv) catch @panic("out of memory"),
                .bit_or => res.bitOr(av, bv) catch @panic("out of memory"),
                .bit_xor => res.bitXor(av, bv) catch @panic("out of memory"),
            }
            return make(BigIntObj.createManaged(res));
        }
        if (isBigInt(a) or isBigInt(b)) return mixErr();
        return switch (op) {
            .add => num(a.numeric() + b.numeric()),
            .sub => num(a.numeric() - b.numeric()),
            .mul => num(a.numeric() * b.numeric()),
            .bit_and => num(@floatFromInt(toInt32(a.numeric()) & toInt32(b.numeric()))),
            .bit_or => num(@floatFromInt(toInt32(a.numeric()) | toInt32(b.numeric()))),
            .bit_xor => num(@floatFromInt(toInt32(a.numeric()) ^ toInt32(b.numeric()))),
        };
    }

    fn divRem(a: V, b: V, comptime is_rem: bool) V {
        defer a.drop();
        defer b.drop();
        if (isBigInt(a) and isBigInt(b)) {
            const bv = b.asCol().data.bigint.?;
            if (bv.isZero()) return Flow.throwError("RangeError", "Division by zero");
            var q = Big.init(allocator) catch @panic("out of memory");
            var r = Big.init(allocator) catch @panic("out of memory");
            q.divTrunc(&r, &a.asCol().data.bigint.?.val, &bv.val) catch @panic("out of memory");
            if (is_rem) {
                q.deinit();
                return make(BigIntObj.createManaged(r));
            }
            r.deinit();
            return make(BigIntObj.createManaged(q));
        }
        if (isBigInt(a) or isBigInt(b)) return mixErr();
        const x = a.numeric();
        const y = b.numeric();
        if (!is_rem) return num(x / y);
        if (y == 0 or !std.math.isFinite(x) or std.math.isNan(y)) return num(std.math.nan(f64));
        if (std.math.isInf(y)) return num(x);
        return num(@rem(x, y));
    }

    fn add(a: V, b: V) V {
        return binaryOp(a, b, .add);
    }
    fn sub(a: V, b: V) V {
        return binaryOp(a, b, .sub);
    }
    fn mul(a: V, b: V) V {
        return binaryOp(a, b, .mul);
    }
    fn div(a: V, b: V) V {
        return divRem(a, b, false);
    }
    fn rem(a: V, b: V) V {
        return divRem(a, b, true);
    }
    fn bitAnd(a: V, b: V) V {
        return binaryOp(a, b, .bit_and);
    }
    fn bitOr(a: V, b: V) V {
        return binaryOp(a, b, .bit_or);
    }
    fn bitXor(a: V, b: V) V {
        return binaryOp(a, b, .bit_xor);
    }

    fn pow(a: V, b: V) V {
        defer a.drop();
        defer b.drop();
        if (isBigInt(a) and isBigInt(b)) {
            const av = a.asCol().data.bigint.?;
            const bv = b.asCol().data.bigint.?;
            if (!bv.val.isPositive() and !bv.isZero())
                return Flow.throwError("RangeError", "Exponent must be positive");
            if (bv.isZero()) return fromI64V(1);
            if (av.isZero()) return fromI64V(0);
            if (av.val.bitCountAbs() == 1)
                return fromI64V(if (av.val.isPositive() or bv.val.isEven()) 1 else -1);
            const exp = bv.val.toInt(u32) catch
                return Flow.throwError("RangeError", "Maximum BigInt size exceeded");
            const est_bits: u64 = @as(u64, av.val.bitCountAbs()) * @as(u64, exp);
            if (est_bits > max_bits) return Flow.throwError("RangeError", "Maximum BigInt size exceeded");
            var res = Big.init(allocator) catch @panic("out of memory");
            res.pow(&av.val, exp) catch @panic("out of memory");
            return make(BigIntObj.createManaged(res));
        }
        if (isBigInt(a) or isBigInt(b)) return mixErr();
        return powOp(a.numeric(), b.numeric());
    }

    fn shiftBig(av: *const BigIntObj, bv: *const BigIntObj, right: bool) V {
        if (bv.isZero()) return make(av.clone());
        const effective_right = if (bv.val.isPositive()) right else !right;
        if (av.isZero()) return fromI64V(0);
        const abs_bv = bv.val.toConst().abs();
        if (effective_right) {
            const shift = abs_bv.toInt(usize) catch return fromI64V(if (av.val.isPositive()) 0 else -1);
            if (shift >= av.val.bitCountAbs()) return fromI64V(if (av.val.isPositive()) 0 else -1);
            var res = Big.init(allocator) catch @panic("out of memory");
            res.shiftRight(&av.val, shift) catch @panic("out of memory");
            return make(BigIntObj.createManaged(res));
        }
        const shift = abs_bv.toInt(usize) catch
            return Flow.throwError("RangeError", "Maximum BigInt size exceeded");
        if (shift > max_bits or av.val.bitCountAbs() + shift > max_bits)
            return Flow.throwError("RangeError", "Maximum BigInt size exceeded");
        var res = Big.init(allocator) catch @panic("out of memory");
        res.shiftLeft(&av.val, shift) catch @panic("out of memory");
        return make(BigIntObj.createManaged(res));
    }

    fn shiftOp(a: V, b: V, comptime right: bool) V {
        defer a.drop();
        defer b.drop();
        if (isBigInt(a) and isBigInt(b)) return shiftBig(a.asCol().data.bigint.?, b.asCol().data.bigint.?, right);
        if (isBigInt(a) or isBigInt(b)) return mixErr();
        const shift: u5 = @truncate(NumberBuiltin.toUint32(b.numeric()));
        const lhs = toInt32(a.numeric());
        return num(@floatFromInt(if (right) lhs >> shift else lhs << shift));
    }

    fn bitShl(a: V, b: V) V {
        return shiftOp(a, b, false);
    }
    fn bitShr(a: V, b: V) V {
        return shiftOp(a, b, true);
    }
    fn bitUshr(a: V, b: V) V {
        defer a.drop();
        defer b.drop();
        if (isBigInt(a) and isBigInt(b))
            return Flow.throwError("TypeError", "BigInts have no unsigned right shift, use >> instead");
        if (isBigInt(a) or isBigInt(b)) return mixErr();
        const shift: u5 = @truncate(NumberBuiltin.toUint32(b.numeric()));
        return num(@floatFromInt(NumberBuiltin.toUint32(a.numeric()) >> shift));
    }

    fn neg(a: V) V {
        defer a.drop();
        if (isBigInt(a)) {
            const obj = a.asCol().data.bigint.?.clone();
            if (!obj.isZero()) obj.val.negate();
            return make(obj);
        }
        return num(-a.numeric());
    }
    fn pos(a: V) V {
        defer a.drop();
        if (isBigInt(a)) return Flow.throwError("TypeError", "Cannot convert a BigInt value to a number");
        return num(a.numeric());
    }
    fn bitNot(a: V) V {
        defer a.drop();
        if (isBigInt(a)) {
            var res = Big.init(allocator) catch @panic("out of memory");
            res.addScalar(&a.asCol().data.bigint.?.val, @as(i32, 1)) catch @panic("out of memory");
            if (!res.eqlZero()) res.negate();
            return make(BigIntObj.createManaged(res));
        }
        return num(@floatFromInt(~toInt32(a.numeric())));
    }

    fn applyOrder(ord: ?std.math.Order, comptime op: CmpOp) bool {
        const actual = ord orelse return false;
        return switch (op) {
            .lt => actual == .lt,
            .le => actual != .gt,
            .gt => actual == .gt,
            .ge => actual != .lt,
        };
    }
    fn flipOrder(ord: ?std.math.Order) ?std.math.Order {
        const actual = ord orelse return null;
        return switch (actual) {
            .lt => .gt,
            .eq => .eq,
            .gt => .lt,
        };
    }

    fn compareBigAndOther(big: *const BigIntObj, other: V, flip: bool, comptime op: CmpOp) V {
        if (other.isStr()) return Flow.throwError("TypeError", "Cannot compare BigInt with string");
        if (other.isCol() and other.asCol().kind == .symbol)
            return Flow.throwError("TypeError", "Cannot convert a Symbol value to a number");
        const rhs_num: f64 = switch (other.view()) {
            .num => |x| x,
            .boolean => |flag| if (flag) 1.0 else 0.0,
            .nil => 0.0,
            .undef => std.math.nan(f64),
            .collection => |c| if (c.kind == .date)
                c.data.time_ms
            else
                return Flow.throwError("TypeError", "Cannot compare BigInt with object"),
            .callable => return Flow.throwError("TypeError", "Cannot compare BigInt with function"),
            .str => unreachable,
        };
        const raw_ord = big.cmpNumber(rhs_num);
        return boolean(applyOrder(if (flip) flipOrder(raw_ord) else raw_ord, op));
    }

    fn compare(a: V, b: V, comptime op: CmpOp) V {
        defer a.drop();
        defer b.drop();
        const a_big = isBigInt(a);
        const b_big = isBigInt(b);
        if (a_big and b_big)
            return boolean(applyOrder(a.asCol().data.bigint.?.order(b.asCol().data.bigint.?), op));
        if (a_big) return compareBigAndOther(a.asCol().data.bigint.?, b, false, op);
        if (b_big) return compareBigAndOther(b.asCol().data.bigint.?, a, true, op);
        if (a.isCol() and a.asCol().kind == .symbol)
            return Flow.throwError("TypeError", "Cannot convert a Symbol value to a number");
        if (b.isCol() and b.asCol().kind == .symbol)
            return Flow.throwError("TypeError", "Cannot convert a Symbol value to a number");
        if (a.isStr() and b.isStr()) {
            const sa = Builtins.units(a.asStr().bytes);
            defer allocator.free(sa);
            const sb = Builtins.units(b.asStr().bytes);
            defer allocator.free(sb);
            return boolean(applyOrder(std.mem.order(u16, sa, sb), op));
        }
        const x = a.numeric();
        const y = b.numeric();
        return boolean(switch (op) {
            .lt => x < y,
            .le => x <= y,
            .gt => x > y,
            .ge => x >= y,
        });
    }

    fn hrtimeBigInt(args: []const V) V {
        defer Builtins.release(args);
        const now_ns = std.Io.Clock.awake.now(global_io).nanoseconds;
        const diff: i128 = if (now_ns > ProcessBuiltin.start_ns) now_ns - ProcessBuiltin.start_ns else 0;
        return make(BigIntObj.fromI128(diff));
    }
};
