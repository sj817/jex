// O(1) open-addressing property hash index for large JS objects (> 12 props)
// and rare out-of-line ArrayExtras (regex match fields & tagged template raw).
const ArrayExtras = struct {
    match_index: ?usize = null,
    match_input: ?V = null,
    match_groups: ?V = null,
    template_raw: ?V = null,

    fn deinit(self: *ArrayExtras) void {
        if (self.match_input) |v| v.drop();
        if (self.match_groups) |v| v.drop();
        if (self.template_raw) |v| v.drop();
        allocator.destroy(self);
    }
    fn clone(self: *const ArrayExtras) *ArrayExtras {
        const copy = allocator.create(ArrayExtras) catch @panic("out of memory");
        copy.* = .{
            .match_index = self.match_index,
            .match_input = if (self.match_input) |v| v.read() else null,
            .match_groups = if (self.match_groups) |v| v.read() else null,
            .template_raw = if (self.template_raw) |v| v.read() else null,
        };
        return copy;
    }
};

const PropIndex = struct {
    // Each slot stores `pair_index + 1` (where `items[pair_index * 2]` is key), or 0 for empty.
    slots: []u32,
    count: u32,

    const threshold_items: usize = 24; // Build hash index once object has >= 12 properties.

    inline fn hashKey(key: []const u8) u32 {
        var h: u32 = 2166136261;
        for (key) |b| {
            h ^= b;
            h *%= 16777619;
        }
        return h;
    }
    fn createFor(items: []const V) *PropIndex {
        const pairs = items.len >> 1;
        var cap: usize = 32;
        while (cap < pairs * 2) cap <<= 1;
        const self = allocator.create(PropIndex) catch @panic("out of memory");
        const slots = allocator.alloc(u32, cap) catch @panic("out of memory");
        @memset(slots, 0);
        self.* = .{ .slots = slots, .count = 0 };
        var i: usize = 0;
        while (i < items.len) : (i += 2) {
            if (items[i] == .str) self.insertNoGrow(items, items[i].str.bytes, @intCast(i >> 1));
        }
        return self;
    }
    fn deinit(self: *PropIndex) void {
        allocator.free(self.slots);
        allocator.destroy(self);
    }
    fn insertNoGrow(self: *PropIndex, items: []const V, key: []const u8, pair_idx: u32) void {
        const mask = self.slots.len - 1;
        var pos = @as(usize, hashKey(key)) & mask;
        while (true) {
            const sl = self.slots[pos];
            if (sl == 0) {
                self.slots[pos] = pair_idx + 1;
                self.count += 1;
                return;
            }
            const existing = items[@as(usize, sl - 1) * 2].str.bytes;
            if (existing.len == key.len and (existing.ptr == key.ptr or std.mem.eql(u8, existing, key))) return;
            pos = (pos + 1) & mask;
        }
    }
    fn grow(self: *PropIndex, items: []const V) void {
        const old = self.slots;
        const new_slots = allocator.alloc(u32, old.len * 2) catch @panic("out of memory");
        @memset(new_slots, 0);
        self.slots = new_slots;
        self.count = 0;
        for (old) |sl| {
            if (sl == 0) continue;
            const pair_idx = sl - 1;
            self.insertNoGrow(items, items[@as(usize, pair_idx) * 2].str.bytes, pair_idx);
        }
        allocator.free(old);
    }
    fn put(self: *PropIndex, items: []const V, key: []const u8, pair_idx: u32) void {
        if ((@as(usize, self.count) + 1) * 10 >= self.slots.len * 7) self.grow(items);
        self.insertNoGrow(items, key, pair_idx);
    }
    inline fn lookup(self: *const PropIndex, items: []V, key: []const u8) ?*V {
        const mask = self.slots.len - 1;
        var pos = @as(usize, hashKey(key)) & mask;
        while (true) {
            const sl = self.slots[pos];
            if (sl == 0) return null;
            const idx = @as(usize, sl - 1) * 2;
            const existing = items[idx].str.bytes;
            if (existing.len == key.len and (existing.ptr == key.ptr or std.mem.eql(u8, existing, key)))
                return &items[idx + 1];
            pos = (pos + 1) & mask;
        }
    }
    fn callGetter(receiver: V, g: *const V) V {
        if (g.* != .callable) return .undef;
        const guard = receiver.read();
        defer guard.drop();
        const gf = g.read();
        defer gf.drop();
        return gf.callable.callWithReceiver(receiver, &.{});
    }
    fn callSetter(receiver: V, s: *const V, value: V) void {
        if (s.* != .callable) {
            value.drop();
            return;
        }
        const guard = receiver.read();
        defer guard.drop();
        const sf = s.read();
        defer sf.drop();
        sf.callable.callWithReceiver(receiver, &.{value}).drop();
    }
};

