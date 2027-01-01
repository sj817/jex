// Arbitrary-precision BigInt object storage, parsing, and formatting.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const NumberBuiltin = _zls.NumberBuiltin;
var allocator: std.mem.Allocator = undefined;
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
        return if (c.positive)
            mag
        else
            0 -% mag;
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
            return if (self.val.isPositive())
                std.math.inf(f64)
            else
                -std.math.inf(f64);
        return self.val.toFloat(f64, .nearest_even)[0];
    }

    fn cmpNumber(self: *const BigIntObj, n: f64) ?std.math.Order {
        if (std.math.isNan(n)) return null;
        if (std.math.isInf(n)) {
            return if (n > 0)
                .lt
            else
                .gt;
        }

        if (self.val.bitCountAbs() > 1025) {
            return if (self.val.isPositive())
                .gt
            else
                .lt;
        }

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
