// Map/Set key hashing context and SwissTable-inspired MapTable implementation.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const feat = _zls.feat;
const Collection = _zls.Collection;
const String = _zls.String;
const V = _zls.V;
const boolean = _zls.boolean;
const fail = _zls.fail;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
// @jex-zls:end
const KeyContext = struct {
    // SplitMix64 finalizer eliminates sequential integer/ID clustering without Wyhash call overhead.
    fn mix64(x: u64) u64 {
        var z = x +% 0x9e3779b97f4a7c15;
        z = (z ^ (z >> 30)) *% 0xbf58476d1ce4e5b9;
        z = (z ^ (z >> 27)) *% 0x94d049bb133111eb;
        return z ^ (z >> 31);
    }

    fn hashKey(key: V) u64 {
        return switch (key.view()) {
            .undef => 0x9e3779b97f4a7c15,
            .nil => 0xbf58476d1ce4e5b9,
            .boolean => |b| if (b) 0x94d049bb133111eb else 0x517cc1b727220a95,
            .num => |n| blk: {
                const bits: u64 = if (std.math.isNan(n))
                    0x7ff8000000000000
                else if (n == 0)
                    0
                else
                    @bitCast(n);
                break :blk mix64(bits);
            },
            .str => |s| mix64(String.hash(s)),
            .collection => |c| blk: {
                if (comptime feat.bigint) {
                    if (c.kind == .bigint) {
                        break :blk c.data.bigint.?.hash();
                    }
                }

                if (comptime feat.symbol) {
                    if (c.kind == .symbol) {
                        break :blk mix64(@as(u64, c.data.symbol.?.id) ^ 0x517cc1b727220a95);
                    }
                }

                break :blk mix64(@as(u64, c.id));
            },
            .callable => |c| if (c.env) |env|
                mix64(@as(u64, env.id) ^ 0x2545f4914f6cdd1d)
            else
                mix64(@as(u64, c.named) ^ 0x9e3779b97f4a7c15),
        };
    }

    pub fn hash(_: KeyContext, key: V) u64 {
        return hashKey(key);
    }

    pub fn eql(_: KeyContext, a: V, b: V) bool {
        return a.sameValueZero(b);
    }
};

