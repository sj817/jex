// Class metadata contains only stable module slot numbers and native code
// pointers. Instances own their fields, never a copy of the method table.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const feat = _zls.feat;
const Builtins = _zls.Builtins;
const CallableProps = _zls.CallableProps;
const Class = _zls.Class;
const ClassCache = _zls.ClassCache;
const Collection = _zls.Collection;
const Flow = _zls.Flow;
const V = _zls.V;
const fail = _zls.fail;
const globalSlot = _zls.globalSlot;
var pending: ?V = null;
// @jex-zls:end
pub const ClassArray = struct {
    const table = &Class.table;
    const ensureEpoch = Class.ensureEpoch;
    const find = Class.find;
    const lookupDynProp = ClassCache.lookupDynProp;
    fn isArrayBase(start: usize) bool {
        ensureEpoch(start);
        return table[start].is_array;
    }

    fn initBuiltinArray(receiver: V, args: []const V) void {
        defer Builtins.release(args);
        const a = receiver.asCol();
        if (args.len == 0) return;
        if (args.len == 1 and args[0].isNum()) {
            const n = args[0].asNum();
            if (!std.math.isFinite(n) or n < 0 or n > 4294967295.0 or @trunc(n) != n) {
                _ = Flow.throwError("RangeError", "Invalid array length");
                return;
            }
            const len: usize = @intFromFloat(n);
            for (a.items) |it| it.drop();
            a.allocItems(len);
            if (len > 0) @memset(a.items, .undef);
            return;
        }
        for (a.items) |it| it.drop();
        a.allocItems(args.len);
        for (args, 0..) |item, i| a.items[i] = item.read();
    }

    fn getArrayClassProp(base: V, self: *Collection, name: []const u8) ?V {
        var next = self.class_id;
        while (next) |id| : (next = table[id].parent) {
            if (find(id, .getter, name)) |m| {
                const guard = base.read();
                defer guard.drop();
                return m.code(.{ .receiver = base, .args = &.{} });
            }
            if (find(id, .setter, name) != null) return .undef;
            if (find(id, .method, name)) |m|
                return V.makeCall(.{ .code = m.code, .arity = 0, .named = 0, .env = null });
        }
        if (std.mem.eql(u8, name, "constructor")) return globalSlot(self.class_id.?).read();
        return lookupDynProp(self, name, base);
    }

    fn tryCallArrayMethod(name: []const u8, base: V, args: []const V) ?V {
        var cursor = base.asCol().class_id;
        while (cursor) |slot| : (cursor = table[slot].parent) {
            if (!table[slot].method_const) {
                if (globalSlot(slot).asCol().props) |p| {
                    if (p.lookup(name)) |sl| return CallableProps.invokeSlot(sl, base, args);
                }
            }
            if (find(slot, .method, name)) |m| {
                defer base.drop();
                return m.code(.{ .receiver = base, .args = args });
            }
            if (find(slot, .getter, name)) |m| {
                const guard = base.read();
                defer guard.drop();
                const fv = m.code(.{ .receiver = base, .args = &.{} });
                if (pending != null) {
                    fv.drop();
                    base.drop();
                    Builtins.release(args);
                    return .undef;
                }

                return CallableProps.invokeVal(fv, base, args);
            }
        }

        return null;
    }

    fn callArraySuperMethod(name: []const u8, base: V, a: *Collection, args: []const V) V {
        inline for (.{
            "at",
            "entries",
            "every",
            "filter",
            "find",
            "findIndex",
            "forEach",
            "includes",
            "indexOf",
            "join",
            "keys",
            "map",
            "pop",
            "push",
            "reduce",
            "slice",
            "some",
            "values",
        }) |m| {
            if (std.mem.eql(u8, name, m)) {
                if (comptime std.mem.eql(u8, m, "push") or std.mem.eql(u8, m, "pop")) {
                    if (!use_arc) fail("array mutation requires ARC");
                }

                return Builtins.array(m, base, a, args);
            }
        }

        if (comptime feat.array_extra) {
            inline for (.{
                "concat",
                "copyWithin",
                "fill",
                "findLast",
                "findLastIndex",
                "flat",
                "flatMap",
                "lastIndexOf",
                "reduceRight",
                "reverse",
                "shift",
                "sort",
                "splice",
                "toReversed",
                "toSorted",
                "toSpliced",
                "unshift",
                "with",
            }) |m| {
                if (std.mem.eql(u8, name, m)) return Builtins.array(m, base, a, args);
            }
        }

        if (std.mem.eql(u8, name, "toString")) return Builtins.array("join", base, a, &.{});
        if (std.mem.eql(u8, name, "valueOf")) return base.read();
        fail("unknown class method");
    }
};
