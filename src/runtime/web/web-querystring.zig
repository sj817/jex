// Native node:querystring parser and serializer.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const Builtins = _zls.Builtins;
const Collection = _zls.Collection;
const Objects = _zls.Objects;
const Pack = _zls.Pack;
const SearchParams = _zls.SearchParams;
const ShapeTable = _zls.ShapeTable;
const String = _zls.String;
const V = _zls.V;
const WebGlobals = _zls.WebGlobals;
const boolean = _zls.boolean;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
// @jex-zls:end
pub const NodeQuerystring = struct {
    const hex_upper = "0123456789ABCDEF";

    const Bucket = struct { key: []u8, vals: std.ArrayList(V) };

    fn isUnescaped(b: u8) bool {
        return (b >= 'A' and b <= 'Z') or (b >= 'a' and b <= 'z') or (b >= '0' and b <= '9') or
            b == '-' or b == '_' or b == '.' or b == '!' or b == '~' or b == '*' or
            b == '\'' or b == '(' or b == ')';
    }

    fn appendEscaped(out: *std.ArrayList(u8), bytes: []const u8) void {
        for (bytes) |b| {
            if (isUnescaped(b)) {
                out.append(allocator, b) catch @panic("out of memory");
            } else {
                out.appendSlice(
                    allocator,
                    &.{ '%', hex_upper[b >> 4], hex_upper[b & 0x0F] },
                ) catch @panic("out of memory");
            }
        }
    }

    fn escape(args: []const V) V {
        defer Builtins.release(args);
        const raw = WebGlobals.toStringOwned(Builtins.arg(args, 0));
        defer allocator.free(raw);
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(allocator);
        appendEscaped(&out, raw);
        return String.adopt(out.toOwnedSlice(allocator) catch @panic("out of memory"));
    }

    fn unescape(args: []const V) V {
        defer Builtins.release(args);
        const raw = WebGlobals.toStringOwned(Builtins.arg(args, 0));
        defer allocator.free(raw);
        return String.adopt(SearchParams.decodePercent(raw, false));
    }

    fn stringifyPrimitive(v: V, buf: *[64]u8) []const u8 {
        return switch (v.view()) {
            .str => |s| s.bytes,
            .boolean => |b| if (b) "true" else "false",
            .num => |n| if (std.math.isFinite(n)) Builtins.asText(v, buf) else "",
            else => "",
        };
    }

    fn parse(args: []const V) V {
        defer Builtins.release(args);
        const input = Builtins.arg(args, 0);
        if (!input.isStr() or input.asStr().bytes.len == 0) {
            return Collection.make(false, &.{});
        }

        const sep_v = Builtins.arg(args, 1);
        const eq_v = Builtins.arg(args, 2);
        const sep: []const u8 = if (sep_v.isStr() and sep_v.asStr().bytes.len > 0)
            sep_v.asStr().bytes
        else
            "&";
        const eq_s: []const u8 = if (eq_v.isStr() and eq_v.asStr().bytes.len > 0)
            eq_v.asStr().bytes
        else
            "=";
        var buckets: std.ArrayList(Bucket) = .empty;
        defer buckets.deinit(allocator);
        const s = input.asStr().bytes;
        var pos: usize = 0;
        while (pos <= s.len) {
            const end = if (std.mem.indexOf(u8, s[pos..], sep)) |rel|
                pos + rel
            else
                s.len;
            const seg = s[pos..end];
            if (seg.len > 0) {
                const eq_pos = std.mem.indexOf(u8, seg, eq_s);
                const k_bytes = SearchParams.decodePercent(if (eq_pos) |idx|
                    seg[0..idx]
                else
                    seg, true);
                const v_val = String.adopt(SearchParams.decodePercent(if (eq_pos) |idx|
                    seg[idx + eq_s.len ..]
                else
                    "", true));
                var found: ?usize = null;
                for (buckets.items, 0..) |b, bi| if (std.mem.eql(u8, b.key, k_bytes)) {
                    found = bi;
                    break;
                };
                if (found) |bi| {
                    allocator.free(k_bytes);
                    buckets.items[bi].vals.append(allocator, v_val) catch @panic("out of memory");
                } else {
                    var list: std.ArrayList(V) = .empty;
                    list.append(allocator, v_val) catch @panic("out of memory");
                    buckets.append(
                        allocator,
                        .{ .key = k_bytes, .vals = list },
                    ) catch @panic("out of memory");
                }
            }

            if (end == s.len) break;
            pos = end + sep.len;
        }

        var pack: Pack = .{};
        defer pack.free();
        for (buckets.items) |*b| {
            pack.add(String.adopt(b.key));
            pack.add(if (b.vals.items.len == 1)
                b.vals.items[0]
            else
                Collection.make(true, b.vals.items));
            b.vals.deinit(allocator);
        }

        return Collection.make(false, pack.values.items);
    }

    fn emitPair(
        out: *std.ArrayList(u8),
        emitted: *usize,
        sep: []const u8,
        eq_s: []const u8,
        key: []const u8,
        val: []const u8,
    ) void {
        if (emitted.* > 0) out.appendSlice(allocator, sep) catch @panic("out of memory");
        appendEscaped(out, key);
        out.appendSlice(allocator, eq_s) catch @panic("out of memory");
        appendEscaped(out, val);
        emitted.* += 1;
    }

    fn stringify(args: []const V) V {
        defer Builtins.release(args);
        const obj = Builtins.arg(args, 0);
        if (!obj.isCol() or obj.asCol().kind != .object or obj.asCol().is_class) {
            return str("");
        }

        const sep_v = Builtins.arg(args, 1);
        const eq_v = Builtins.arg(args, 2);
        const sep: []const u8 = if (sep_v.isStr() and sep_v.asStr().bytes.len > 0)
            sep_v.asStr().bytes
        else
            "&";
        const eq_s: []const u8 = if (eq_v.isStr() and eq_v.asStr().bytes.len > 0)
            eq_v.asStr().bytes
        else
            "=";
        const col = obj.asCol();
        var pbuf: [ShapeTable.max_dense_props * 2]V = undefined;
        const pairs: []const V = if (col.isDense()) blk: {
            var kbuf: [ShapeTable.max_dense_props]V = undefined;
            const n = ShapeTable.fillKeys(col.shape_id, kbuf[0..col.items.len]);
            for (0..n) |j| {
                pbuf[j * 2] = kbuf[j];
                pbuf[j * 2 + 1] = col.items[j];
            }

            break :blk pbuf[0 .. n * 2];
        } else col.items;
        const order = Objects.ownIndices(pairs);
        defer allocator.free(order);
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(allocator);
        var buf: [64]u8 = undefined;
        var emitted: usize = 0;
        for (order) |pos| {
            const key = pairs[pos].asStr().bytes;
            const val = pairs[pos + 1];
            if (val.isCol() and val.asCol().kind == .array) {
                for (val.asCol().items) |elem| emitPair(
                    &out,
                    &emitted,
                    sep,
                    eq_s,
                    key,
                    stringifyPrimitive(elem, &buf),
                );
            } else emitPair(&out, &emitted, sep, eq_s, key, stringifyPrimitive(val, &buf));
        }

        return String.adopt(out.toOwnedSlice(allocator) catch @panic("out of memory"));
    }
};
