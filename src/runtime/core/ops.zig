// Unified arithmetic, bitwise and relational operators with comptime-pruned BigInt dispatch.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const feat = _zls.feat;
const BigIntBuiltin = _zls.BigIntBuiltin;
const CallStack = _zls.CallStack;
const Collection = _zls.Collection;
const ConsoleExtra = _zls.ConsoleExtra;
const Flow = _zls.Flow;
const LangOps = _zls.LangOps;
const NodeHttpAgent = _zls.NodeHttpAgent;
const NodeStreamObj = _zls.NodeStreamObj;
const NumberBuiltin = _zls.NumberBuiltin;
const String = _zls.String;
const SymbolRuntime = _zls.SymbolRuntime;
const TextCodec = _zls.TextCodec;
const TypedArrayObj = _zls.TypedArrayObj;
const V = _zls.V;
const WebStreamObj = _zls.WebStreamObj;
const boolean = _zls.boolean;
const num = _zls.num;
const str = _zls.str;
const strLit = _zls.strLit;
var allocator: std.mem.Allocator = undefined;
var output: *std.Io.Writer = undefined;
var pending: ?V = null;
// @jex-zls:end
pub const Ops = struct {
    fn tryAppendInPlace(a: V, b: V) ?V {
        var lhs = a;
        if (!String.tryAppend(&lhs, b.asStr().bytes)) return null;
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
        if (v.isNum()) return v.asNum() != 0 and !std.math.isNan(v.asNum());
        if (t == V.TAG_CONST) return v.bits == V.BITS_TRUE;
        return t != V.TAG_EMPTY_STR;
    }

    noinline fn truthRefSlow(v: V) bool {
        defer v.drop();
        if (v.isStr()) return v.asStr().bytes.len > 0;
        return v.truthy();
    }

    inline fn sub(a: V, b: V) V {
        @setEvalBranchQuota(100_000);
        return if (a.isNum() and b.isNum()) num(a.asNum() - b.asNum()) else if ((comptime feat.bigint) and (isBig(a) or isBig(b))) BigIntBuiltin.sub(a, b) else num(a.number() - b.number());
    }

    inline fn mul(a: V, b: V) V {
        @setEvalBranchQuota(100_000);
        return if (a.isNum() and b.isNum()) num(a.asNum() * b.asNum()) else if ((comptime feat.bigint) and (isBig(a) or isBig(b))) BigIntBuiltin.mul(a, b) else num(a.number() * b.number());
    }

    inline fn div(a: V, b: V) V {
        @setEvalBranchQuota(100_000);
        return if (a.isNum() and b.isNum()) num(a.asNum() / b.asNum()) else if ((comptime feat.bigint) and (isBig(a) or isBig(b))) BigIntBuiltin.div(a, b) else num(a.number() / b.number());
    }

    inline fn rem(a: V, b: V) V {
        @setEvalBranchQuota(100_000);
        return if (a.isNum() and b.isNum()) num(@rem(a.asNum(), b.asNum())) else if ((comptime feat.bigint) and (isBig(a) or isBig(b))) BigIntBuiltin.rem(a, b) else num(@rem(a.number(), b.number()));
    }

    fn pow(a: V, b: V) V {
        return if ((comptime feat.bigint) and (isBig(a) or isBig(b))) BigIntBuiltin.pow(a, b) else powOp(a.number(), b.number());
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

    fn band(a: V, b: V) V {
        if (a.isNum() and b.isNum()) return num(@floatFromInt(toInt32(a.asNum()) & toInt32(b.asNum())));
        return if ((comptime feat.bigint) and (isBig(a) or isBig(b))) BigIntBuiltin.bitAnd(a, b) else num(@floatFromInt(toInt32(a.number()) & toInt32(b.number())));
    }

    fn bor(a: V, b: V) V {
        return if ((comptime feat.bigint) and (isBig(a) or isBig(b))) BigIntBuiltin.bitOr(a, b) else num(@floatFromInt(toInt32(a.number()) | toInt32(b.number())));
    }

    fn bxor(a: V, b: V) V {
        return if ((comptime feat.bigint) and (isBig(a) or isBig(b))) BigIntBuiltin.bitXor(a, b) else num(@floatFromInt(toInt32(a.number()) ^ toInt32(b.number())));
    }

    fn shl(a: V, b: V) V {
        return if ((comptime feat.bigint) and (isBig(a) or isBig(b))) BigIntBuiltin.bitShl(a, b) else bitShift(0, a.number(), b.number());
    }

    fn shr(a: V, b: V) V {
        return if ((comptime feat.bigint) and (isBig(a) or isBig(b))) BigIntBuiltin.bitShr(a, b) else bitShift(1, a.number(), b.number());
    }

    fn ushr(a: V, b: V) V {
        return if ((comptime feat.bigint) and (isBig(a) or isBig(b))) BigIntBuiltin.bitUshr(a, b) else bitShift(2, a.number(), b.number());
    }

    inline fn neg(a: V) V {
        return if (a.isNum()) num(-a.asNum()) else if ((comptime feat.bigint) and isBig(a)) BigIntBuiltin.neg(a) else num(-a.number());
    }

    inline fn pos(a: V) V {
        return if (a.isNum()) a else if ((comptime feat.bigint) and isBig(a)) BigIntBuiltin.pos(a) else num(a.number());
    }

    fn bnot(a: V) V {
        return if ((comptime feat.bigint) and isBig(a)) BigIntBuiltin.bitNot(a) else num(@floatFromInt(~toInt32(a.number())));
    }

    inline fn lt(a: V, b: V) V {
        return if (a.isNum() and b.isNum()) boolean(a.asNum() < b.asNum()) else if ((comptime feat.bigint) and (isBig(a) or isBig(b))) BigIntBuiltin.compare(a, b, .lt) else boolean(a.number() < b.number());
    }

    inline fn le(a: V, b: V) V {
        return if (a.isNum() and b.isNum()) boolean(a.asNum() <= b.asNum()) else if ((comptime feat.bigint) and (isBig(a) or isBig(b))) BigIntBuiltin.compare(a, b, .le) else boolean(a.number() <= b.number());
    }

    inline fn gt(a: V, b: V) V {
        return if (a.isNum() and b.isNum()) boolean(a.asNum() > b.asNum()) else if ((comptime feat.bigint) and (isBig(a) or isBig(b))) BigIntBuiltin.compare(a, b, .gt) else boolean(a.number() > b.number());
    }

    inline fn ge(a: V, b: V) V {
        return if (a.isNum() and b.isNum()) boolean(a.asNum() >= b.asNum()) else if ((comptime feat.bigint) and (isBig(a) or isBig(b))) BigIntBuiltin.compare(a, b, .ge) else boolean(a.number() >= b.number());
    }

    fn isError(value: V) V {
        defer value.drop();
        return boolean(value.isCol() and value.asCol().is_error);
    }

    fn isDomException(value: V) V {
        defer value.drop();
        return boolean(value.isCol() and value.asCol().is_dom_exception);
    }

    fn isEventTarget(value: V) V {
        defer value.drop();
        return boolean(value.isCol() and (value.asCol().kind == .event_target or value.asCol().kind == .message_port or value.asCol().kind == .broadcast_channel or value.asCol().kind == .abort_signal or value.asCol().kind == .web_socket));
    }

    fn isKind(comptime kind: Collection.Kind, value: V) V {
        defer value.drop();
        if (!value.isCol()) return boolean(false);
        if (value.asCol().kind == kind) return boolean(true);
        if (comptime kind == .event_emitter and feat.events) {
            if (value.asCol().kind == .object and value.asCol().lookup("\x00ee") != null) {
                return boolean(true);
            }
        }
        return boolean(false);
    }

    fn isEvent(comptime custom_only: bool, value: V) V {
        defer value.drop();
        if (comptime !feat.events) return boolean(false);
        if (value.isCol() and value.asCol().kind == .web_event)
            return boolean(!custom_only or value.asCol().data.web_event.?.is_custom);
        if (!custom_only and value.isCol() and value.asCol().kind == .object) {
            if (value.asCol().lookup("\x00tag")) |t| {
                if (t.isStr() and (std.mem.eql(u8, t.asStr().bytes, "MessageEvent") or std.mem.eql(u8, t.asStr().bytes, "CloseEvent"))) {
                    return boolean(true);
                }
            }
        }
        return boolean(false);
    }

    fn isTagged(comptime tag_name: []const u8, value: V) V {
        defer value.drop();
        if (comptime feat.http_node) {
            if (NodeHttpAgent.isHttpClassInstance(tag_name, value)) return boolean(true);
        }
        if (value.isCol()) {
            const p = if (value.asCol().kind == .object) value.asCol() else value.asCol().props;
            if (p) |props| {
                if (props.lookup("\x00tag")) |t| {
                    if (t.isStr() and std.mem.eql(u8, t.asStr().bytes, tag_name)) {
                        return boolean(true);
                    }
                }
            }
        }
        return boolean(false);
    }

    fn isBufferInstance(value: V) V {
        defer value.drop();
        return boolean((comptime feat.binary) and value.isCol() and value.asCol().kind == .bytes and value.asCol().data.bytes.?.is_buffer);
    }

    fn isTextCodec(comptime is_encoder: bool, value: V) V {
        defer value.drop();
        return boolean((comptime feat.binary) and value.isCol() and value.asCol().kind == .text_codec and value.asCol().data.text_codec.?.mode == (if (is_encoder) TextCodec.Mode.encoder else TextCodec.Mode.decoder));
    }

    fn isBlob(comptime file_only: bool, value: V) V {
        defer value.drop();
        return boolean((comptime feat.binary) and value.isCol() and value.asCol().kind == .blob and (!file_only or value.asCol().data.blob.?.is_file));
    }

    fn isTypedArray(comptime kind: TypedArrayObj.ElemKind, value: V) V {
        defer value.drop();
        return boolean((comptime feat.binary) and value.isCol() and value.asCol().kind == .typed_array and value.asCol().data.typed_array.?.elem_kind == kind);
    }

    fn isStream(comptime role: NodeStreamObj.Role, value: V) V {
        defer value.drop();
        return boolean((comptime feat.streams) and value.isCol() and value.asCol().kind == .node_stream and value.asCol().data.node_stream.?.matchesRole(role));
    }

    fn isWebStream(comptime kind: WebStreamObj.Kind, value: V) V {
        defer value.drop();
        return boolean((comptime feat.streams) and value.isCol() and value.asCol().kind == .web_stream and value.asCol().data.web_stream.?.kind == kind);
    }

    fn isCryptoKey(value: V) V {
        defer value.drop();
        return boolean((comptime feat.crypto_asym) and value.isCol() and value.asCol().kind == .crypto_key and value.asCol().data.crypto_key.?.is_web_key);
    }

    fn isObjectInstance(value: V) V {
        defer value.drop();
        if (value.isCall()) return boolean(true);
        if (!value.isCol()) return boolean(false);
        const k = value.asCol().kind;
        return boolean(k != .bigint and k != .symbol);
    }

    fn typeNameBorrowed(value: V) V {
        return switch (value.view()) {
            .nil => strLit("object"),
            .undef => strLit("undefined"),
            .str => strLit("string"),
            .boolean => strLit("boolean"),
            .num => strLit("number"),
            .collection => |obj| blk: {
                if (comptime feat.bigint) {
                    if (obj.kind == .bigint) break :blk strLit("bigint");
                }
                if (comptime feat.symbol) {
                    if (obj.kind == .symbol) break :blk strLit("symbol");
                }
                if (comptime feat.proxy) {
                    if (obj.kind == .proxy) {
                        break :blk if (obj.data.proxy.?.is_callable) strLit("function") else strLit("object");
                    }
                }
                break :blk if (obj.is_class) strLit("function") else strLit("object");
            },
            .callable => strLit("function"),
        };
    }

    fn typeName(value: V) V {
        defer value.drop();
        return typeNameBorrowed(value);
    }

    fn makeNamedError(name: []const u8, message: V) V {
        const text = if (message.isUndef()) strLit("") else if (message.isStr()) message else plus(strLit(""), message);
        const value = Collection.make(false, &.{ strLit("name"), str(name), strLit("message"), text });
        value.asCol().is_error = true;
        CallStack.attach(value.asCol());
        return value;
    }

    fn makeError(message: V) V {
        return makeNamedError("Error", message);
    }

    fn throwError(name: []const u8, msg: []const u8) V {
        const e = makeNamedError(name, str(msg));
        if (pending == null) pending = e else e.drop();
        return .undef;
    }

    pub fn colToStringAlloc(v: V, depth: usize) ?[]u8 {
        if (depth > 16 or !v.isCol()) return null;
        const c = v.asCol();
        if (c.is_error) {
            const name_s: []const u8 = if (c.lookup("name")) |sl| (if (sl.isStr()) sl.asStr().bytes else "") else (LangOps.builtinErrorName(c) orelse "Error");
            const msg_v: V = if (c.lookup("message")) |sl| sl.* else V.undef;
            var mbuf: [64]u8 = undefined;
            const msg_s: []const u8 = if (msg_v.isUndef()) "" else msg_v.text(&mbuf);
            if (name_s.len == 0) return allocator.dupe(u8, msg_s) catch null;
            if (msg_s.len == 0) return allocator.dupe(u8, name_s) catch null;
            return std.fmt.allocPrint(allocator, "{s}: {s}", .{ name_s, msg_s }) catch null;
        }
        if (comptime feat.regex) {
            if (c.kind == .regexp) return if (c.data.regex) |re| std.fmt.allocPrint(allocator, "/{s}/{s}", .{ re.source, re.flags_str }) catch null else null;
        }
        if (c.kind == .array) {
            var out: std.ArrayList(u8) = .empty;
            defer out.deinit(allocator);
            for (c.items, 0..) |sl, i| {
                if (i > 0) out.append(allocator, ',') catch return null;
                const el = sl.read();
                defer el.drop();
                if (el.isNil() or el.isUndef()) continue;
                if (el.isCol()) {
                    if (colToStringAlloc(el, depth + 1)) |nested| {
                        defer allocator.free(nested);
                        out.appendSlice(allocator, nested) catch return null;
                    } else out.appendSlice(allocator, "[object Object]") catch return null;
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
        if (depth > 16 or !v.isCol()) return std.math.nan(f64);
        const c = v.asCol();
        if (c.kind == .date) return c.data.time_ms;
        if (c.kind == .array) {
            if (c.items.len == 0) return 0;
            if (c.items.len == 1) {
                const el = c.items[0].read();
                defer el.drop();
                if (el.isNil() or el.isUndef()) return 0;
                if (el.isCol()) return colToNumberDepth(el, depth + 1);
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
                        if (pending != null) return std.math.nan(f64);
                        if (!pv.isCol() and !pv.isCall()) return NumberBuiltin.toNumber(pv);
                        _ = Flow.throwError("TypeError", "Cannot convert object to primitive value");
                        return std.math.nan(f64);
                    }
                }
            }
            if (comptime feat.async_rt) {
                if (c.lookup("\x00timer_id")) |id_sl| return if (id_sl.*.isNum()) id_sl.asNum() else std.math.nan(f64);
            }
        }
        return std.math.nan(f64);
    }

    fn report(value: V) void {
        defer value.drop();
        var buf: [64]u8 = undefined;
        if (value.isCol() and value.asCol().is_error) {
            const name_s: ?[]const u8 = if (value.asCol().lookup("name")) |sl|
                (if (sl.isStr()) sl.asStr().bytes else null)
            else
                LangOps.builtinErrorName(value.asCol());
            const message = if (value.asCol().lookup("message")) |sl| sl.* else V.undef;
            if (name_s != null and message.isStr())
                return std.debug.print("Uncaught {s}: {s}\n", .{ name_s.?, message.asStr().bytes });
        }
        const text = switch (value.view()) {
            .collection => "[object]",
            .callable => "[function]",
            else => value.text(&buf),
        };
        std.debug.print("Uncaught {s}\n", .{text});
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
            if (Ops.isBig(a) or Ops.isBig(b)) return BigIntBuiltin.add(a, b);
        }
        return num(a.number() + b.number());
    }
    defer a.drop();
    defer b.drop();
    if (comptime feat.symbol)
        if ((a.isCol() and a.asCol().kind == .symbol) or (b.isCol() and b.asCol().kind == .symbol))
            return Flow.throwError("TypeError", "Cannot convert a Symbol value to a string");
    var x: [64]u8 = undefined;
    var y: [64]u8 = undefined;
    var owned_a: ?[]u8 = null;
    var owned_b: ?[]u8 = null;
    defer if (owned_a) |oa| allocator.free(oa);
    defer if (owned_b) |ob| allocator.free(ob);
    const sa: []const u8 = if (Ops.isBig(a)) blk: {
        owned_a = if (comptime feat.bigint) a.asCol().data.bigint.?.toDecimalAlloc() else unreachable;
        break :blk owned_a.?;
    } else if (a.isCol()) blk: {
        owned_a = Ops.colToStringAlloc(a, 0);
        break :blk owned_a orelse a.text(&x);
    } else if (a.isNum()) NumberBuiltin.fastNumText(a.asNum(), &x) else a.text(&x);
    const sb: []const u8 = if (Ops.isBig(b)) blk: {
        owned_b = if (comptime feat.bigint) b.asCol().data.bigint.?.toDecimalAlloc() else unreachable;
        break :blk owned_b.?;
    } else if (b.isCol()) blk: {
        owned_b = Ops.colToStringAlloc(b, 0);
        break :blk owned_b orelse b.text(&y);
    } else if (b.isNum()) NumberBuiltin.fastNumText(b.asNum(), &y) else b.text(&y);
    return String.concat(sa, sb);
}

pub inline fn plus(a: V, b: V) V {
    @setEvalBranchQuota(100_000);
    if (a.isNum() and b.isNum()) return num(a.asNum() + b.asNum());
    if (a.isStr() and b.isStr()) return String.concatValues(a, b);
    return @call(.never_inline, plusSlow, .{ a, b });
}

pub fn log(values: []const V) V {
    var buf: [64]u8 = undefined;
    if (comptime feat.util_web) {
        var d: usize = 0;
        while (d < ConsoleExtra.group_depth) : (d += 1) output.writeAll("  ") catch @panic("stdout");
    }
    for (values, 0..) |v, i| {
        defer v.drop();
        if (i > 0) output.writeByte(' ') catch @panic("stdout");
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