const CycleDiag = struct {
    const CycleHop = struct { edge: []const u8, next: *Collection, is_fn: bool, is_prop: bool };
    fn kindLabel(c: *const Collection) []const u8 {
        if (c.kind == .object) return if (c.is_class) "Class" else if (c.class_id != null) "Instance" else "Object";
        if (c.kind == .array) return if (c.owner_slots != 0 or c.props != null) "Closure" else "Array";
        return if (c.kind == .map) "Map" else if (c.kind == .set) "Set" else if (c.kind == .promise) "Promise" else @tagName(c.kind);
    }
    fn putFmt(buf: []u8, pos: usize, comptime fmt: []const u8, args: anytype) usize {
        const s = std.fmt.bufPrint(buf[pos..], fmt, args) catch fail("cyclic reference");
        return pos + s.len;
    }
    fn failFmt(buf: []u8, pos: usize, comptime fmt: []const u8, args: anytype) noreturn {
        const end = putFmt(buf, pos, fmt, args);
        fail(buf[0..end]);
    }
    fn putHop(buf: []u8, pos: usize, pre: []const u8, kind: []const u8, is_arr: bool, edge: []const u8) usize {
        if (edge.len == 0 or edge[0] == '[') return putFmt(buf, pos, "{s}{s}{s}", .{ pre, kind, edge });
        if (is_arr) return putFmt(buf, pos, "{s}{s}[{s}]", .{ pre, kind, edge });
        if (edge[0] != 0) return putFmt(buf, pos, "{s}{s}.{s}", .{ pre, kind, edge });
        if (edge.len >= 3 and (edge[1] == 'g' or edge[1] == 's') and edge[2] == ':') return putFmt(buf, pos, "{s}{s}.{s} {s}", .{ pre, kind, if (edge[1] == 'g') "get" else "set", edge[3..] });
        if (std.mem.indexOfScalar(u8, edge, ':')) |ci| if (std.mem.startsWith(u8, edge, "\x00#s") or std.mem.startsWith(u8, edge, "\x00p:")) return putFmt(buf, pos, "{s}{s}.#{s}", .{ pre, kind, edge[ci + 1 ..] });
        return putFmt(buf, pos, "{s}{s}.{s}", .{ pre, kind, if (std.mem.eql(u8, edge, "\x00proto")) "__proto__" else "[internal]" });
    }
    fn stepTo(v: V, target: *Collection, seen: []const u64) ?*Collection {
        const n = v.storage() orelse return null;
        if (n.id == target.id) return n;
        for (seen) |sid| if (sid == n.id) return null;
        Collection.epoch += 1;
        return if (n.reaches(target)) n else null;
    }
    fn findNextHop(cur: *Collection, target: *Collection, seen: []const u64, ibuf: *[24]u8) ?CycleHop {
        for ([_]?*Collection{ cur.props, if (cur.kind == .object) cur else null }) |mo| if (mo) |obj| {
            if (obj.id == target.id) return .{ .edge = "[props]", .next = obj, .is_fn = false, .is_prop = false };
            var i: usize = 0;
            while (i + 1 < obj.items.len) : (i += 2) {
                if (stepTo(obj.items[i + 1], target, seen)) |n| return .{ .edge = if (obj.items[i] == .str) obj.items[i].str.bytes else "[symbol]", .next = n, .is_fn = obj.items[i + 1] == .callable, .is_prop = true };
            }
        };
        if (cur.kind == .array) {
            for (cur.items, 0..) |val, idx| if (stepTo(val, target, seen)) |n| return .{ .edge = std.fmt.bufPrint(ibuf, "{d}", .{idx}) catch "[item]", .next = n, .is_fn = val == .callable, .is_prop = false };
            if (cur.data.array_extra) |ex| {
                if (ex.match_groups) |g| if (stepTo(g, target, seen)) |n| return .{ .edge = "groups", .next = n, .is_fn = false, .is_prop = true };
                if (ex.template_raw) |r| if (stepTo(r, target, seen)) |n| return .{ .edge = "raw", .next = n, .is_fn = false, .is_prop = true };
            }
        }
        if (cur.kind == .map or cur.kind == .set) for (cur.data.table.?.entries.items) |row| if (row.active) {
            for ([_]V{ row.key, row.value }) |v| if (stepTo(v, target, seen)) |n| return .{ .edge = "[entry]", .next = n, .is_fn = v == .callable, .is_prop = false };
        };
        return null;
    }
    fn failCycleImpl(owner_kind: []const u8, edge: []const u8, self: *Collection, node: *Collection, node_is_fn: bool) noreturn {
        var buf: [320]u8 = undefined;
        var pos = putHop(&buf, 0, "cyclic reference: ", owner_kind, self.kind == .array and !std.mem.eql(u8, owner_kind, "Function"), edge);
        if (node.id == self.id) failFmt(&buf, pos, " -> self", .{});
        var seen: [8]u64 = undefined;
        var cur = node;
        var cur_fn = node_is_fn or (cur.kind == .array and (cur.owner_slots != 0 or cur.props != null));
        for (0..seen.len) |d| {
            seen[d] = cur.id;
            const cur_kind = if (cur_fn) "Closure" else kindLabel(cur);
            var ibuf: [24]u8 = undefined;
            const hop = findNextHop(cur, self, seen[0 .. d + 1], &ibuf) orelse failFmt(&buf, pos, " -> {s} -> {s}", .{ cur_kind, owner_kind });
            pos = putHop(&buf, pos, " -> ", cur_kind, cur.kind == .array and !hop.is_prop, hop.edge);
            if (hop.next.id == self.id) fail(buf[0..pos]);
            cur = hop.next;
            cur_fn = hop.is_fn;
        }
        failFmt(&buf, pos, " -> {s}", .{owner_kind});
    }
    fn failCycleFrom(owner_kind: []const u8, edge: []const u8, self: *Collection, node: *Collection) noreturn {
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
