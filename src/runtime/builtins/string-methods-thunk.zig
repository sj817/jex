// First-class zero-capture method thunks for String, Array, and built-in constructor identity.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const Builtins = _zls.Builtins;
const Collection = _zls.Collection;
const Flow = _zls.Flow;
const Frame = _zls.Frame;
const Objects = _zls.Objects;
const StringExtra = _zls.StringExtra;
const V = _zls.V;
// @jex-zls:end
pub const StringMethodsThunk = struct {
    const eq = std.mem.eql;

    pub const string_methods = [_][]const u8{
        "split",       "slice",             "substring",         "substr",
        "trim",        "trimStart",         "trimEnd",           "toLowerCase",
        "toUpperCase", "toLocaleLowerCase", "toLocaleUpperCase", "indexOf",
        "lastIndexOf", "includes",          "startsWith",        "endsWith",
        "replace",     "replaceAll",        "match",             "charAt",
        "charCodeAt",  "codePointAt",       "padStart",          "padEnd",
        "repeat",      "concat",            "toString",          "valueOf",
    };

    pub const array_methods = [_][]const u8{
        "slice",   "push",        "pop",      "map",  "forEach",
        "indexOf", "lastIndexOf", "includes", "join", "concat",
        "filter",  "reduce",      "find",     "some", "every",
    };

    fn makeStringThunk(comptime name: []const u8, comptime idx: usize) V {
        const S = struct {
            fn run(frame: Frame) V {
                if (!frame.receiver.isStr()) {
                    Builtins.release(frame.args);
                    return Flow.throwError("TypeError", "String method called on incompatible receiver");
                }
                return Builtins.method(name, frame.receiver.read(), frame.args);
            }
        };
        return V.makeCall(.{
            .code = S.run,
            .arity = 0,
            .named = @intCast(0x5354_5201 + idx),
            .env = null,
        });
    }

    pub fn lookupStringMethod(name: []const u8) ?V {
        inline for (string_methods, 0..) |m, idx| {
            const core_str = comptime eq(u8, m, "toString") or eq(u8, m, "valueOf") or
                eq(u8, m, "charCodeAt") or eq(u8, m, "codePointAt");
            if (comptime @hasDecl(StringExtra, "method") or core_str) {
                if (eq(u8, name, m)) return makeStringThunk(m, idx);
            }
        }
        return null;
    }

    fn makeArrayThunk(comptime name: []const u8, comptime idx: usize) V {
        const S = struct {
            fn run(frame: Frame) V {
                if (!frame.receiver.isCol() or frame.receiver.asCol().kind != .array) {
                    Builtins.release(frame.args);
                    return Flow.throwError("TypeError", "Array method called on incompatible receiver");
                }
                return Builtins.method(name, frame.receiver.read(), frame.args);
            }
        };
        return V.makeCall(.{
            .code = S.run,
            .arity = 0,
            .named = @intCast(0x4152_5201 + idx),
            .env = null,
        });
    }

    pub fn lookupArrayMethod(name: []const u8) ?V {
        inline for (array_methods, 0..) |m, idx| {
            if (eq(u8, name, m)) return makeArrayThunk(m, idx);
        }
        return null;
    }

    pub fn lookupBuiltinCtor(name: []const u8) ?V {
        const g = Objects.protoSentinel(5, &.{});
        defer g.drop();
        if (!g.isCol()) return null;
        if (g.asCol().lookup(name)) |slot| {
            if (!slot.isUndef()) return slot.read();
        }
        return null;
    }

    pub fn ctorNameForKind(kind: Collection.Kind) ?[]const u8 {
        return switch (kind) {
            .date => "Date",
            .regexp => "RegExp",
            .map => "Map",
            .set => "Set",
            .array => "Array",
            .object => "Object",
            else => null,
        };
    }

    pub fn lookupInstanceCtor(kind: Collection.Kind) ?V {
        const cname = ctorNameForKind(kind) orelse return null;
        return lookupBuiltinCtor(cname);
    }

    pub fn lookupPrimCtor(base: V) ?V {
        if (base.isStr()) return lookupBuiltinCtor("String");
        if (base.isNum()) return lookupBuiltinCtor("Number");
        if (base.isBool()) return lookupBuiltinCtor("Boolean");
        return null;
    }
};
