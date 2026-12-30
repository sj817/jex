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
    fn isError(value: V) V {
        defer value.drop();
        return boolean(value == .collection and value.collection.is_error);
    }
    fn isDomException(value: V) V {
        defer value.drop();
        return boolean(value == .collection and value.collection.is_dom_exception);
    }
    fn isEventTarget(value: V) V {
        defer value.drop();
        return boolean(value == .collection and (value.collection.kind == .event_target or value.collection.kind == .message_port or value.collection.kind == .broadcast_channel or value.collection.kind == .abort_signal or value.collection.kind == .web_socket));
    }
    fn isKind(comptime kind: Collection.Kind, value: V) V {
        defer value.drop();
        if (value != .collection) return boolean(false);
        if (value.collection.kind == kind) return boolean(true);
        if (comptime kind == .event_emitter and feat.events) {
            if (value.collection.kind == .object and value.collection.lookup("\x00ee") != null) return boolean(true);
        }
        return boolean(false);
    }
    fn isEvent(comptime custom_only: bool, value: V) V {
        defer value.drop();
        if (comptime !feat.events) return boolean(false);
        if (value == .collection and value.collection.kind == .web_event)
            return boolean(!custom_only or value.collection.data.web_event.?.is_custom);
        if (!custom_only and value == .collection and value.collection.kind == .object) {
            if (value.collection.lookup("\x00tag")) |t| if (t.* == .str and (std.mem.eql(u8, t.str.bytes, "MessageEvent") or std.mem.eql(u8, t.str.bytes, "CloseEvent"))) return boolean(true);
        }
        return boolean(false);
    }
    fn isTagged(comptime tag_name: []const u8, value: V) V {
        defer value.drop();
        if (comptime feat.http_node) if (NodeHttpAgent.isHttpClassInstance(tag_name, value)) return boolean(true);
        if (value == .collection) {
            const p = if (value.collection.kind == .object) value.collection else value.collection.props;
            if (p) |props| if (props.lookup("\x00tag")) |t| if (t.* == .str and std.mem.eql(u8, t.str.bytes, tag_name)) return boolean(true);
        }
        return boolean(false);
    }
    fn isBufferInstance(value: V) V {
        defer value.drop();
        return boolean((comptime feat.binary) and value == .collection and value.collection.kind == .bytes and value.collection.data.bytes.?.is_buffer);
    }
    fn isTextCodec(comptime is_encoder: bool, value: V) V {
        defer value.drop();
        return boolean((comptime feat.binary) and value == .collection and value.collection.kind == .text_codec and value.collection.data.text_codec.?.mode == (if (is_encoder) TextCodec.Mode.encoder else TextCodec.Mode.decoder));
    }
    fn isBlob(comptime file_only: bool, value: V) V {
        defer value.drop();
        return boolean((comptime feat.binary) and value == .collection and value.collection.kind == .blob and (!file_only or value.collection.data.blob.?.is_file));
    }
    fn isTypedArray(comptime kind: TypedArrayObj.ElemKind, value: V) V {
        defer value.drop();
        return boolean((comptime feat.binary) and value == .collection and value.collection.kind == .typed_array and value.collection.data.typed_array.?.elem_kind == kind);
    }
    fn isStream(comptime role: NodeStreamObj.Role, value: V) V {
        defer value.drop();
        return boolean((comptime feat.streams) and value == .collection and value.collection.kind == .node_stream and value.collection.data.node_stream.?.matchesRole(role));
    }
    fn isWebStream(comptime kind: WebStreamObj.Kind, value: V) V {
        defer value.drop();
        return boolean((comptime feat.streams) and value == .collection and value.collection.kind == .web_stream and value.collection.data.web_stream.?.kind == kind);
    }
    fn isCryptoKey(value: V) V {
        defer value.drop();
        return boolean((comptime feat.crypto_asym) and value == .collection and value.collection.kind == .crypto_key and value.collection.data.crypto_key.?.is_web_key);
    }
    fn isObjectInstance(value: V) V {
        defer value.drop();
        if (value == .callable) return boolean(true);
        if (value != .collection) return boolean(false);
        const k = value.collection.kind;
        return boolean(k != .bigint and k != .symbol);
    }
    fn typeNameBorrowed(value: V) V {
        return str(switch (value) {
            .nil => "object",
            .undef => "undefined",
            .str => "string",
            .boolean => "boolean",
            .num => "number",
            .collection => |obj| blk: {
                if (comptime feat.bigint) if (obj.kind == .bigint) break :blk "bigint";
                if (comptime feat.symbol) if (obj.kind == .symbol) break :blk "symbol";
                if (comptime feat.proxy) if (obj.kind == .proxy) break :blk if (obj.data.proxy.?.is_callable) "function" else "object";
                break :blk if (obj.is_class) "function" else "object";
            },
            .callable => "function",
        });
    }
    fn typeName(value: V) V {
        defer value.drop();
        return typeNameBorrowed(value);
    }
    fn makeNamedError(name: []const u8, message: V) V {
        const text = if (message == .undef) str("") else if (message == .str) message else plus(str(""), message);
        const value = Collection.make(false, &.{ str("name"), str(name), str("message"), text });
        value.collection.is_error = true;
        CallStack.attach(value.collection);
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
    fn report(value: V) void {
        defer value.drop();
        var buf: [64]u8 = undefined;
        if (value == .collection and value.collection.is_error) {
            const name_s: ?[]const u8 = if (value.collection.lookup("name")) |sl|
                (if (sl.* == .str) sl.str.bytes else null)
            else
                LangOps.builtinErrorName(value.collection);
            const message = if (value.collection.lookup("message")) |sl| sl.* else V.undef;
            if (name_s != null and message == .str)
                return std.debug.print("Uncaught {s}: {s}\n", .{ name_s.?, message.str.bytes });
        }
        const text = switch (value) {
            .collection => "[object]",
            .callable => "[function]",
            else => value.text(&buf),
        };
        std.debug.print("Uncaught {s}\n", .{text});
    }
};

