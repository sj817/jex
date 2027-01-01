// Native node:util and node:assert / node:assert/strict runtime built-ins.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const feat = _zls.feat;
const Builtins = _zls.Builtins;
const ByteView = _zls.ByteView;
const Collection = _zls.Collection;
const DateBuiltin = _zls.DateBuiltin;
const Flow = _zls.Flow;
const JsonBuiltin = _zls.JsonBuiltin;
const MapTable = _zls.MapTable;
const NodeUtilAssertOps = _zls.NodeUtilAssertOps;
const NumberBuiltin = _zls.NumberBuiltin;
const Objects = _zls.Objects;
const RegexBuiltin = _zls.RegexBuiltin;
const RtHelpers = _zls.RtHelpers;
const ShapeTable = _zls.ShapeTable;
const String = _zls.String;
const V = _zls.V;
const boolean = _zls.boolean;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var pending: ?V = null;
// @jex-zls:end

// @jex-rt:begin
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
        if ((!a.isNum() and !a.isBool() and !a.isStr()) or (!b.isNum() and !b.isBool() and !b.isStr())) {
            return false;
        }

        return NumberBuiltin.toNumber(a) == NumberBuiltin.toNumber(b);
    }

    fn deepEqTable(
        ta: *const MapTable,
        tb: *const MapTable,
        is_set: bool,
        strict: bool,
        seen: *std.ArrayList(Pair),
    ) bool {
        if (ta.count != tb.count) return false;
        const matched = allocator.alloc(bool, tb.entries.items.len) catch @panic("out of memory");
        defer allocator.free(matched);
        @memset(matched, false);
        outer: for (ta.entries.items) |ra| {
            if (!ra.active) continue;

            if (strict and !ra.key.isCol()) {
                const idx = tb.index.get(ra.key) orelse return false;
                if (matched[idx] or
                    (!is_set and !deepEqInner(ra.value, tb.entries.items[idx].value, strict, seen)))
                {
                    return false;
                }

                matched[idx] = true;
                continue;
            }

            for (tb.entries.items, 0..) |rb, j| {
                if (!rb.active or matched[j] or !deepEqInner(ra.key, rb.key, strict, seen)) {
                    continue;
                }

                if (!is_set and !deepEqInner(ra.value, rb.value, strict, seen)) continue;
                matched[j] = true;
                continue :outer;
            }

            return false;
        }

        return true;
    }

    fn deepEqInner(a: V, b: V, strict: bool, seen: *std.ArrayList(Pair)) bool {
        if (!a.isCol() or !b.isCol()) {
            if (strict) return V.sameValue(a, b);
            return loosePrimEq(a, b);
        }

        const ca = a.asCol();
        const cb = b.asCol();

        if (ca.id == cb.id or ca.kind != cb.kind) return ca.id == cb.id;
        for (seen.items) |pair| {
            if (pair.a == ca.id and pair.b == cb.id) return true;
        }

        seen.append(allocator, .{ .a = ca.id, .b = cb.id }) catch @panic("out of memory");
        defer _ = seen.pop();
        return switch (ca.kind) {
            .array => blk: {
                if (ca.items.len != cb.items.len) break :blk false;
                for (ca.items, cb.items) |x, y| {
                    if (!deepEqInner(x, y, strict, seen)) break :blk false;
                }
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
                        (if (ca.items[i].isCol() and ca.items[i].asCol().kind == .symbol)
                            cb.lookupSymbol(ca.items[i].asCol().data.symbol.?.id)
                        else
                            null)
                    else
                        null;
                    const dest = slot orelse break :blk false;
                    if (!deepEqInner(ca.items[i + 1], dest.*, strict, seen)) break :blk false;
                }
                break :blk true;
            },
            .bigint => if (comptime feat.bigint)
                ca.data.bigint.?.eql(cb.data.bigint.?)
            else
                false,
            .symbol => if (comptime feat.symbol)
                ca.data.symbol.?.id == cb.data.symbol.?.id
            else
                false,
            .date => if (strict)
                V.sameValue(num(ca.data.time_ms), num(cb.data.time_ms))
            else
                (std.math.isNan(ca.data.time_ms) and std.math.isNan(cb.data.time_ms)) or
                    ca.data.time_ms == cb.data.time_ms,
            .regexp => if (comptime feat.regex) eq(u8, ca.data.regex.?.source, cb.data.regex.?.source) and
                eq(u8, ca.data.regex.?.flags_str, cb.data.regex.?.flags_str) else false,
            .bytes => (!strict or ca.data.bytes.?.is_buffer == cb.data.bytes.?.is_buffer) and
                eq(u8, ca.data.bytes.?.slice(), cb.data.bytes.?.slice()),
            .typed_array => ca.data.typed_array.?.elem_kind == cb.data.typed_array.?.elem_kind and
                eq(u8, ca.data.typed_array.?.byteSlice(), cb.data.typed_array.?.byteSlice()),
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
        if (k.len == 0 or (!std.ascii.isAlphabetic(k[0]) and k[0] != '_' and k[0] != '$')) {
            return false;
        }
        for (k[1..]) |c| {
            if (!std.ascii.isAlphanumeric(c) and c != '_' and c != '$') return false;
        }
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

    fn formatMapOrSet(
        c: *Collection,
        out: *std.ArrayList(u8),
        depth: usize,
        stack: *std.ArrayList(u64),
    ) void {
        const is_map = c.kind == .map;
        if (depth > 4) {
            return push(out, if (is_map) "[Map]" else "[Set]");
        }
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

    fn formatCollection(
        c: *Collection,
        out: *std.ArrayList(u8),
        depth: usize,
        stack: *std.ArrayList(u64),
    ) void {
        for (stack.items) |id| {
            if (id == c.id) return push(out, "[Circular]");
        }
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
            .date => {
                if (comptime feat.date) {
                    if (std.math.isFinite(c.data.time_ms)) {
                        pushDrop(out, DateBuiltin.formatIso(c.data.time_ms));
                    } else {
                        push(out, "Invalid Date");
                    }
                } else {
                    push(out, "[Date]");
                }
            },
            .regexp => {
                if (comptime feat.regex) {
                    pushDrop(out, RegexBuiltin.formatRegex(c.data.regex.?));
                } else {
                    push(out, "[RegExp]");
                }
            },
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
                if (c.is_error) {
                    if (c.lookup("name")) |ns| {
                        if (ns.*.isStr()) {
                            push(out, ns.*.asStr().bytes);
                            if (c.lookup("message")) |ms| {
                                if (ms.*.isStr() and ms.*.asStr().bytes.len > 0) {
                                    pushFmt(out, ": {s}", .{ms.*.asStr().bytes});
                                }
                            }
                            return;
                        }
                    }
                }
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

    fn formatValue(
        v: V,
        out: *std.ArrayList(u8),
        depth: usize,
        stack: *std.ArrayList(u64),
        quote_str: bool,
    ) void {
        var buf: [64]u8 = undefined;
        switch (v.view()) {
            .undef => push(out, "undefined"),
            .nil => push(out, "null"),
            .boolean => |b| push(out, if (b) "true" else "false"),
            .num => push(out, v.text(&buf)),
            .str => |s| {
                if (quote_str) {
                    appendQuoted(out, s.bytes);
                } else {
                    push(out, s.bytes);
                }
            },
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
                    if (sp == '%' or
                        (next_arg < args.len and std.mem.indexOfScalar(u8, "sdifjoO", sp) != null))
                    {
                        const val = if (sp == '%') V.undef else args[next_arg];
                        switch (sp) {
                            '%' => pushCh(&out, '%'),
                            's' => formatValue(val, &out, 0, &stack, false),
                            'o', 'O' => formatValue(val, &out, 0, &stack, true),
                            'd' => push(
                                &out,
                                if (val.isCall() or
                                    (val.isCol() and val.asCol().kind != .date))
                                    "NaN"
                                else
                                    num(NumberBuiltin.toNumber(val)).text(&buf),
                            ),
                            'i' => push(
                                &out,
                                if (val.isCall() or
                                    val.isCol())
                                    "NaN"
                                else
                                    NumberBuiltin.parseInt(&.{ val.read(), num(10) }).text(&buf),
                            ),
                            'f' => push(
                                &out,
                                if (val.isCall() or
                                    val.isCol())
                                    "NaN"
                                else
                                    NumberBuiltin.parseFloat(&.{val.read()}).text(&buf),
                            ),
                            'j' => {
                                const res = JsonBuiltin.stringify(&.{val.read()});
                                defer res.drop();
                                if (pending != null) {
                                    Flow.caught().drop();
                                    push(&out, "[Circular]");
                                } else {
                                    const text = if (res.isStr())
                                        res.asStr().bytes
                                    else
                                        "undefined";
                                    push(&out, text);
                                }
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

    const stripVT = NodeUtilAssertOps.stripVT;
    const promisify = NodeUtilAssertOps.promisify;
    const callbackify = NodeUtilAssertOps.callbackify;
    const typeCheck = NodeUtilAssertOps.typeCheck;
};
// @jex-rt:end
