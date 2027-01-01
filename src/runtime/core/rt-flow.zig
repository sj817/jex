// Execution frame, callable closure wrapper and control-flow state for the runtime.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const feat = _zls.feat;
const Builtins = _zls.Builtins;
const Collection = _zls.Collection;
const Ops = _zls.Ops;
const ProxyOps = _zls.ProxyOps;
const String = _zls.String;
const V = _zls.V;
const fail = _zls.fail;
var allocator: std.mem.Allocator = undefined;
var pending: ?V = null;
var process_exiting: bool = false;
// @jex-zls:end
pub const Frame = struct {
    receiver: V = V.undef,
    args: []const V,
    env: []const V = &.{},
    self_env: ?*Collection = null,

    fn releaseExtra(self: Frame, arity: usize) void {
        if (self.args.len > arity) {
            Builtins.release(self.args[arity..]);
        }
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

    fn makeKind(
        code: *const fn (Frame) V,
        arity: usize,
        named: usize,
        values: []const V,
        kind: FnKind,
    ) V {
        const env = if (named == 0 and values.len > 0)
            Collection.make(true, values).asCol()
        else
            null;
        return V.makeCall(.{
            .code = code,
            .arity = @intCast(@min(arity, 65535)),
            .named = @intCast(named),
            .env = env,
            .fn_kind = kind,
        });
    }

    fn call(self: Callable, args: []const V) V {
        const env_items = if (self.env) |e| e.items else &.{};
        return self.code(.{ .args = args, .env = env_items, .self_env = self.env });
    }

    fn callWithReceiver(self: Callable, receiver: V, args: []const V) V {
        const env_items = if (self.env) |e| e.items else &.{};
        return self.code(.{
            .receiver = receiver,
            .args = args,
            .env = env_items,
            .self_env = self.env,
        });
    }

    fn invoke(value: V, args: []const V) V {
        defer value.drop();
        if (comptime feat.proxy) {
            if (ProxyOps.isProxy(value)) {
                return ProxyOps.trapApply(value, V.undef, args);
            }
        }
        if (!value.isCall()) {
            fail("expected callable value");
        }
        return value.asCall().call(args);
    }

    fn callback(self: Callable, borrowed: []const V) V {
        const len = @min(self.arity, borrowed.len);
        if (len <= 16) {
            var args: [16]V = undefined;
            for (borrowed[0..len], 0..) |v, i| {
                args[i] = v.read();
            }
            return self.call(args[0..len]);
        }
        const args = allocator.alloc(V, len) catch @panic("out of memory");
        defer allocator.free(args);
        for (borrowed[0..len], 0..) |v, i| {
            args[i] = v.read();
        }
        return self.call(args);
    }
};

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
            if (p.saved) |v| {
                v.drop();
            }
        } else {
            self.*, pending, self.saved = .{ p, p.saved, null };
        }
    }

    fn caught() V {
        defer pending = null;
        return pending.?;
    }

    fn checked(value: V) ?V {
        if (!process_exiting and pending == null) {
            return value;
        }
        value.drop();
        return null;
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

pub const ValueOps = struct {
    pub fn equal(a: V, b: V) bool {
        defer a.drop();
        defer b.drop();
        return same(a, b);
    }

    pub fn same(a: V, b: V) bool {
        if (a.bits == b.bits) {
            if (a.isNum()) {
                return !std.math.isNan(a.asNum());
            }
            return true;
        }
        if (a.isNum() and b.isNum()) return a.asNum() == b.asNum();
        if (a.isStr() and b.isStr()) {
            if (a.tag16() >= V.TAG_EMPTY_STR and b.tag16() >= V.TAG_EMPTY_STR) {
                return false;
            }
            return String.eql(a.asStr().bytes, b.asStr().bytes);
        }
        if (a.tag16() != b.tag16()) return false;
        if (a.isCol()) {
            const ca, const cb = .{ a.asCol(), b.asCol() };
            if (comptime feat.bigint) {
                if (ca.kind == .bigint) {
                    return cb.kind == .bigint and ca.data.bigint.?.eql(cb.data.bigint.?);
                }
            }
            if (comptime feat.symbol) {
                if (ca.kind == .symbol) {
                    return cb.kind == .symbol and ca.data.symbol.?.id == cb.data.symbol.?.id;
                }
            }
            return ca.id == cb.id;
        }

        if (a.isCall()) {
            const ca, const cb = .{ a.asCall(), b.asCall() };
            if (ca.named != 0 or cb.named != 0) return ca.named == cb.named;
            if (ca.env) |env| {
                return cb.env != null and ca.code == cb.code and env.id == cb.env.?.id;
            }
            return false;
        }

        return false;
    }

    pub fn sameValueZero(a: V, b: V) bool {
        if (a.isNum() and b.isNum() and std.math.isNan(a.asNum()) and std.math.isNan(b.asNum())) {
            return true;
        }
        return same(a, b);
    }

    pub fn sameValue(a: V, b: V) bool {
        if (a.isNum() and b.isNum()) {
            const an = a.asNum();
            const bn = b.asNum();
            if (std.math.isNan(an) and std.math.isNan(bn)) {
                return true;
            }
            if (an == 0 and bn == 0) {
                return std.math.signbit(an) == std.math.signbit(bn);
            }
            return an == bn;
        }
        return same(a, b);
    }

    pub fn text(v: V, buf: *[64]u8) []const u8 {
        if (v.isNum()) {
            const n = v.asNum();
            if (std.math.isNan(n)) {
                return "NaN";
            }
            if (std.math.isInf(n)) {
                if (n < 0) {
                    return "-Infinity";
                }
                return "Infinity";
            }
            if (n == 0) {
                if (std.math.signbit(n)) {
                    return "-0";
                }
                return "0";
            }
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
            V.TAG_CONST => blk: {
                if (v.bits == V.BITS_UNDEF) break :blk "undefined";
                if (v.bits == V.BITS_NIL) break :blk "null";
                if (v.bits == V.BITS_TRUE) break :blk "true";
                break :blk "false";
            },
            V.TAG_COL => "[object Object]",
            V.TAG_CALL => "function () { [native code] }",
            else => v.asStr().bytes,
        };
    }
};
