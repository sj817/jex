// O(1) open-addressing property hash index for large JS objects (> 12 props),
// ArrayExtras, Collection kinds/payloads, and bump-first CollectionPool slabs.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const Collection = _zls.Collection;
const ShapeTable = _zls.ShapeTable;
const V = _zls.V;
const fail = _zls.fail;
// @jex-zls:end
pub const CycleDiag = struct {
    const CycleHop = struct { edge: []const u8, next: *Collection, is_fn: bool, is_prop: bool };

    pub fn kindLabel(c: *const Collection) []const u8 {
        if (c.kind == .object) {
            if (c.is_class) return "Class";
            if (c.class_id != null) return "Instance";
            return "Object";
        }
        if (c.kind == .array) {
            if (c.owner_slots != 0 or c.props != null) return "Closure";
            return "Array";
        }
        if (c.kind == .map) return "Map";
        if (c.kind == .set) return "Set";
        if (c.kind == .promise) return "Promise";
        return @tagName(c.kind);
    }

    fn putFmt(buf: []u8, pos: usize, comptime fmt: []const u8, args: anytype) usize {
        const s = std.fmt.bufPrint(buf[pos..], fmt, args) catch fail("cyclic reference");
        return pos + s.len;
    }

    fn failFmt(buf: []u8, pos: usize, comptime fmt: []const u8, args: anytype) noreturn {
        const end = putFmt(buf, pos, fmt, args);
        fail(buf[0..end]);
    }

    fn putHop(
        buf: []u8,
        pos: usize,
        pre: []const u8,
        kind: []const u8,
        is_arr: bool,
        edge: []const u8,
    ) usize {
        if (edge.len == 0 or edge[0] == '[') {
            return putFmt(buf, pos, "{s}{s}{s}", .{ pre, kind, edge });
        }
        if (is_arr) return putFmt(buf, pos, "{s}{s}[{s}]", .{ pre, kind, edge });
        if (edge[0] != 0) return putFmt(buf, pos, "{s}{s}.{s}", .{ pre, kind, edge });
        if (edge.len >= 3 and (edge[1] == 'g' or edge[1] == 's') and edge[2] == ':') {
            const acc_kind = if (edge[1] == 'g') "get" else "set";
            return putFmt(buf, pos, "{s}{s}.{s} {s}", .{ pre, kind, acc_kind, edge[3..] });
        }
        if (std.mem.indexOfScalar(u8, edge, ':')) |ci| {
            if (std.mem.startsWith(u8, edge, "\x00#s") or std.mem.startsWith(u8, edge, "\x00p:")) {
                return putFmt(buf, pos, "{s}{s}.#{s}", .{ pre, kind, edge[ci + 1 ..] });
            }
        }
        const slot_name = if (std.mem.eql(u8, edge, "\x00proto"))
            "__proto__"
        else
            "[internal]";
        return putFmt(buf, pos, "{s}{s}.{s}", .{ pre, kind, slot_name });
    }

    fn stepTo(v: V, target: *Collection, seen: []const u64) ?*Collection {
        const n = v.storage() orelse return null;
        if (n.id == target.id) return n;
        for (seen) |sid| if (sid == n.id) return null;
        Collection.epoch += 1;
        if (n.reaches(target)) return n;
        return null;
    }

    fn findNextHop(cur: *Collection, target: *Collection, seen: []const u64, ibuf: *[24]u8) ?CycleHop {
        const maybe_cur: ?*Collection = if (cur.kind == .object) cur else null;
        for ([_]?*Collection{ cur.props, maybe_cur }) |mo| if (mo) |obj| {
            if (obj.id == target.id) {
                return .{ .edge = "[props]", .next = obj, .is_fn = false, .is_prop = false };
            }
            if (obj.isDense()) {
                var kbuf: [ShapeTable.max_dense_props]V = undefined;
                const kn = ShapeTable.fillKeys(obj.shape_id, kbuf[0..obj.items.len]);
                for (obj.items, 0..) |val, k| {
                    if (stepTo(val, target, seen)) |n| {
                        const edge = if (k < kn) kbuf[k].asStr().bytes else "[prop]";
                        return .{ .edge = edge, .next = n, .is_fn = val.isCall(), .is_prop = true };
                    }
                }
            } else {
                var i: usize = 0;
                while (i + 1 < obj.items.len) : (i += 2) {
                    if (stepTo(obj.items[i + 1], target, seen)) |n| {
                        const edge = if (obj.items[i].isStr())
                            obj.items[i].asStr().bytes
                        else
                            "[symbol]";
                        const is_fn = obj.items[i + 1].isCall();
                        return .{ .edge = edge, .next = n, .is_fn = is_fn, .is_prop = true };
                    }
                }
            }
        };
        if (cur.kind == .array) {
            for (cur.items, 0..) |val, idx| {
                if (stepTo(val, target, seen)) |n| {
                    const edge = std.fmt.bufPrint(ibuf, "{d}", .{idx}) catch "[item]";
                    return .{ .edge = edge, .next = n, .is_fn = val.isCall(), .is_prop = false };
                }
            }
            if (cur.data.array_extra) |ex| {
                if (ex.match_groups) |g| {
                    if (stepTo(g, target, seen)) |n| {
                        return .{ .edge = "groups", .next = n, .is_fn = false, .is_prop = true };
                    }
                }
                if (ex.template_raw) |r| {
                    if (stepTo(r, target, seen)) |n| {
                        return .{ .edge = "raw", .next = n, .is_fn = false, .is_prop = true };
                    }
                }
            }
        }
        if (cur.kind == .map or cur.kind == .set) {
            for (cur.data.table.?.entries.items) |row| if (row.active) {
                for ([_]V{ row.key, row.value }) |v| {
                    if (stepTo(v, target, seen)) |n| {
                        return .{
                            .edge = "[entry]",
                            .next = n,
                            .is_fn = v.isCall(),
                            .is_prop = false,
                        };
                    }
                }
            };
        }
        return null;
    }

    fn failCycleImpl(
        owner_kind: []const u8,
        edge: []const u8,
        self: *Collection,
        node: *Collection,
        node_is_fn: bool,
    ) noreturn {
        var buf: [320]u8 = undefined;

        const is_arr = self.kind == .array and !std.mem.eql(u8, owner_kind, "Function");
        var pos = putHop(&buf, 0, "cyclic reference: ", owner_kind, is_arr, edge);
        if (node.id == self.id) failFmt(&buf, pos, " -> self", .{});

        var seen: [8]u64 = undefined;
        var cur = node;
        var cur_fn = node_is_fn or (cur.kind == .array and (cur.owner_slots != 0 or cur.props != null));
        for (0..seen.len) |d| {
            seen[d] = cur.id;
            const cur_kind = if (cur_fn) "Closure" else kindLabel(cur);
            var ibuf: [24]u8 = undefined;
            const hop = findNextHop(cur, self, seen[0 .. d + 1], &ibuf) orelse {
                failFmt(&buf, pos, " -> {s} -> {s}", .{ cur_kind, owner_kind });
            };
            pos = putHop(&buf, pos, " -> ", cur_kind, cur.kind == .array and !hop.is_prop, hop.edge);
            if (hop.next.id == self.id) fail(buf[0..pos]);
            cur = hop.next;
            cur_fn = hop.is_fn;
        }
        failFmt(&buf, pos, " -> {s}", .{owner_kind});
    }

    pub fn failCycleFrom(
        owner_kind: []const u8,
        edge: []const u8,
        self: *Collection,
        node: *Collection,
    ) noreturn {
        failCycleImpl(owner_kind, edge, self, node, false);
    }

    fn failCycle(self: *Collection, edge: []const u8, node: *Collection) noreturn {
        failCycleImpl(kindLabel(self), edge, self, node, false);
    }

    fn failCycleIdx(self: *Collection, idx: usize, node: *Collection, is_fn: bool) noreturn {
        var ibuf: [24]u8 = undefined;
        failCycleImpl(kindLabel(self), std.fmt.bufPrint(&ibuf, "{d}", .{idx}) catch "[item]", self, node, is_fn);
    }
};
