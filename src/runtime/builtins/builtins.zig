// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const feat = _zls.feat;
const BigIntBuiltin = _zls.BigIntBuiltin;
const BuiltinArray = _zls.BuiltinArray;
const BuiltinsDispatch = _zls.BuiltinsDispatch;
const BuiltinsMath = _zls.BuiltinsMath;
const BuiltinsStr = _zls.BuiltinsStr;
const CallableProps = _zls.CallableProps;
const Collections = _zls.Collections;
const FuncProtoOps = _zls.FuncProtoOps;
const IntlBuiltin = _zls.IntlBuiltin;
const NodeCrypto = _zls.NodeCrypto;
const NodeDispatch = _zls.NodeDispatch;
const NumberBuiltin = _zls.NumberBuiltin;
const Objects = _zls.Objects;
const PromiseBuiltin = _zls.PromiseBuiltin;
const RegexBuiltin = _zls.RegexBuiltin;
const String = _zls.String;
const SymbolRuntime = _zls.SymbolRuntime;
const TextCodecBuiltin = _zls.TextCodecBuiltin;
const UrlBuiltin = _zls.UrlBuiltin;
const UrlParamsBuiltin = _zls.UrlParamsBuiltin;
const V = _zls.V;
const WeakCollections = _zls.WeakCollections;
const fail = _zls.fail;
const num = _zls.num;
const str = _zls.str;
// @jex-zls:end
pub const Builtins = struct {
    const eq = std.mem.eql;

    const nan = std.math.nan(f64);

    const inf = std.math.inf(f64);

    fn arg(args: []const V, i: usize) V {
        return if (i < args.len)
            args[i]
        else
            .undef;
    }

    fn release(args: []const V) void {
        for (args) |v| v.drop();
    }

    fn size(n: usize) V {
        return num(@floatFromInt(n));
    }

    fn asText(v: V, buf: *[64]u8) []const u8 {
        if (v.isNum() and v.asNum() == 0) return "0";
        return v.text(buf);
    }

    const iter_helpers = "|drop|every|filter|find|flatMap|forEach|map|reduce|some|take|toArray|";

    fn failMethod() noreturn {
        fail("method requires string, array, Map, Set, Date, RegExp, Promise, Buffer or class instance");
    }

    fn inList(comptime list: []const u8, comptime name: []const u8) bool {
        return comptime blk: {
            @setEvalBranchQuota(list.len * 8 + 4000);
            if (name.len == 0) break :blk false;
            var i: usize = 1;
            while (i < list.len) {
                var j = i;
                while (j < list.len and list[j] != '|') : (j += 1) {}
                if (j - i == name.len and eq(u8, list[i..j], name)) break :blk true;
                i = j + 1;
            }

            break :blk false;
        };
    }

    fn hasStringMethod(comptime name: []const u8) bool {
        if (comptime feat.intl and (eq(u8, name, "normalize") or eq(u8, name, "localeCompare"))) {
            return true;
        }

        if (comptime feat.regex and inList("|match|matchAll|search|", name)) return true;
        if (comptime feat.obj_extra and eq(u8, name, "substr")) return true;
        return comptime inList("|at|charAt|charCodeAt|codePointAt|concat|endsWith|includes|indexOf|" ++
            "isWellFormed|lastIndexOf|padEnd|padStart|repeat|replace|replaceAll|" ++
            "slice|split|startsWith|substring|toLocaleLowerCase|toLocaleUpperCase|" ++
            "toLowerCase|toString|toUpperCase|toWellFormed|trim|trimEnd|trimLeft|" ++
            "trimRight|trimStart|valueOf|", name);
    }

    fn hasArrayMethod(comptime name: []const u8) bool {
        if (comptime inList("|at|entries|every|filter|find|findIndex|forEach|includes|indexOf|join|" ++
            "keys|map|pop|push|reduce|slice|some|values|", name))
        {
            return true;
        }

        const arr_ex = "|concat|copyWithin|fill|findLast|findLastIndex|flat|flatMap|" ++
            "lastIndexOf|reduceRight|reverse|shift|sort|splice|toReversed|toSorted|" ++
            "toSpliced|unshift|with|";
        return comptime feat.array_extra and inList(arr_ex, name);
    }

    fn hasDateMethod(comptime name: []const u8) bool {
        if (comptime !feat.date) return false;
        const intl_d = feat.intl and
            inList("|toLocaleDateString|toLocaleString|toLocaleTimeString|", name);
        if (comptime intl_d or inList("|getDay|getTime|getTimezoneOffset|getUTCDay|setTime|toDateString|" ++
            "toISOString|toJSON|toString|toTimeString|toUTCString|valueOf|", name))
        {
            return true;
        }

        const d = "|FullYear|Month|Date|Hours|Minutes|Seconds|Milliseconds|";
        const is_utc = name.len > 6 and
            (std.mem.startsWith(u8, name, "getUTC") or std.mem.startsWith(u8, name, "setUTC")) and
            inList(d, name[6..]);
        const is_loc = name.len > 3 and
            (std.mem.startsWith(u8, name, "get") or std.mem.startsWith(u8, name, "set")) and
            inList(d, name[3..]);
        return comptime is_utc or is_loc;
    }

    fn hasBytesMethod(comptime name: []const u8) bool {
        if (comptime !feat.binary) return false;
        if (comptime inList("|at|compare|copy|entries|equals|fill|includes|indexOf|join|keys|" ++
            "lastIndexOf|set|slice|subarray|swap16|swap32|swap64|toJSON|toString|" ++
            "values|write|", name))
        {
            return true;
        }

        const n = "|Int8|Int16BE|Int16LE|Int32BE|Int32LE|IntBE|IntLE|UInt8|Uint8|UInt16BE|" ++
            "Uint16BE|UInt16LE|Uint16LE|UInt32BE|Uint32BE|UInt32LE|Uint32LE|UIntBE|" ++
            "UintBE|UIntLE|UintLE|FloatBE|FloatLE|DoubleBE|DoubleLE|BigInt64BE|" ++
            "BigInt64LE|BigUInt64BE|BigUint64BE|BigUInt64LE|BigUint64LE|";
        if (comptime name.len > 4 and std.mem.startsWith(u8, name, "read") and inList(n, name[4..])) {
            return true;
        }

        if (comptime name.len > 5 and std.mem.startsWith(u8, name, "write") and inList(n, name[5..])) {
            return true;
        }

        const is_sw = name.len > 5 and
            (std.mem.endsWith(u8, name, "Slice") or std.mem.endsWith(u8, name, "Write"));
        const enc = "|utf8|ascii|latin1|hex|base64|base64url|ucs2|";
        return comptime is_sw and inList(enc, name[0 .. name.len - 5]);
    }

    const col_methods = .{
        .{ .map, true, Collections, "mapMethod", "|clear|delete|entries|forEach|get|has|keys|set|values|" },
        .{
            .set,
            true,
            Collections,
            "setMethod",
            "|add|clear|delete|entries|forEach|has|keys|values|" ++ if (feat.obj_extra)
                "difference|intersection|isDisjointFrom|isSubsetOf|isSupersetOf|symmetricDifference|union|"
            else
                "",
        },
        .{ .weak_map, feat.weak, WeakCollections, "weakMapMethod", "|delete|get|has|set|" },
        .{
            .weak_set,
            feat.weak,
            WeakCollections,
            "weakSetMethod",
            "|add|delete|deref|has|register|unregister|",
        },
        .{ .bigint, feat.bigint, BigIntBuiltin, "method", "|toString|valueOf|" },
        .{ .symbol, feat.symbol, SymbolRuntime, "method", "|toString|valueOf|" },
        .{ .regexp, feat.regex, RegexBuiltin, "method", "|exec|test|toString|" },
        .{ .promise, feat.async_rt, PromiseBuiltin, "method", "|catch|finally|then|" },
        .{ .url, feat.url, UrlBuiltin, "method", "|toJSON|toString|" },
        .{
            .search_params,
            feat.url,
            UrlParamsBuiltin,
            "method",
            "|append|delete|entries|forEach|get|getAll|has|keys|set|sort|toString|values|",
        },
        .{ .text_codec, feat.binary, TextCodecBuiltin, "method", "|decode|encode|encodeInto|" },
        .{ .crypto_hash, feat.crypto, NodeCrypto, "method", "|copy|digest|update|" },
    };

    fn hasCollectionMethod(comptime name: []const u8) bool {
        if (comptime hasArrayMethod(name) or hasDateMethod(name) or hasBytesMethod(name)) {
            return true;
        }

        inline for (col_methods) |sp| if (comptime sp[1] and inList(sp[4], name)) return true;
        const it_a = feat.async_rt and inList("|return|throw|", name);
        const it_o = feat.obj_extra and
            (eq(u8, name, "toString") or eq(u8, name, "valueOf") or inList(iter_helpers, name));
        if (comptime eq(u8, name, "next") or it_a or it_o) {
            return true;
        }

        return comptime if (@hasDecl(NodeDispatch, "hasExtendedMethod"))
            NodeDispatch.hasExtendedMethod(name)
        else
            false;
    }

    const dispatchKey = BuiltinsDispatch.dispatchKey;
    const dispatchEmitterMethod = BuiltinsDispatch.dispatchEmitterMethod;
    const dispatchClassMethod = BuiltinsDispatch.dispatchClassMethod;
    const dispatchDynamicMethod = BuiltinsDispatch.dispatchDynamicMethod;
    const dispatchUserMethod = BuiltinsDispatch.dispatchUserMethod;

    fn method(comptime name: []const u8, base: V, args: []const V) V {
        const has_has_own = comptime eq(u8, name, "hasOwnProperty");
        const has_str = comptime hasStringMethod(name);
        const has_num = comptime inList("|toFixed|toString|", name) or
            (feat.obj_extra and inList("|toExponential|toPrecision|", name)) or
            (feat.intl and eq(u8, name, "toLocaleString"));
        const has_bool = comptime eq(u8, name, "toString");
        const has_fn = comptime feat.obj_extra and inList("|apply|bind|call|toString|", name);
        const has_col = comptime hasCollectionMethod(name);
        if (comptime !has_has_own and !has_str and !has_num and !has_bool and !has_fn and !has_col)
            return @call(.never_inline, dispatchUserMethod, .{ name, base, args });
        const is_dc = base.isCol() and
            (((comptime feat.proxy) and base.asCol().kind == .proxy) or
                base.asCol().kind == .object or base.asCol().props != null or
                base.asCol().class_id != null);
        const may_have_dyn = base.isCall() or is_dc;
        if (may_have_dyn) {
            if (@call(.never_inline, dispatchDynamicMethod, .{ name, base, args })) |res| {
                return res;
            }
        }

        defer base.drop();
        defer release(args);

        if (comptime has_has_own) {
            return Objects.objectHasOwn(&.{ base.read(), arg(args, 0).read() });
        }

        if (comptime has_str) {
            if (base.isStr()) {
                if (comptime feat.intl and eq(u8, name, "normalize"))
                    return IntlBuiltin.stringNormalize(base, args);
                if (comptime feat.intl and eq(u8, name, "localeCompare"))
                    return IntlBuiltin.stringLocaleCompare(base, args);
                return string(name, base, args);
            }
        }

        if (comptime has_num) {
            if (base.isNum()) {
                return if (comptime feat.intl and eq(u8, name, "toLocaleString"))
                    IntlBuiltin.numberToLocaleString(base, args)
                else
                    NumberBuiltin.numberMethod(name, base.asNum(), args);
            }
        }

        if (comptime has_bool) {
            if (base.isBool()) {
                return str(if (base.asBool()) "true" else "false");
            }
        }

        if (comptime has_fn) {
            if (base.isCall()) {
                return FuncProtoOps.method(name, base, args);
            }
        }

        if (comptime has_col) {
            if (base.isCol()) {
                return dispatchCollectionMethod(name, base, args);
            }
        }

        @call(.never_inline, CallableProps.failMethod, .{ name, base });
    }

    const iterate = BuiltinArray.iterate;

    const array = BuiltinArray.array;

    inline fn charCodeAtFast(base: V, idx: V, comptime own_idx: bool) V {
        if (base.isStr() and idx.isNum()) {
            const f = idx.asNum();
            const n = if (std.math.isNan(f)) 0.0 else @trunc(f);
            const s = base.asStr();

            if (n < 0.0 or !std.math.isFinite(n) or n >= @as(f64, @floatFromInt(s.bytes.len))) {
                return num(nan);
            }

            const i: usize = @intFromFloat(n);
            if (comptime @hasDecl(String, "isAsciiValue")) {
                if (String.isAsciiValue(base)) return size(s.bytes[i]);
            }

            if (comptime @hasDecl(String, "charCodeAtUsize")) {
                return if (String.charCodeAtUsize(s, i)) |cu|
                    size(cu)
                else
                    num(nan);
            }

            if (String.isAscii(s)) {
                return size(s.bytes[i]);
            }
        }

        return method("charCodeAt", base.read(), &.{if (own_idx)
            idx
        else
            idx.read()});
    }

    inline fn pushFast(base: V, val: V) V {
        const allow_col = comptime !(@hasDecl(feat, "strict_acyclic") and feat.strict_acyclic);
        if (base.isCol()) {
            const c = base.asCol();
            if (c.kind == .array and (allow_col or !val.isCol()) and !c.is_frozen and c.is_extensible) {
                c.resizeItems(c.items.len + 1);

                c.items[c.items.len - 1] = val;
                c.markHasRef(val);

                return size(c.items.len);
            }
        }

        return method("push", base.read(), &.{val});
    }

    const at = BuiltinsMath.at;

    const callCoreExtra = BuiltinsMath.callCoreExtra;

    const fromUnits = BuiltinsStr.fromUnits;

    const integer = BuiltinsMath.integer;

    const isArray = BuiltinsMath.isArray;

    const isAscii = BuiltinsStr.isAscii;

    const math = BuiltinsMath.math;

    const position = BuiltinsMath.position;

    const regexCall = BuiltinsStr.regexCall;

    const string = BuiltinsStr.string;

    const stringProperty = BuiltinsStr.stringProperty;

    const stringUtf16 = BuiltinsStr.stringUtf16;

    const units = BuiltinsStr.units;
    const call = BuiltinsMath.call;
    const dispatchCollectionMethod = BuiltinsMath.dispatchCollectionMethod;
};