// Insertion-ordered table + SwissTable-inspired 8-bit fingerprint open-addressing index.
// `iterators` preserves cursor positions and visibility during iteration.
pub const MapTable = struct {
    const Entry = struct { active: bool, key: V, value: V };
    const ctrl_empty: u8 = 0x00;
    const ctrl_tomb: u8 = 0x01;
    const min_cap: usize = 16;

    const Index = struct {
        meta: []u8 = &.{},
        slots: []u32 = &.{},
        cap: usize = 0,
        used: usize = 0,

        fn get(self: *const Index, key: V) ?usize {
            const table: *const MapTable = @fieldParentPtr("index", self);
            const b = table.findBucket(key, KeyContext.hashKey(key)) orelse return null;
            return table.index.slots[b];
        }
    };

    entries: std.ArrayList(Entry) = .empty,
    index: Index = .{},
    count: usize = 0,
    iterators: usize = 0,

    fn hashTag(h: u64) u8 {
        const b: u8 = @truncate(h >> 56);
        return if (b < 2) b + 2 else b;
    }

    fn normalizeKey(v: V) V {
        if (v.isNum() and v.asNum() == 0) return num(0.0);
        return v;
    }

    fn freeIndex(self: *MapTable) void {
        if (self.index.meta.len != 0) allocator.free(self.index.meta);
        if (self.index.slots.len != 0) allocator.free(self.index.slots);
        self.index.meta = &.{};
        self.index.slots = &.{};
        self.index.cap = 0;
        self.index.used = 0;
    }

    fn allocIndex(self: *MapTable, new_cap: usize) void {
        const meta = allocator.alloc(u8, new_cap) catch @panic("out of memory");
        const slots = allocator.alloc(u32, new_cap) catch @panic("out of memory");
        @memset(meta, ctrl_empty);
        self.index.meta = meta;
        self.index.slots = slots;
        self.index.cap = new_cap;
        self.index.used = 0;
    }

    fn nextCapFor(live: usize) usize {
        var c: usize = min_cap;
        const needed = (live * 4) / 3 + 1;
        while (c < needed) c <<= 1;
        return c;
    }

    fn needGrow(self: *const MapTable) bool {
        return self.index.cap == 0 or (self.index.used + 1) * 4 >= self.index.cap * 3;
    }

    fn insertNew(self: *MapTable, h: u64, entry_idx: usize) void {
        const mask = self.index.cap - 1;
        var idx: usize = @intCast(h & mask);
        while (self.index.meta[idx] >= 2) idx = (idx + 1) & mask;
        if (self.index.meta[idx] == ctrl_empty) self.index.used += 1;
        self.index.meta[idx] = hashTag(h);
        self.index.slots[idx] = @intCast(entry_idx);
    }

    fn rebuildIndex(self: *MapTable, new_cap: usize) void {
        if (new_cap == self.index.cap and self.index.cap != 0) {
            @memset(self.index.meta, ctrl_empty);
            self.index.used = 0;
        } else {
            self.freeIndex();
            self.allocIndex(new_cap);
        }

        for (self.entries.items, 0..) |row, i| {
            if (!row.active) continue;
            self.insertNew(KeyContext.hashKey(row.key), i);
        }
    }

    fn growOrRehash(self: *MapTable) void {
        const new_cap = if (self.index.cap == 0)
            min_cap
        else if (self.count * 2 <= self.index.cap)
            self.index.cap
        else
            self.index.cap << 1;
        self.rebuildIndex(new_cap);
    }

    fn findBucket(self: *const MapTable, key: V, h: u64) ?usize {
        if (self.index.cap == 0) return null;
        const mask = self.index.cap - 1;
        const tag = hashTag(h);
        var idx: usize = @intCast(h & mask);
        while (true) {
            const m = self.index.meta[idx];
            if (m == ctrl_empty) return null;
            if (m == tag) {
                const eidx: usize = self.index.slots[idx];
                if (self.entries.items[eidx].key.sameValueZero(key)) return idx;
            }

            idx = (idx + 1) & mask;
        }
    }

    fn appendNew(self: *MapTable, k: V, value: V, is_set: bool, h: u64) void {
        const stored_key = k.read();
        const stored_val: V = if (is_set) .undef else value.read();
        self.entries.append(
            allocator,
            .{ .active = true, .key = stored_key, .value = stored_val },
        ) catch @panic("out of memory");
        self.insertNew(h, self.entries.items.len - 1);
        self.count += 1;
    }

    fn deinit(self: *MapTable) void {
        for (self.entries.items) |row| {
            if (!row.active) continue;
            row.key.drop();
            row.value.drop();
        }

        self.entries.deinit(allocator);
        self.freeIndex();
        allocator.destroy(self);
    }

    fn clone(self: *MapTable) *MapTable {
        const copy = allocator.create(MapTable) catch @panic("out of memory");
        copy.* = .{};
        if (self.count == 0) return copy;
        copy.entries.ensureTotalCapacity(allocator, self.count) catch @panic("out of memory");
        copy.allocIndex(nextCapFor(self.count));
        for (self.entries.items) |row| {
            if (!row.active) continue;
            const k = row.key.read();
            const v = row.value.read();
            copy.entries.appendAssumeCapacity(.{ .active = true, .key = k, .value = v });
            const idx = copy.entries.items.len - 1;
            copy.insertNew(KeyContext.hashKey(copy.entries.items[idx].key), idx);
            copy.count += 1;
        }

        return copy;
    }

    fn compact(self: *MapTable) void {
        if (self.iterators != 0) return;
        if (self.count == 0) {
            self.entries.clearRetainingCapacity();
            if (self.index.cap != 0) {
                @memset(self.index.meta, ctrl_empty);
                self.index.used = 0;
            }

            return;
        }

        if (self.entries.items.len <= 64 or self.count * 4 >= self.entries.items.len) return;
        var write: usize = 0;
        for (self.entries.items) |row| {
            if (!row.active) continue;
            self.entries.items[write] = row;
            write += 1;
        }

        self.entries.items.len = write;
        self.rebuildIndex(nextCapFor(self.count));
    }

    fn set(self: *MapTable, owner: *Collection, key: V, value: V, is_set: bool) void {
        if (comptime @hasDecl(feat, "strict_acyclic") and feat.strict_acyclic) {
            if (key.storage()) |node| {
                Collection.epoch += 1;
                if (node.reaches(owner)) fail("cyclic reference");
            }

            if (!is_set) {
                if (value.storage()) |node| {
                    Collection.epoch += 1;
                    if (node.reaches(owner)) fail("cyclic reference");
                }
            }
        }

        const k = normalizeKey(key);
        const h = KeyContext.hashKey(k);
        if (self.index.cap == 0) {
            self.growOrRehash();
            self.appendNew(k, value, is_set, h);
            return;
        }

        const mask = self.index.cap - 1;
        const tag = hashTag(h);
        var idx: usize = @intCast(h & mask);
        var first_tomb: ?usize = null;
        while (true) {
            const m = self.index.meta[idx];
            if (m == ctrl_empty) {
                if (first_tomb == null and self.needGrow()) {
                    self.growOrRehash();
                    self.appendNew(k, value, is_set, h);
                    return;
                }

                const target = first_tomb orelse idx;
                const stored_key = k.read();
                const stored_val: V = if (is_set) .undef else value.read();
                self.entries.append(
                    allocator,
                    .{ .active = true, .key = stored_key, .value = stored_val },
                ) catch @panic("out of memory");
                if (first_tomb == null) self.index.used += 1;
                self.index.meta[target] = tag;
                self.index.slots[target] = @intCast(self.entries.items.len - 1);
                self.count += 1;
                return;
            }

            if (m == ctrl_tomb) {
                if (first_tomb == null) first_tomb = idx;
            } else if (m == tag) {
                const eidx: usize = self.index.slots[idx];
                if (self.entries.items[eidx].key.sameValueZero(k)) {
                    if (!is_set) self.entries.items[eidx].value.replace(value.read());
                    return;
                }
            }

            idx = (idx + 1) & mask;
        }
    }

    fn get(self: *MapTable, key: V) V {
        const b = self.findBucket(key, KeyContext.hashKey(key)) orelse return .undef;
        return self.entries.items[self.index.slots[b]].value.read();
    }

    fn has(self: *MapTable, key: V) bool {
        return self.findBucket(key, KeyContext.hashKey(key)) != null;
    }

    fn delete(self: *MapTable, key: V) bool {
        const b = self.findBucket(key, KeyContext.hashKey(key)) orelse return false;
        const slot = &self.entries.items[self.index.slots[b]];
        self.index.meta[b] = ctrl_tomb;
        slot.active = false;
        slot.key.drop();
        slot.value.drop();
        slot.key = .undef;
        slot.value = .undef;
        self.count -= 1;
        self.compact();
        return true;
    }

    fn clear(self: *MapTable) void {
        for (self.entries.items) |*slot| {
            if (!slot.active) continue;
            slot.active = false;
            slot.key.drop();
            slot.value.drop();
            slot.key = .undef;
            slot.value = .undef;
        }

        if (self.index.cap != 0) {
            @memset(self.index.meta, ctrl_empty);
            self.index.used = 0;
        }

        self.count = 0;
        if (self.iterators == 0) self.entries.clearRetainingCapacity();
    }
};