fn toInt32(x: f64) i32 {
    return @bitCast(NumberBuiltin.toUint32(x));
}
fn bitNot(x: f64) V {
    return num(@floatFromInt(~toInt32(x)));
}
fn bitAnd(a: f64, b: f64) V {
    return num(@floatFromInt(toInt32(a) & toInt32(b)));
}
fn bitOr(a: f64, b: f64) V {
    return num(@floatFromInt(toInt32(a) | toInt32(b)));
}
fn bitXor(a: f64, b: f64) V {
    return num(@floatFromInt(toInt32(a) ^ toInt32(b)));
}
fn bitShl(a: f64, b: f64) V {
    const shift: u5 = @truncate(NumberBuiltin.toUint32(b));
    return num(@floatFromInt(toInt32(a) << shift));
}
fn bitShr(a: f64, b: f64) V {
    const shift: u5 = @truncate(NumberBuiltin.toUint32(b));
    return num(@floatFromInt(toInt32(a) >> shift));
}
fn bitUshr(a: f64, b: f64) V {
    const shift: u5 = @truncate(NumberBuiltin.toUint32(b));
    return num(@floatFromInt(NumberBuiltin.toUint32(a) >> shift));
}
fn powOp(x: f64, y: f64) V {
    if (std.math.isNan(y) or (@abs(x) == 1 and std.math.isInf(y))) return num(std.math.nan(f64));
    return num(std.math.pow(f64, x, y));
}
fn plus(a: V, b: V) V {
    if (a != .str and b != .str) {
        if (comptime feat.bigint) {
            if ((a == .collection and a.collection.kind == .bigint) or (b == .collection and b.collection.kind == .bigint))
                return BigIntBuiltin.add(a, b);
        }
        return num(a.number() + b.number());
    }
    defer a.drop();
    defer b.drop();
    if (comptime feat.symbol) {
        if ((a == .collection and a.collection.kind == .symbol) or (b == .collection and b.collection.kind == .symbol))
            return Flow.throwError("TypeError", "Cannot convert a Symbol value to a string");
    }
    var x: [64]u8 = undefined;
    var y: [64]u8 = undefined;
    var owned_a: ?[]u8 = null;
    var owned_b: ?[]u8 = null;
    defer if (owned_a) |oa| allocator.free(oa);
    defer if (owned_b) |ob| allocator.free(ob);
    const sa: []const u8 = if (comptime feat.bigint) (if (a == .collection and a.collection.kind == .bigint) blk: {
        owned_a = a.collection.data.bigint.?.toDecimalAlloc();
        break :blk owned_a.?;
    } else if (a == .num and a.num == 0) "0" else a.text(&x)) else (if (a == .num and a.num == 0) "0" else a.text(&x));
    const sb: []const u8 = if (comptime feat.bigint) (if (b == .collection and b.collection.kind == .bigint) blk: {
        owned_b = b.collection.data.bigint.?.toDecimalAlloc();
        break :blk owned_b.?;
    } else if (b == .num and b.num == 0) "0" else b.text(&y)) else (if (b == .num and b.num == 0) "0" else b.text(&y));
    return String.concat(sa, sb);
}
fn log(values: []const V) V {
    var buf: [64]u8 = undefined;
    if (comptime feat.util_web) {
        var d: usize = 0;
        while (d < ConsoleExtra.group_depth) : (d += 1) output.writeAll("  ") catch @panic("stdout");
    }
    for (values, 0..) |v, i| {
        defer v.drop();
        if (i > 0) output.writeByte(' ') catch @panic("stdout");
        if (comptime feat.bigint) if (v == .collection and v.collection.kind == .bigint) {
            const s = v.collection.data.bigint.?.toDecimalAlloc();
            defer allocator.free(s);
            output.writeAll(s) catch @panic("stdout");
            output.writeByte('n') catch @panic("stdout");
            continue;
        };
        if (comptime feat.symbol) if (v == .collection and v.collection.kind == .symbol) {
            const s = v.collection.data.symbol.?.toStringAlloc();
            defer allocator.free(s);
            output.writeAll(s) catch @panic("stdout");
            continue;
        };
        output.writeAll(v.text(&buf)) catch @panic("stdout");
    }
    output.writeByte('\n') catch @panic("stdout");
    output.flush() catch @panic("stdout");
    return .undef;
}
