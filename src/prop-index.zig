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
