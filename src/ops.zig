// Unified arithmetic, bitwise and relational operators with comptime-pruned BigInt dispatch.
const Ops = struct {
    fn tryAppendInPlace(a: V, b: V) ?V {
        const left, const right = .{ a.str, b.str };
        if (!use_arc or (left.owner & 1) == 0) return null;
        const base: [*]align(@alignOf(String.Header)) u8 = @ptrFromInt(left.owner & ~@as(usize, 1));
        const hdr: *String.Header = @ptrCast(base);
        const cur = hdr.alloc_len & String.len_mask;
        const total = left.bytes.len + right.bytes.len;
        if (hdr.refs != 1 or cur != left.bytes.len or left.bytes.ptr != base + @sizeOf(String.Header)) return null;
        if (cur > String.slab_caps[String.slab_classes - 1] or total > String.slab_caps[String.slabClass(cur)]) return null;
        @memcpy(base[@sizeOf(String.Header) + cur ..][0..right.bytes.len], right.bytes);
        hdr.raw_hash = 0;
        hdr.alloc_len = total;
        if (report_memory) {
            live_bytes += total - cur;
            peak_bytes = @max(peak_bytes, live_bytes);
        }
        b.drop();
        return .{ .str = .{ .bytes = base[@sizeOf(String.Header)..][0..total], .owner = left.owner } };
    }
    inline fn isBig(v: V) bool {
        return (comptime feat.bigint) and v == .collection and v.collection.kind == .bigint;
    }
    inline fn sub(a: V, b: V) V {
        return if (a == .num and b == .num) num(a.num - b.num) else if ((comptime feat.bigint) and (isBig(a) or isBig(b))) BigIntBuiltin.sub(a, b) else num(a.number() - b.number());
    }
    inline fn mul(a: V, b: V) V {
        return if (a == .num and b == .num) num(a.num * b.num) else if ((comptime feat.bigint) and (isBig(a) or isBig(b))) BigIntBuiltin.mul(a, b) else num(a.number() * b.number());
    }
    inline fn div(a: V, b: V) V {
        return if (a == .num and b == .num) num(a.num / b.num) else if ((comptime feat.bigint) and (isBig(a) or isBig(b))) BigIntBuiltin.div(a, b) else num(a.number() / b.number());
    }
    inline fn rem(a: V, b: V) V {
        return if (a == .num and b == .num) num(@rem(a.num, b.num)) else if ((comptime feat.bigint) and (isBig(a) or isBig(b))) BigIntBuiltin.rem(a, b) else num(@rem(a.number(), b.number()));
    }
    fn pow(a: V, b: V) V {
        return if ((comptime feat.bigint) and (isBig(a) or isBig(b))) BigIntBuiltin.pow(a, b) else powOp(a.number(), b.number());
    }
    fn band(a: V, b: V) V {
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
        return if (a == .num) num(-a.num) else if ((comptime feat.bigint) and isBig(a)) BigIntBuiltin.neg(a) else num(-a.number());
    }
    inline fn pos(a: V) V {
        return if (a == .num) a else if ((comptime feat.bigint) and isBig(a)) BigIntBuiltin.pos(a) else num(a.number());
    }
    fn bnot(a: V) V {
        return if ((comptime feat.bigint) and isBig(a)) BigIntBuiltin.bitNot(a) else num(@floatFromInt(~toInt32(a.number())));
    }
    inline fn lt(a: V, b: V) V {
        return if (a == .num and b == .num) boolean(a.num < b.num) else if ((comptime feat.bigint) and (isBig(a) or isBig(b))) BigIntBuiltin.compare(a, b, .lt) else boolean(a.number() < b.number());
    }
    inline fn le(a: V, b: V) V {
        return if (a == .num and b == .num) boolean(a.num <= b.num) else if ((comptime feat.bigint) and (isBig(a) or isBig(b))) BigIntBuiltin.compare(a, b, .le) else boolean(a.number() <= b.number());
    }
    inline fn gt(a: V, b: V) V {
        return if (a == .num and b == .num) boolean(a.num > b.num) else if ((comptime feat.bigint) and (isBig(a) or isBig(b))) BigIntBuiltin.compare(a, b, .gt) else boolean(a.number() > b.number());
    }
    inline fn ge(a: V, b: V) V {
        return if (a == .num and b == .num) boolean(a.num >= b.num) else if ((comptime feat.bigint) and (isBig(a) or isBig(b))) BigIntBuiltin.compare(a, b, .ge) else boolean(a.number() >= b.number());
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
fn bitShift(comptime op: u2, a: f64, b: f64) V {
    const sh: u5 = @truncate(NumberBuiltin.toUint32(b));
    return num(@floatFromInt(switch (op) {
        0 => toInt32(a) << sh,
        1 => toInt32(a) >> sh,
        else => NumberBuiltin.toUint32(a) >> sh,
    }));
}
fn powOp(x: f64, y: f64) V {
    if (std.math.isNan(y) or (@abs(x) == 1 and std.math.isInf(y))) return num(std.math.nan(f64));
    return num(std.math.pow(f64, x, y));
}
fn plusSlow(a: V, b: V) V {
    @branchHint(.cold);
    if (a != .str and b != .str) {
        if (comptime feat.bigint) if (Ops.isBig(a) or Ops.isBig(b)) return BigIntBuiltin.add(a, b);
        return num(a.number() + b.number());
    }
    defer a.drop();
    defer b.drop();
    if (comptime feat.symbol) if ((a == .collection and a.collection.kind == .symbol) or (b == .collection and b.collection.kind == .symbol))
        return Flow.throwError("TypeError", "Cannot convert a Symbol value to a string");
    var x: [64]u8 = undefined;
    var y: [64]u8 = undefined;
    var owned_a: ?[]u8 = null;
    var owned_b: ?[]u8 = null;
    defer if (owned_a) |oa| allocator.free(oa);
    defer if (owned_b) |ob| allocator.free(ob);
    const sa: []const u8 = if (comptime feat.bigint) (if (Ops.isBig(a)) blk: {
        owned_a = a.collection.data.bigint.?.toDecimalAlloc();
        break :blk owned_a.?;
    } else if (a == .num) NumberBuiltin.fastNumText(a.num, &x) else a.text(&x)) else (if (a == .num) NumberBuiltin.fastNumText(a.num, &x) else a.text(&x));
    const sb: []const u8 = if (comptime feat.bigint) (if (Ops.isBig(b)) blk: {
        owned_b = b.collection.data.bigint.?.toDecimalAlloc();
        break :blk owned_b.?;
    } else if (b == .num) NumberBuiltin.fastNumText(b.num, &y) else b.text(&y)) else (if (b == .num) NumberBuiltin.fastNumText(b.num, &y) else b.text(&y));
    return String.concat(sa, sb);
}
inline fn plus(a: V, b: V) V {
    if (a == .num and b == .num) return num(a.num + b.num);
    if (a == .str and b == .str) return String.concatValues(a, b);
    return @call(.never_inline, plusSlow, .{ a, b });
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
