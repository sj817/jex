// Native node:util and node:assert / node:assert/strict runtime built-ins.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const feat = _zls.feat;
const Builtins = _zls.Builtins;
const ByteView = _zls.ByteView;
const Callable = _zls.Callable;
const Class = _zls.Class;
const Collection = _zls.Collection;
const DateBuiltin = _zls.DateBuiltin;
const Flow = _zls.Flow;
const Frame = _zls.Frame;
const JsonBuiltin = _zls.JsonBuiltin;
const MapTable = _zls.MapTable;
const NodeUtilTypesExtra = _zls.NodeUtilTypesExtra;
const NumberBuiltin = _zls.NumberBuiltin;
const Objects = _zls.Objects;
const PromiseBuiltin = _zls.PromiseBuiltin;
const PromiseComb = _zls.PromiseComb;
const RegexBuiltin = _zls.RegexBuiltin;
const RegexObject = _zls.RegexObject;
const RegexVm = _zls.RegexVm;
const RtHelpers = _zls.RtHelpers;
const ShapeTable = _zls.ShapeTable;
const String = _zls.String;
const V = _zls.V;
const boolean = _zls.boolean;
const fail = _zls.fail;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var pending: ?V = null;
// @jex-zls:end
pub const NodeUtil = struct {
    const eq = std.mem.eql;
    const Pair = struct { a: u64, b: u64 };

    fn push(out: *std.ArrayList(u8), s: []const u8) void {
        out.appendSlice(allocator, s) catch @panic("out of memory");
    }
    fn pushCh(out: *std.ArrayList(u8), c: u8) void {
        out.append(allocator, c) catch @panic("out of memory");
    }
    fn pushDrop(out: *std.ArrayList(u8), v: V) void {
        defer v.drop();
        push(out, v.asStr().bytes);
    }
    fn pushFmt(out: *std.ArrayList(u8), comptime fmt_s: []const u8, vals: anytype) void {
        var buf: [64]u8 = undefined;
        push(out, std.fmt.bufPrint(&buf, fmt_s, vals) catch unreachable);
    }
    fn typeErr(msg: []const u8) V {
        return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", msg);
    }
    fn loosePrimEq(a: V, b: V) bool {
        if (std.meta.activeTag(a.view()) == std.meta.activeTag(b.view())) return switch (a.view()) {
            .nil, .undef => true,
            .num => |n| n == b.asNum(),
            .boolean => |x| x == b.asBool(),
            .str => |s| eq(u8, s.bytes, b.asStr().bytes),
            .callable => V.same(a, b),
            .collection => a.asCol().id == b.asCol().id,
        };
        if ((a.isNil() and b.isUndef()) or (a.isUndef() and b.isNil())) return true;
        if ((!a.isNum() and !a.isBool() and !a.isStr()) or (!b.isNum() and !b.isBool() and !b.isStr())) return false;
        return NumberBuiltin.toNumber(a) == NumberBuiltin.toNumber(b);
    }
    fn deepEqTable(ta: *const MapTable, tb: *const MapTable, is_set: bool, strict: bool, seen: *std.ArrayList(Pair)) bool {
        if (ta.count != tb.count) return false;
        const matched = allocator.alloc(bool, tb.entries.items.len) catch @panic("out of memory");
        defer allocator.free(matched);
        @memset(matched, false);
        outer: for (ta.entries.items) |ra| {
            if (!ra.active) continue;
            if (strict and !ra.key.isCol()) {
                const idx = tb.index.get(ra.key) orelse return false;
                if (matched[idx] or (!is_set and !deepEqInner(ra.value, tb.entries.items[idx].value, strict, seen))) return false;
                matched[idx] = true;
                continue;
            }
            for (tb.entries.items, 0..) |rb, j| {
                if (!rb.active or matched[j] or !deepEqInner(ra.key, rb.key, strict, seen)) continue;
                if (!is_set and !deepEqInner(ra.value, rb.value, strict, seen)) continue;
                matched[j] = true;
                continue :outer;
            }
            return false;
        }
        return true;
    }
    fn deepEqInner(a: V, b: V, strict: bool, seen: *std.ArrayList(Pair)) bool {
        if (!a.isCol() or !b.isCol()) return if (strict) V.sameValue(a, b) else loosePrimEq(a, b);
        const ca = a.asCol();
        const cb = b.asCol();
        if (ca.id == cb.id or ca.kind != cb.kind) return ca.id == cb.id;
        for (seen.items) |pair| if (pair.a == ca.id and pair.b == cb.id) return true;
        seen.append(allocator, .{ .a = ca.id, .b = cb.id }) catch @panic("out of memory");
        defer _ = seen.pop();
        return switch (ca.kind) {
            .array => blk: {
                if (ca.items.len != cb.items.len) break :blk false;
                for (ca.items, cb.items) |x, y| if (!deepEqInner(x, y, strict, seen)) break :blk false;
                break :blk true;
            },
            .object => blk: {
                if (ca.is_error != cb.is_error or ca.is_class != cb.is_class) break :blk false;
                if (strict and ca.class_id != cb.class_id) break :blk false;
                const na = if (ca.isDense()) ca.items.len else ca.items.len / 2;
                const nb = if (cb.isDense()) cb.items.len else cb.items.len / 2;
                if (na != nb) break :blk false;
                if (ca.isDense()) {
                    var kbuf: [ShapeTable.max_dense_props]V = undefined;
                    const n = ShapeTable.fillKeys(ca.shape_id, kbuf[0..ca.items.len]);
                    for (0..n) |i| {
                        const slot = cb.lookup(kbuf[i].asStr().bytes) orelse break :blk false;
                        if (!deepEqInner(ca.items[i], slot.*, strict, seen)) break :blk false;
                    }
                    break :blk true;
                }
                var i: usize = 0;
                while (i < ca.items.len) : (i += 2) {
                    const slot = if (ca.items[i].isStr())
                        cb.lookup(ca.items[i].asStr().bytes)
                    else if (comptime feat.symbol)
                        (if (ca.items[i].isCol() and ca.items[i].asCol().kind == .symbol) cb.lookupSymbol(ca.items[i].asCol().data.symbol.?.id) else null)
                    else
                        null;
                    const dest = slot orelse break :blk false;
                    if (!deepEqInner(ca.items[i + 1], dest.*, strict, seen)) break :blk false;
                }
                break :blk true;
            },
            .bigint => if (comptime feat.bigint) ca.data.bigint.?.eql(cb.data.bigint.?) else false,
            .symbol => if (comptime feat.symbol) ca.data.symbol.?.id == cb.data.symbol.?.id else false,
            .date => if (strict) V.sameValue(num(ca.data.time_ms), num(cb.data.time_ms)) else (std.math.isNan(ca.data.time_ms) and std.math.isNan(cb.data.time_ms)) or ca.data.time_ms == cb.data.time_ms,
            .regexp => if (comptime feat.regex) eq(u8, ca.data.regex.?.source, cb.data.regex.?.source) and eq(u8, ca.data.regex.?.flags_str, cb.data.regex.?.flags_str) else false,
            .bytes => (!strict or ca.data.bytes.?.is_buffer == cb.data.bytes.?.is_buffer) and eq(u8, ca.data.bytes.?.slice(), cb.data.bytes.?.slice()),
            .typed_array => ca.data.typed_array.?.elem_kind == cb.data.typed_array.?.elem_kind and eq(u8, ca.data.typed_array.?.byteSlice(), cb.data.typed_array.?.byteSlice()),
            .array_buffer => eq(u8, ca.data.array_buffer.?.sliceBytes(), cb.data.array_buffer.?.sliceBytes()),
            .data_view => eq(u8, ca.data.data_view.?.slice(), cb.data.data_view.?.slice()),
            .map, .set => deepEqTable(ca.data.table.?, cb.data.table.?, ca.kind == .set, strict, seen),
            .url => if (comptime feat.url) blk: {
                const ha = ca.data.url.?.formatHref();
                const hb = cb.data.url.?.formatHref();
                defer allocator.free(ha);
                defer allocator.free(hb);
                break :blk eq(u8, ha, hb);
            } else false,
            else => false,
        };
    }
    fn deepEqual(a: V, b: V, strict: bool) bool {
        var seen: std.ArrayList(Pair) = .empty;
        defer seen.deinit(allocator);
        return deepEqInner(a, b, strict, &seen);
    }
    fn isDeepStrictEqual(args: []const V) V {
        defer Builtins.release(args);
        return boolean(deepEqual(Builtins.arg(args, 0), Builtins.arg(args, 1), true));
    }
    fn isIdentKey(k: []const u8) bool {
        if (k.len == 0 or (!std.ascii.isAlphabetic(k[0]) and k[0] != '_' and k[0] != '$')) return false;
        for (k[1..]) |c| if (!std.ascii.isAlphanumeric(c) and c != '_' and c != '$') return false;
        return true;
    }
    fn appendQuoted(out: *std.ArrayList(u8), s: []const u8) void {
        pushCh(out, '\'');
        for (s) |c| switch (c) {
            '\\' => push(out, "\\\\"),
            '\'' => push(out, "\\'"),
            '\n' => push(out, "\\n"),
            '\r' => push(out, "\\r"),
            '\t' => push(out, "\\t"),
            else => pushCh(out, c),
        };
        pushCh(out, '\'');
    }
    fn formatBytes(bv: *const ByteView, out: *std.ArrayList(u8)) void {
        const s = bv.slice();
        const lim = @min(s.len, if (bv.is_buffer) @as(usize, 50) else 100);
        if (bv.is_buffer) {
            push(out, "<Buffer");
            for (s[0..lim]) |b| pushFmt(out, " {x:0>2}", .{b});
            if (s.len > lim) pushFmt(out, " ... {d} more bytes", .{s.len - lim});
            return pushCh(out, '>');
        }
        pushFmt(out, "Uint8Array({d}) [", .{s.len});
        for (s[0..lim], 0..) |b, i| {
            push(out, if (i == 0) " " else ", ");
            pushFmt(out, "{d}", .{b});
        }
        if (s.len > lim) pushFmt(out, ", ... {d} more items", .{s.len - lim});
        push(out, if (s.len > 0) " ]" else "]");
    }
    fn formatMapOrSet(c: *Collection, out: *std.ArrayList(u8), depth: usize, stack: *std.ArrayList(u64)) void {
        const is_map = c.kind == .map;
        if (depth > 4) return push(out, if (is_map) "[Map]" else "[Set]");
        stack.append(allocator, c.id) catch @panic("out of memory");
        defer _ = stack.pop();
        const table = c.data.table.?;
        pushFmt(out, "{s}({d}) {{", .{ if (is_map) "Map" else "Set", table.count });
        var idx: usize = 0;
        for (table.entries.items) |row| {
            if (!row.active) continue;
            push(out, if (idx == 0) " " else ", ");
            formatValue(row.key, out, depth + 1, stack, true);
            if (is_map) {
                push(out, " => ");
                formatValue(row.value, out, depth + 1, stack, true);
            }
            idx += 1;
        }
        push(out, if (table.count > 0) " }" else "}");
    }
    fn formatCollection(c: *Collection, out: *std.ArrayList(u8), depth: usize, stack: *std.ArrayList(u64)) void {
        for (stack.items) |id| if (id == c.id) return push(out, "[Circular]");
        switch (c.kind) {
            .bigint => if (comptime feat.bigint) {
                const s = c.data.bigint.?.toDecimalAlloc();
                defer allocator.free(s);
                push(out, s);
                pushCh(out, 'n');
            },
            .symbol => if (comptime feat.symbol) {
                const s = c.data.symbol.?.toStringAlloc();
                defer allocator.free(s);
                push(out, s);
            },
            .date => if (comptime feat.date) (if (std.math.isFinite(c.data.time_ms)) pushDrop(out, DateBuiltin.formatIso(c.data.time_ms)) else push(out, "Invalid Date")) else push(out, "[Date]"),
            .regexp => if (comptime feat.regex) pushDrop(out, RegexBuiltin.formatRegex(c.data.regex.?)) else push(out, "[RegExp]"),
            .bytes => formatBytes(c.data.bytes.?, out),
            .url => if (comptime feat.url) {
                const href = c.data.url.?.formatHref();
                defer allocator.free(href);
                push(out, href);
            } else push(out, "[URL]"),
            .promise => push(out, "Promise { ... }"),
            .map, .set => formatMapOrSet(c, out, depth, stack),
            .object => {
                if (c.is_class) return push(out, "[class]");
                if (c.is_error) if (c.lookup("name")) |ns| if (ns.*.isStr()) {
                    push(out, ns.*.asStr().bytes);
                    if (c.lookup("message")) |ms| if (ms.*.isStr() and ms.*.asStr().bytes.len > 0) pushFmt(out, ": {s}", .{ms.*.asStr().bytes});
                    return;
                };
                if (depth > 4) return push(out, "[Object]");
                if (c.items.len == 0) return push(out, "{}");
                stack.append(allocator, c.id) catch @panic("out of memory");
                defer _ = stack.pop();
                var pbuf: [ShapeTable.max_dense_props * 2]V = undefined;
                const pairs: []const V = if (c.isDense()) blk: {
                    var kbuf: [ShapeTable.max_dense_props]V = undefined;
                    const n = ShapeTable.fillKeys(c.shape_id, kbuf[0..c.items.len]);
                    for (0..n) |j| {
                        pbuf[j * 2] = kbuf[j];
                        pbuf[j * 2 + 1] = c.items[j];
                    }
                    break :blk pbuf[0 .. n * 2];
                } else c.items;
                const order = Objects.ownIndices(pairs);
                defer allocator.free(order);
                for (order, 0..) |pos, i| {
                    push(out, if (i == 0) "{ " else ", ");
                    const k = pairs[pos].asStr().bytes;
                    if (isIdentKey(k)) push(out, k) else appendQuoted(out, k);
                    push(out, ": ");
                    formatValue(pairs[pos + 1], out, depth + 1, stack, true);
                }
                push(out, " }");
            },
            .array => {
                if (depth > 4) return push(out, "[Array]");
                if (c.items.len == 0) return push(out, "[]");
                stack.append(allocator, c.id) catch @panic("out of memory");
                defer _ = stack.pop();
                for (c.items, 0..) |item, i| {
                    push(out, if (i == 0) "[ " else ", ");
                    formatValue(item, out, depth + 1, stack, true);
                }
                push(out, " ]");
            },
            else => push(out, "[Object]"),
        }
    }
    fn formatValue(v: V, out: *std.ArrayList(u8), depth: usize, stack: *std.ArrayList(u64), quote_str: bool) void {
        var buf: [64]u8 = undefined;
        switch (v.view()) {
            .undef => push(out, "undefined"),
            .nil => push(out, "null"),
            .boolean => |b| push(out, if (b) "true" else "false"),
            .num => push(out, v.text(&buf)),
            .str => |s| if (quote_str) appendQuoted(out, s.bytes) else push(out, s.bytes),
            .callable => push(out, "[Function]"),
            .collection => |c| formatCollection(c, out, depth, stack),
        }
    }
    fn inspectToString(v: V, quote_str: bool) V {
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(allocator);
        var stack: std.ArrayList(u64) = .empty;
        defer stack.deinit(allocator);
        formatValue(v, &out, 0, &stack, quote_str);
        return String.adopt(out.toOwnedSlice(allocator) catch @panic("out of memory"));
    }
    fn format(args: []const V) V {
        defer Builtins.release(args);
        if (args.len == 0) return str("");
        if (args.len == 1 and args[0].isStr()) return args[0].read();
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(allocator);
        var stack: std.ArrayList(u64) = .empty;
        defer stack.deinit(allocator);
        var next_arg: usize = 0;
        var buf: [64]u8 = undefined;
        if (args[0].isStr()) {
            next_arg = 1;
            const fmt = args[0].asStr().bytes;
            var i: usize = 0;
            while (i < fmt.len) {
                if (fmt[i] == '%' and i + 1 < fmt.len) {
                    const sp = fmt[i + 1];
                    if (sp == '%' or (next_arg < args.len and std.mem.indexOfScalar(u8, "sdifjoO", sp) != null)) {
                        const val = if (sp == '%') V.undef else args[next_arg];
                        switch (sp) {
                            '%' => pushCh(&out, '%'),
                            's' => formatValue(val, &out, 0, &stack, false),
                            'o', 'O' => formatValue(val, &out, 0, &stack, true),
                            'd' => push(&out, if (val.isCall() or (val.isCol() and val.asCol().kind != .date)) "NaN" else num(NumberBuiltin.toNumber(val)).text(&buf)),
                            'i' => push(&out, if (val.isCall() or val.isCol()) "NaN" else NumberBuiltin.parseInt(&.{ val.read(), num(10) }).text(&buf)),
                            'f' => push(&out, if (val.isCall() or val.isCol()) "NaN" else NumberBuiltin.parseFloat(&.{val.read()}).text(&buf)),
                            'j' => {
                                const res = JsonBuiltin.stringify(&.{val.read()});
                                defer res.drop();
                                if (pending != null) {
                                    Flow.caught().drop();
                                    push(&out, "[Circular]");
                                } else push(&out, if (res.isStr()) res.asStr().bytes else "undefined");
                            },
                            else => unreachable,
                        }
                        if (sp != '%') next_arg += 1;
                        i += 2;
                        continue;
                    }
                }
                pushCh(&out, fmt[i]);
                i += 1;
            }
        }
        while (next_arg < args.len) : (next_arg += 1) {
            if (next_arg > 0) pushCh(&out, ' ');
            formatValue(args[next_arg], &out, 0, &stack, false);
        }
        return String.adopt(out.toOwnedSlice(allocator) catch @panic("out of memory"));
    }
    fn inspect(args: []const V) V {
        defer Builtins.release(args);
        return inspectToString(Builtins.arg(args, 0), true);
    }
    fn stripVT(args: []const V) V {
        defer Builtins.release(args);
        const v = Builtins.arg(args, 0);
        if (!v.isStr()) return typeErr("The \"str\" argument must be of type string");
        const s = v.asStr().bytes;
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(allocator);
        var i: usize = 0;
        while (i < s.len) {
            if (s[i] == 0x1B and i + 1 < s.len) {
                const next = s[i + 1];
                if (std.mem.indexOfScalar(u8, "]PX^_", next) != null) {
                    var j = i + 2;
                    while (j < s.len) : (j += 1) {
                        if (next == ']' and s[j] == 0x07) {
                            i = j + 1;
                            break;
                        }
                        if (s[j] == 0x1B and j + 1 < s.len and s[j + 1] == '\\') {
                            i = j + 2;
                            break;
                        }
                    }
                    if (j < s.len) continue;
                } else {
                    var j = if (next == '[') i + 2 else i + 1;
                    if (next == '[') while (j < s.len and s[j] >= 0x30 and s[j] <= 0x3F) : (j += 1) {};
                    while (j < s.len and s[j] >= 0x20 and s[j] <= 0x2F) : (j += 1) {}
                    if (j < s.len and s[j] >= (if (next == '[') @as(u8, 0x40) else 0x30) and s[j] <= 0x7E) {
                        i = j + 1;
                        continue;
                    }
                }
            }
            pushCh(&out, s[i]);
            i += 1;
        }
        return String.adopt(out.toOwnedSlice(allocator) catch @panic("out of memory"));
    }
    fn promisifyCb(frame: Frame) V {
        defer frame.releaseExtra(2);
        const err = Builtins.arg(frame.args, 0);
        const val = Builtins.arg(frame.args, 1);
        if (!err.isNil() and !err.isUndef()) {
            val.drop();
            PromiseBuiltin.rejectPromise(frame.env[0].asCol(), err);
        } else PromiseBuiltin.resolvePromise(frame.env[0].asCol(), val);
        return .undef;
    }
    fn promisifyWrapper(frame: Frame) V {
        const p = Collection.makePromise();
        const call_args = allocator.alloc(V, frame.args.len + 1) catch @panic("out of memory");
        defer allocator.free(call_args);
        @memcpy(call_args[0..frame.args.len], frame.args);
        call_args[frame.args.len] = Callable.make(promisifyCb, 2, 0, &.{p.read()});
        frame.env[0].asCall().call(call_args).drop();
        if (pending != null) PromiseBuiltin.rejectPromise(p.asCol(), Flow.caught());
        return p;
    }
    fn promisify(args: []const V) V {
        if (!use_arc) fail("util.promisify requires ARC");
        defer Builtins.release(args);
        const orig = Builtins.arg(args, 0);
        return if (!orig.isCall()) typeErr("The \"original\" argument must be of type function") else Callable.make(promisifyWrapper, 64, 0, &.{orig.read()});
    }
    fn callbackifyDone(frame: Frame) V {
        defer frame.releaseExtra(1);
        const v = Builtins.arg(frame.args, 0);
        if (frame.env[1].asBool()) frame.env[0].asCall().call(&.{ V.nil, v }).drop() else frame.env[0].asCall().call(&.{v}).drop();
        return .undef;
    }
    fn callbackifyWrapper(frame: Frame) V {
        if (frame.args.len == 0 or !frame.args[frame.args.len - 1].isCall()) {
            Builtins.release(frame.args);
            return typeErr("The last argument must be of type function");
        }
        const cb = frame.args[frame.args.len - 1];
        defer cb.drop();
        const res = Flow.checked(frame.env[0].asCall().call(frame.args[0 .. frame.args.len - 1])) orelse return .undef;
        const p = PromiseComb.resolve(&.{res});
        defer p.drop();
        PromiseBuiltin.attachReaction(p.asCol(), .{ .on_fulfilled = Callable.make(callbackifyDone, 1, 0, &.{ cb.read(), boolean(true) }), .on_rejected = Callable.make(callbackifyDone, 1, 0, &.{ cb.read(), boolean(false) }) });
        return .undef;
    }
    fn callbackify(args: []const V) V {
        if (!use_arc) fail("util.callbackify requires ARC");
        defer Builtins.release(args);
        const orig = Builtins.arg(args, 0);
        return if (!orig.isCall()) typeErr("The \"original\" argument must be of type function") else Callable.make(callbackifyWrapper, 64, 0, &.{orig.read()});
    }
    fn typeCheck(comptime name: []const u8, args: []const V) V {
        defer Builtins.release(args);
        const v = Builtins.arg(args, 0);
        if (NodeUtilTypesExtra.checkValue(name, v)) |hit| return boolean(hit);
        if (!v.isCol()) return boolean(false);
        const c = v.asCol();
        if (comptime eq(u8, name, "isNativeError")) return boolean(c.is_error);
        if (comptime eq(u8, name, "isUint8Array")) return boolean(c.kind == .bytes);
        if (comptime eq(u8, name, "isBigInt64Array")) return boolean(if (comptime feat.binary) c.kind == .typed_array and c.data.typed_array.?.elem_kind == .bigint64 else false);
        if (comptime eq(u8, name, "isBigUint64Array")) return boolean(if (comptime feat.binary) c.kind == .typed_array and c.data.typed_array.?.elem_kind == .biguint64 else false);
        if (comptime eq(u8, name, "isTypedArray")) return boolean(c.kind == .bytes or c.kind == .typed_array);
        if (comptime eq(u8, name, "isArrayBufferView")) return boolean(c.kind == .bytes or c.kind == .typed_array or c.kind == .data_view);
        if (comptime eq(u8, name, "isArrayBuffer") or eq(u8, name, "isAnyArrayBuffer")) return boolean(c.kind == .array_buffer);
        if (comptime eq(u8, name, "isDataView")) return boolean(c.kind == .data_view);
        inline for (.{ .{ "isDate", .date }, .{ "isRegExp", .regexp }, .{ "isMap", .map }, .{ "isSet", .set }, .{ "isPromise", .promise } }) |k|
            if (comptime eq(u8, name, k[0])) return boolean(c.kind == k[1]);
        return boolean(false);
    }
};
pub const NodeAssert = struct {
    fn makeAssertionError(actual: V, expected: V, op: []const u8, msg_arg: V, default_msg: []const u8) V {
        if (!msg_arg.isUndef() and msg_arg.isCol() and msg_arg.asCol().is_error) return msg_arg.read();
        const msg_v: V = if (msg_arg.isUndef()) String.adopt(allocator.dupe(u8, default_msg) catch @panic("out of memory")) else if (msg_arg.isStr()) msg_arg.read() else NodeUtil.inspectToString(msg_arg, false);
        const err = Collection.make(false, &.{ str("name"), str("AssertionError"), str("code"), str("ERR_ASSERTION"), str("message"), msg_v, str("actual"), actual.read(), str("expected"), expected.read(), str("operator"), str(op), str("generatedMessage"), boolean(msg_arg.isUndef()) });
        err.asCol().is_error = true;
        return err;
    }
    fn throwAssertion(actual: V, expected: V, op: []const u8, msg_arg: V, default_msg: []const u8) V {
        pending = makeAssertionError(actual, expected, op, msg_arg, default_msg);
        return .undef;
    }
    fn ok(args: []const V) V {
        defer Builtins.release(args);
        if (args.len == 0) return throwAssertion(.undef, boolean(true), "==", .undef, "No value argument passed to `assert.ok()`");
        if (!args[0].truthy()) return throwAssertion(args[0], boolean(true), "==", Builtins.arg(args, 1), "The expression evaluated to a falsy value");
        return .undef;
    }
    fn equal(args: []const V, strict: bool, negated: bool) V {
        defer Builtins.release(args);
        const a = Builtins.arg(args, 0);
        const b = Builtins.arg(args, 1);
        if ((if (strict) V.sameValue(a, b) else NodeUtil.loosePrimEq(a, b)) != negated) return .undef;
        return throwAssertion(a, b, if (strict) (if (negated) "notStrictEqual" else "strictEqual") else (if (negated) "!=" else "=="), Builtins.arg(args, 2), if (negated) "Expected values not to be equal" else "Expected values to be equal");
    }
    fn deep(args: []const V, strict: bool, negated: bool) V {
        defer Builtins.release(args);
        const a = Builtins.arg(args, 0);
        const b = Builtins.arg(args, 1);
        if (NodeUtil.deepEqual(a, b, strict) != negated) return .undef;
        return throwAssertion(a, b, if (strict) (if (negated) "notDeepStrictEqual" else "deepStrictEqual") else (if (negated) "notDeepEqual" else "deepEqual"), Builtins.arg(args, 2), if (negated) "Expected values not to be deeply equal" else "Expected values to be deeply equal");
    }
    fn regexMatches(re: *const RegexObject, text: []const u8) bool {
        if (comptime !feat.regex) return false;
        const units = Builtins.units(text);
        defer allocator.free(units);
        const m = RegexVm.execAt(re, units, 0, re.flags.sticky) orelse return false;
        m.deinit();
        return true;
    }
    fn validateError(err: V, validator: V) bool {
        if (validator.isUndef()) return true;
        if (validator.isCol()) return switch (validator.asCol().kind) {
            .regexp => blk: {
                const s = NodeUtil.inspectToString(err, false);
                defer s.drop();
                break :blk regexMatches(validator.asCol().data.regex.?, s.asStr().bytes);
            },
            .object => blk: {
                if (validator.asCol().is_class) break :blk Class.instance(err.read(), validator.read()).truth();
                if (!err.isCol() or err.asCol().kind != .object) break :blk false;
                const vc = validator.asCol();
                if (vc.isDense()) {
                    var kbuf: [ShapeTable.max_dense_props]V = undefined;
                    const n = ShapeTable.fillKeys(vc.shape_id, kbuf[0..vc.items.len]);
                    for (0..n) |i| {
                        const slot = err.asCol().lookup(kbuf[i].asStr().bytes) orelse break :blk false;
                        const exp = vc.items[i];
                        const hit = if (exp.isCol() and exp.asCol().kind == .regexp and slot.*.isStr()) regexMatches(exp.asCol().data.regex.?, slot.*.asStr().bytes) else NodeUtil.deepEqual(slot.*, exp, true);
                        if (!hit) break :blk false;
                    }
                    break :blk true;
                }
                var i: usize = 0;
                while (i < vc.items.len) : (i += 2) {
                    const slot = err.asCol().lookup(vc.items[i].asStr().bytes) orelse break :blk false;
                    const exp = vc.items[i + 1];
                    const hit = if (exp.isCol() and exp.asCol().kind == .regexp and slot.*.isStr()) regexMatches(exp.asCol().data.regex.?, slot.*.asStr().bytes) else NodeUtil.deepEqual(slot.*, exp, true);
                    if (!hit) break :blk false;
                }
                break :blk true;
            },
            else => false,
        };
        if (!validator.isCall()) return false;
        const res = validator.asCall().call(&.{err.read()});
        defer res.drop();
        return pending == null and res.truthy();
    }
    fn checkCaught(err: V, validator: V, msg: V, expect: bool, op_ok: []const u8, op_bad: []const u8) ?V {
        const matched = validateError(err, validator);
        if (pending != null) return Flow.caught();
        if (expect) return if (matched) null else makeAssertionError(err, validator, op_ok, msg, "The error did not match expected criteria");
        return if (matched) makeAssertionError(err, .undef, op_bad, msg, "Got unwanted exception") else err.read();
    }
    fn parseErrorArgs(args: []const V) ?struct { val: V, msg: V } {
        const a1 = Builtins.arg(args, 1);
        const a2 = Builtins.arg(args, 2);
        if (a1.isStr() and a2.isUndef()) return .{ .val = .undef, .msg = a1 };
        return if (a1.isStr()) null else .{ .val = a1, .msg = a2 };
    }
    fn throwsCheck(args: []const V, expect_throw: bool) V {
        defer Builtins.release(args);
        const fn_v = Builtins.arg(args, 0);
        if (!fn_v.isCall()) return NodeUtil.typeErr("The \"fn\" argument must be of type function");
        const ea = parseErrorArgs(args) orelse return NodeUtil.typeErr("The \"error\" argument must be an instance of RegExp, Function, or Object");
        fn_v.asCall().call(&.{}).drop();
        if (pending == null) return if (expect_throw) throwAssertion(.undef, ea.val, "throws", ea.msg, "Missing expected exception") else .undef;
        const err = Flow.caught();
        defer err.drop();
        if (checkCaught(err, ea.val, ea.msg, expect_throw, "throws", "doesNotThrow")) |out_err| pending = out_err;
        return .undef;
    }
    fn rejectsDone(frame: Frame) V {
        defer frame.releaseExtra(1);
        const val = Builtins.arg(frame.args, 0);
        defer val.drop();
        const out_p = frame.env[0].asCol();
        const expect_reject = frame.env[1].asBool();
        const out_err: ?V = if (frame.env[4].asBool()) checkCaught(val, frame.env[2], frame.env[3], expect_reject, "rejects", "doesNotReject") else if (expect_reject) makeAssertionError(.undef, frame.env[2], "rejects", frame.env[3], "Missing expected rejection") else null;
        if (out_err) |e| PromiseBuiltin.rejectPromise(out_p, e) else PromiseBuiltin.resolvePromise(out_p, .undef);
        return .undef;
    }
    fn rejectedCode(code: []const u8, msg: []const u8) V {
        const out_p = Collection.makePromise();
        const err = Collection.make(false, &.{ str("name"), str("TypeError"), str("message"), str(msg), str("code"), str(code) });
        err.asCol().is_error = true;
        PromiseBuiltin.rejectPromise(out_p.asCol(), err);
        return out_p;
    }
    fn rejectsCheck(args: []const V, expect_reject: bool) V {
        if (!use_arc) fail("Promise and async require ARC");
        defer Builtins.release(args);
        const first = Builtins.arg(args, 0);
        const ea = parseErrorArgs(args) orelse return rejectedCode("ERR_INVALID_ARG_TYPE", "The \"error\" argument must be an instance of RegExp, Function, or Object");
        const target_p: V = if (first.isCall()) blk: {
            const res = first.asCall().call(&.{});
            if (pending != null) {
                res.drop();
                const p = Collection.makePromise();
                PromiseBuiltin.rejectPromise(p.asCol(), Flow.caught());
                break :blk p;
            }
            if (res.isCol() and res.asCol().kind == .promise) break :blk res;
            res.drop();
            return rejectedCode("ERR_INVALID_RETURN_VALUE", "Expected instance of Promise to be returned from the \"asyncFn\" function");
        } else if (first.isCol() and first.asCol().kind == .promise) first.read() else return rejectedCode("ERR_INVALID_ARG_TYPE", "The \"asyncFn\" argument must be of type function or an instance of Promise");
        defer target_p.drop();
        const out_p = Collection.makePromise();
        PromiseBuiltin.attachReaction(target_p.asCol(), .{ .on_fulfilled = Callable.make(rejectsDone, 1, 0, &.{ out_p.read(), boolean(expect_reject), ea.val.read(), ea.msg.read(), boolean(false) }), .on_rejected = Callable.make(rejectsDone, 1, 0, &.{ out_p.read(), boolean(expect_reject), ea.val.read(), ea.msg.read(), boolean(true) }) });
        return out_p;
    }
    fn matchCheck(args: []const V, expect_match: bool) V {
        defer Builtins.release(args);
        const text = Builtins.arg(args, 0);
        const rx = Builtins.arg(args, 1);
        const msg = Builtins.arg(args, 2);
        if (!rx.isCol() or rx.asCol().kind != .regexp) return NodeUtil.typeErr("The \"regexp\" argument must be an instance of RegExp");
        const op = if (expect_match) "match" else "doesNotMatch";
        if (!text.isStr()) return throwAssertion(text, rx, op, msg, "The \"string\" argument must be of type string");
        if (regexMatches(rx.asCol().data.regex.?, text.asStr().bytes) != expect_match) return throwAssertion(text, rx, op, msg, if (expect_match) "The input did not match the regular expression" else "The input was expected to not match the regular expression");
        return .undef;
    }
    fn failCall(args: []const V) V {
        defer Builtins.release(args);
        return throwAssertion(.undef, .undef, "fail", Builtins.arg(args, 0), "Failed");
    }
    fn ifError(args: []const V) V {
        defer Builtins.release(args);
        const val = Builtins.arg(args, 0);
        if (!val.isNil() and !val.isUndef()) return throwAssertion(val, .nil, "ifError", .undef, "ifError got unwanted exception");
        return .undef;
    }
};
