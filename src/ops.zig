// Unified arithmetic, bitwise and relational operators with comptime-pruned BigInt dispatch.
const Ops = struct {
    fn isBig(v: V) bool {
        if (comptime !feat.bigint) return false;
        return v == .collection and v.collection.kind == .bigint;
    }
    fn sub(a: V, b: V) V {
        if (comptime feat.bigint) if (isBig(a) or isBig(b)) return BigIntBuiltin.sub(a, b);
        return num(a.number() - b.number());
    }
    fn mul(a: V, b: V) V {
        if (comptime feat.bigint) if (isBig(a) or isBig(b)) return BigIntBuiltin.mul(a, b);
        return num(a.number() * b.number());
    }
    fn div(a: V, b: V) V {
        if (comptime feat.bigint) if (isBig(a) or isBig(b)) return BigIntBuiltin.div(a, b);
        return num(a.number() / b.number());
    }
    fn rem(a: V, b: V) V {
        if (comptime feat.bigint) if (isBig(a) or isBig(b)) return BigIntBuiltin.rem(a, b);
        return num(@rem(a.number(), b.number()));
    }
    fn pow(a: V, b: V) V {
        if (comptime feat.bigint) if (isBig(a) or isBig(b)) return BigIntBuiltin.pow(a, b);
        return powOp(a.number(), b.number());
    }
    fn band(a: V, b: V) V {
        if (comptime feat.bigint) if (isBig(a) or isBig(b)) return BigIntBuiltin.bitAnd(a, b);
        return bitAnd(a.number(), b.number());
    }
    fn bor(a: V, b: V) V {
        if (comptime feat.bigint) if (isBig(a) or isBig(b)) return BigIntBuiltin.bitOr(a, b);
        return bitOr(a.number(), b.number());
    }
    fn bxor(a: V, b: V) V {
        if (comptime feat.bigint) if (isBig(a) or isBig(b)) return BigIntBuiltin.bitXor(a, b);
        return bitXor(a.number(), b.number());
    }
    fn shl(a: V, b: V) V {
        if (comptime feat.bigint) if (isBig(a) or isBig(b)) return BigIntBuiltin.bitShl(a, b);
        return bitShl(a.number(), b.number());
    }
    fn shr(a: V, b: V) V {
        if (comptime feat.bigint) if (isBig(a) or isBig(b)) return BigIntBuiltin.bitShr(a, b);
        return bitShr(a.number(), b.number());
    }
    fn ushr(a: V, b: V) V {
        if (comptime feat.bigint) if (isBig(a) or isBig(b)) return BigIntBuiltin.bitUshr(a, b);
        return bitUshr(a.number(), b.number());
    }
    fn neg(a: V) V {
        if (comptime feat.bigint) if (isBig(a)) return BigIntBuiltin.neg(a);
        return num(-a.number());
    }
    fn pos(a: V) V {
        if (comptime feat.bigint) if (isBig(a)) return BigIntBuiltin.pos(a);
        return num(a.number());
    }
    fn bnot(a: V) V {
        if (comptime feat.bigint) if (isBig(a)) return BigIntBuiltin.bitNot(a);
        return bitNot(a.number());
    }
    fn lt(a: V, b: V) V {
        if (comptime feat.bigint) if (isBig(a) or isBig(b)) return BigIntBuiltin.compare(a, b, .lt);
        return boolean(a.number() < b.number());
    }
    fn le(a: V, b: V) V {
        if (comptime feat.bigint) if (isBig(a) or isBig(b)) return BigIntBuiltin.compare(a, b, .le);
        return boolean(a.number() <= b.number());
    }
    fn gt(a: V, b: V) V {
        if (comptime feat.bigint) if (isBig(a) or isBig(b)) return BigIntBuiltin.compare(a, b, .gt);
        return boolean(a.number() > b.number());
    }
    fn ge(a: V, b: V) V {
        if (comptime feat.bigint) if (isBig(a) or isBig(b)) return BigIntBuiltin.compare(a, b, .ge);
        return boolean(a.number() >= b.number());
    }
};
