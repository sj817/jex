// Native Map, Set, iterators, Object.* and Array.from / Array.of built-ins.
// Embedded into the generated Zig program alongside runtime.zig and builtins.zig.
const IterMode = enum { keys, values, entries };

const KeyContext = struct {
    pub fn hash(_: KeyContext, key: V) u64 {
        return switch (key) {
            .undef => 0x9e3779b97f4a7c15,
            .nil => 0xbf58476d1ce4e5b9,
            .boolean => |b| if (b) 0x94d049bb133111eb else 0x517cc1b727220a95,
            .num => |n| blk: {
                const bits: u64 = if (std.math.isNan(n)) 0x7ff8000000000000 else if (n == 0) 0 else @bitCast(n);
                break :blk std.hash.Wyhash.hash(1, std.mem.asBytes(&bits));
            },
            .str => |s| std.hash.Wyhash.hash(2, s.bytes),
            .collection => |c| std.hash.Wyhash.hash(3, std.mem.asBytes(&c.id)),
            .callable => |c| if (c.env) |env|
                std.hash.Wyhash.hash(4, std.mem.asBytes(&env.id))
            else
                std.hash.Wyhash.hash(5, std.mem.asBytes(&c.named)),
        };
    }
    pub fn eql(_: KeyContext, a: V, b: V) bool {
        return a.sameValueZero(b);
    }
};

// Insertion-ordered table backed by a tombstone array plus an O(1) hash index.
// Live iterators increment `iterators` so deletions during iteration preserve
// cursor positions and newly appended entries remain visible.
const MapTable = struct {
    const Entry = struct { active: bool, key: V, value: V };

    entries: std.ArrayList(Entry) = .empty,
    index: std.HashMapUnmanaged(V, usize, KeyContext, 80) = .empty,
    count: usize = 0,
    iterators: usize = 0,

    fn normalizeKey(v: V) V {
        return if (v == .num and v.num == 0) num(0.0) else v;
    }
    fn deinit(self: *MapTable) void {
        for (self.entries.items) |row| {
            if (!row.active) continue;
            row.key.drop();
            row.value.drop();
        }
        self.entries.deinit(allocator);
        self.index.deinit(allocator);
        allocator.destroy(self);
    }
    fn clone(self: *MapTable) *MapTable {
        const copy = allocator.create(MapTable) catch @panic("out of memory");
        copy.* = .{};
        for (self.entries.items) |row| {
            if (!row.active) continue;
            const k = row.key.read();
            const v = row.value.read();
            copy.entries.append(allocator, .{ .active = true, .key = k, .value = v }) catch @panic("out of memory");
            const idx = copy.entries.items.len - 1;
            copy.index.put(allocator, copy.entries.items[idx].key, idx) catch @panic("out of memory");
            copy.count += 1;
        }
        return copy;
    }
    fn compact(self: *MapTable) void {
        if (self.iterators != 0) return;
        if (self.count == 0) {
            self.entries.clearRetainingCapacity();
            self.index.clearRetainingCapacity();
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
        self.index.clearRetainingCapacity();
        for (self.entries.items, 0..) |row, i| {
            self.index.put(allocator, row.key, i) catch @panic("out of memory");
        }
    }
    fn set(self: *MapTable, owner: *Collection, key: V, value: V, is_set: bool) void {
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
        const k = normalizeKey(key);
        if (self.index.get(k)) |idx| {
            if (!is_set) self.entries.items[idx].value.replace(value.read());
            return;
        }
        const stored_key = k.read();
        const stored_val: V = if (is_set) .undef else value.read();
        self.entries.append(allocator, .{ .active = true, .key = stored_key, .value = stored_val }) catch @panic("out of memory");
        const idx = self.entries.items.len - 1;
        self.index.put(allocator, self.entries.items[idx].key, idx) catch @panic("out of memory");
        self.count += 1;
    }
    fn get(self: *MapTable, key: V) V {
        const idx = self.index.get(key) orelse return .undef;
        return self.entries.items[idx].value.read();
    }
    fn has(self: *MapTable, key: V) bool {
        return self.index.contains(key);
    }
    fn delete(self: *MapTable, key: V) bool {
        const kv = self.index.fetchRemove(key) orelse return false;
        const slot = &self.entries.items[kv.value];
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
        self.index.clearRetainingCapacity();
        self.count = 0;
        if (self.iterators == 0) self.entries.clearRetainingCapacity();
    }
};

const IterState = struct {
    target: *Collection,
    mode: IterMode,
    cursor: usize = 0,
    done: bool = false,

    fn finish(self: *IterState) void {
        if (self.done) return;
        self.done = true;
        if (self.target.kind == .map or self.target.kind == .set) {
            self.target.table.?.iterators -= 1;
            self.target.table.?.compact();
        }
        self.target.drop();
    }
    fn deinit(self: *IterState) void {
        self.finish();
        allocator.destroy(self);
    }
    fn step(self: *IterState) ?V {
        if (self.done) return null;
        switch (self.target.kind) {
            .array => {
                if (self.cursor >= self.target.items.len) {
                    self.finish();
                    return null;
                }
                const i = self.cursor;
                self.cursor += 1;
                return switch (self.mode) {
                    .keys => Builtins.size(i),
                    .values => self.target.items[i].read(),
                    .entries => Collection.make(true, &.{ Builtins.size(i), self.target.items[i].read() }),
                };
            },
            .map, .set => {
                const table = self.target.table.?;
                while (self.cursor < table.entries.items.len) {
                    const row = table.entries.items[self.cursor];
                    self.cursor += 1;
                    if (!row.active) continue;
                    if (self.target.kind == .set) {
                        return switch (self.mode) {
                            .keys, .values => row.key.read(),
                            .entries => Collection.make(true, &.{ row.key.read(), row.key.read() }),
                        };
                    }
                    return switch (self.mode) {
                        .keys => row.key.read(),
                        .values => row.value.read(),
                        .entries => Collection.make(true, &.{ row.key.read(), row.value.read() }),
                    };
                }
                self.finish();
                return null;
            },
            else => unreachable,
        }
    }
    fn nextObject(self: *IterState) V {
        if (self.step()) |value| {
            return Collection.make(false, &.{ str("value"), value, str("done"), boolean(false) });
        }
        return Collection.make(false, &.{ str("value"), .undef, str("done"), boolean(true) });
    }
};

const Collections = struct {
    const eq = std.mem.eql;
    const IndexPair = struct { index: u32, pos: usize };

    fn arrayIndex(key: []const u8) ?u32 {
        if (key.len == 0 or key.len > 10) return null;
        if (key.len > 1 and key[0] == '0') return null;
        for (key) |c| if (c < '0' or c > '9') return null;
        const n = std.fmt.parseInt(u64, key, 10) catch return null;
        return if (n < 0xFFFFFFFF) @intCast(n) else null;
    }
    fn lessIndex(_: void, a: IndexPair, b: IndexPair) bool {
        return a.index < b.index;
    }
    // ECMA-262 OrdinaryOwnPropertyKeys: ascending canonical array indices first,
    // followed by all other string keys in chronological insertion order.
    fn ownIndices(items: []const V) []usize {
        const count = items.len / 2;
        const order = allocator.alloc(usize, count) catch @panic("out of memory");
        var numeric_count: usize = 0;
        var i: usize = 0;
        while (i < items.len) : (i += 2) {
            if (arrayIndex(items[i].str.bytes) != null) numeric_count += 1;
        }
        if (numeric_count == 0) {
            for (0..count) |k| order[k] = k * 2;
            return order;
        }
        const indices = allocator.alloc(IndexPair, numeric_count) catch @panic("out of memory");
        defer allocator.free(indices);
        var ni: usize = 0;
        var si: usize = numeric_count;
        i = 0;
        while (i < items.len) : (i += 2) {
            if (arrayIndex(items[i].str.bytes)) |idx| {
                indices[ni] = .{ .index = idx, .pos = i };
                ni += 1;
            } else {
                order[si] = i;
                si += 1;
            }
        }
        std.mem.sort(IndexPair, indices, {}, lessIndex);
        for (indices, 0..) |pair, k| order[k] = pair.pos;
        return order;
    }
    fn indexKey(i: usize) V {
        var buf: [32]u8 = undefined;
        const text = std.fmt.bufPrint(&buf, "{d}", .{i}) catch unreachable;
        return String.adopt(allocator.dupe(u8, text) catch @panic("out of memory"));
    }
    fn keyString(v: V) V {
        if (v == .str) return v.read();
        var buf: [64]u8 = undefined;
        const text = Collection.property(v, &buf);
        return String.adopt(allocator.dupe(u8, text) catch @panic("out of memory"));
    }

    fn mapNew(args: []const V) V {
        defer Builtins.release(args);
        const result = Collection.makeTable(.map);
        const src = Builtins.arg(args, 0);
        if (src == .undef or src == .nil) return result;
        if (!Iterator.canIterate(src)) {
            result.drop();
            return Flow.throwError("TypeError", "Map input is not iterable");
        }
        var iter = Iterator.initBorrowed(src);
        defer iter.deinit();
        while (iter.next()) |pair| {
            defer pair.drop();
            if (pair != .collection or (pair.collection.kind != .array and pair.collection.kind != .object)) {
                result.drop();
                return Flow.throwError("TypeError", "Iterator value is not an entry object");
            }
            const k = Collection.getBorrowed(pair, num(0));
            defer k.drop();
            const v = Collection.getBorrowed(pair, num(1));
            defer v.drop();
            result.collection.table.?.set(result.collection, k, v, false);
        }
        return result;
    }
    fn setNew(args: []const V) V {
        defer Builtins.release(args);
        const result = Collection.makeTable(.set);
        const src = Builtins.arg(args, 0);
        if (src == .undef or src == .nil) return result;
        if (!Iterator.canIterate(src)) {
            result.drop();
            return Flow.throwError("TypeError", "Set input is not iterable");
        }
        var iter = Iterator.initBorrowed(src);
        defer iter.deinit();
        while (iter.next()) |item| {
            defer item.drop();
            result.collection.table.?.set(result.collection, item, .undef, true);
        }
        return result;
    }
    fn tableForEach(owner: *Collection, is_set: bool, args: []const V) V {
        const cb = Builtins.arg(args, 0);
        if (cb != .callable) fail("collection callback must be a function");
        if (args.len > 1 and args[1] != .undef) fail("forEach thisArg is not supported");
        const fn_value = cb.callable;
        const original = V{ .collection = owner };
        const table = owner.table.?;
        table.iterators += 1;
        defer {
            table.iterators -= 1;
            table.compact();
        }
        var cursor: usize = 0;
        while (cursor < table.entries.items.len) {
            const row = table.entries.items[cursor];
            cursor += 1;
            if (!row.active) continue;
            const k = row.key.read();
            defer k.drop();
            const v = if (is_set) k.read() else row.value.read();
            defer v.drop();
            const res = fn_value.callback(&.{ v, k, original });
            res.drop();
            if (pending != null) return .undef;
        }
        return .undef;
    }
    fn mapMethod(comptime name: []const u8, base: V, args: []const V) V {
        const c = base.collection;
        const table = c.table.?;
        if (comptime eq(u8, name, "set")) {
            if (!use_arc) fail("collection mutation requires ARC");
            table.set(c, Builtins.arg(args, 0), Builtins.arg(args, 1), false);
            return base.read();
        }
        if (comptime eq(u8, name, "get")) return table.get(Builtins.arg(args, 0));
        if (comptime eq(u8, name, "has")) return boolean(table.has(Builtins.arg(args, 0)));
        if (comptime eq(u8, name, "delete")) {
            if (!use_arc) fail("collection mutation requires ARC");
            return boolean(table.delete(Builtins.arg(args, 0)));
        }
        if (comptime eq(u8, name, "clear")) {
            if (!use_arc) fail("collection mutation requires ARC");
            table.clear();
            return .undef;
        }
        if (comptime eq(u8, name, "keys")) return Collection.makeIterator(c, .keys);
        if (comptime eq(u8, name, "values")) return Collection.makeIterator(c, .values);
        if (comptime eq(u8, name, "entries")) return Collection.makeIterator(c, .entries);
        if (comptime eq(u8, name, "forEach")) return tableForEach(c, false, args);
        fail("unsupported Map method");
    }
    fn setMethod(comptime name: []const u8, base: V, args: []const V) V {
        const c = base.collection;
        const table = c.table.?;
        if (comptime eq(u8, name, "add")) {
            if (!use_arc) fail("collection mutation requires ARC");
            table.set(c, Builtins.arg(args, 0), .undef, true);
            return base.read();
        }
        if (comptime eq(u8, name, "has")) return boolean(table.has(Builtins.arg(args, 0)));
        if (comptime eq(u8, name, "delete")) {
            if (!use_arc) fail("collection mutation requires ARC");
            return boolean(table.delete(Builtins.arg(args, 0)));
        }
        if (comptime eq(u8, name, "clear")) {
            if (!use_arc) fail("collection mutation requires ARC");
            table.clear();
            return .undef;
        }
        if (comptime eq(u8, name, "keys")) return Collection.makeIterator(c, .keys);
        if (comptime eq(u8, name, "values")) return Collection.makeIterator(c, .values);
        if (comptime eq(u8, name, "entries")) return Collection.makeIterator(c, .entries);
        if (comptime eq(u8, name, "forEach")) return tableForEach(c, true, args);
        fail("unsupported Set method");
    }
    fn iteratorMethod(comptime name: []const u8, base: V) V {
        if (comptime eq(u8, name, "next")) {
            if (!use_arc) fail("iterator mutation requires ARC");
            return base.collection.iter.?.nextObject();
        }
        fail("unsupported iterator method");
    }

    fn objectEnum(comptime mode: IterMode, args: []const V) V {
        defer Builtins.release(args);
        const obj = Builtins.arg(args, 0);
        if (obj == .nil or obj == .undef)
            return Flow.throwError("TypeError", "Cannot convert undefined or null to object");
        var out_items: std.ArrayList(V) = .empty;
        defer out_items.deinit(allocator);
        if (obj == .str) {
            const s = Builtins.units(obj.str.bytes);
            defer allocator.free(s);
            for (0..s.len) |i| {
                const item: V = switch (mode) {
                    .keys => indexKey(i),
                    .values => Builtins.fromUnits(s[i..][0..1]),
                    .entries => Collection.make(true, &.{ indexKey(i), Builtins.fromUnits(s[i..][0..1]) }),
                };
                out_items.append(allocator, item) catch @panic("out of memory");
            }
            return Collection.make(true, out_items.items);
        }
        if (obj != .collection) return Collection.make(true, &.{});
        const c = obj.collection;
        switch (c.kind) {
            .array => {
                for (c.items, 0..) |val, i| {
                    const item: V = switch (mode) {
                        .keys => indexKey(i),
                        .values => val.read(),
                        .entries => Collection.make(true, &.{ indexKey(i), val.read() }),
                    };
                    out_items.append(allocator, item) catch @panic("out of memory");
                }
            },
            .object => {
                if (!c.is_error) {
                    const order = ownIndices(c.items);
                    defer allocator.free(order);
                    for (order) |pos| {
                        const k = c.items[pos];
                        const val = c.items[pos + 1];
                        const item: V = switch (mode) {
                            .keys => k.read(),
                            .values => val.read(),
                            .entries => Collection.make(true, &.{ k.read(), val.read() }),
                        };
                        out_items.append(allocator, item) catch @panic("out of memory");
                    }
                }
            },
            .map, .set, .iterator => {},
        }
        return Collection.make(true, out_items.items);
    }
    fn objectFromEntries(args: []const V) V {
        defer Builtins.release(args);
        const src = Builtins.arg(args, 0);
        if (!Iterator.canIterate(src))
            return Flow.throwError("TypeError", "Object.fromEntries input is not iterable");
        var pack: Pack = .{};
        defer pack.free();
        var iter = Iterator.initBorrowed(src);
        defer iter.deinit();
        while (iter.next()) |pair| {
            defer pair.drop();
            if (pair != .collection or (pair.collection.kind != .array and pair.collection.kind != .object)) {
                Builtins.release(pack.values.items);
                return Flow.throwError("TypeError", "Iterator value is not an entry object");
            }
            const raw_key = Collection.getBorrowed(pair, num(0));
            defer raw_key.drop();
            const val = Collection.getBorrowed(pair, num(1));
            pack.field(keyString(raw_key), val);
        }
        return Collection.make(false, pack.values.items);
    }
    fn objectAssign(args: []const V) V {
        defer Builtins.release(args);
        const target = Builtins.arg(args, 0);
        if (target == .nil or target == .undef)
            return Flow.throwError("TypeError", "Cannot convert undefined or null to object");
        if (target != .collection or target.collection.kind != .object)
            fail("Object.assign target must be a plain object or instance");
        const dst = target.collection;
        for (args[1..]) |src| {
            if (src == .nil or src == .undef) continue;
            if (src == .str) {
                const s = Builtins.units(src.str.bytes);
                defer allocator.free(s);
                for (0..s.len) |i| dst.assignProp(indexKey(i), Builtins.fromUnits(s[i..][0..1]));
                continue;
            }
            if (src != .collection) continue;
            const sc = src.collection;
            switch (sc.kind) {
                .array => {
                    for (sc.items, 0..) |item, i| dst.assignProp(indexKey(i), item.read());
                },
                .object => {
                    if (sc.is_error or sc.id == dst.id) continue;
                    const order = ownIndices(sc.items);
                    defer allocator.free(order);
                    for (order) |pos| dst.assignProp(sc.items[pos].read(), sc.items[pos + 1].read());
                },
                .map, .set, .iterator => {},
            }
        }
        return target.read();
    }
    fn objectHasOwn(args: []const V) V {
        defer Builtins.release(args);
        const obj = Builtins.arg(args, 0);
        if (obj == .nil or obj == .undef)
            return Flow.throwError("TypeError", "Cannot convert undefined or null to object");
        var buf: [64]u8 = undefined;
        const key = Collection.property(Builtins.arg(args, 1), &buf);
        if (obj == .str) {
            if (eq(u8, key, "length")) return boolean(true);
            if (arrayIndex(key)) |idx| {
                const len = std.unicode.calcUtf16LeLen(obj.str.bytes) catch fail("invalid UTF-8");
                return boolean(idx < len);
            }
            return boolean(false);
        }
        if (obj != .collection) return boolean(false);
        return switch (obj.collection.kind) {
            .array => boolean(eq(u8, key, "length") or obj.collection.lookup(key) != null),
            .object => boolean(obj.collection.lookup(key) != null),
            .map, .set, .iterator => boolean(false),
        };
    }
    fn objectIs(args: []const V) V {
        defer Builtins.release(args);
        return boolean(Builtins.arg(args, 0).sameValue(Builtins.arg(args, 1)));
    }
    fn arrayOf(args: []const V) V {
        defer Builtins.release(args);
        var pack: Pack = .{};
        defer pack.free();
        for (args) |item| pack.add(item.read());
        return Collection.make(true, pack.values.items);
    }
    fn arrayFrom(args: []const V) V {
        defer Builtins.release(args);
        const src = Builtins.arg(args, 0);
        if (src == .nil or src == .undef)
            return Flow.throwError("TypeError", "Cannot convert undefined or null to object");
        const map_arg = Builtins.arg(args, 1);
        const has_map = map_arg != .undef;
        if (has_map and map_arg != .callable)
            return Flow.throwError("TypeError", "Array.from mapFn must be a function");
        if (args.len > 2 and args[2] != .undef) fail("Array.from thisArg is not supported");
        var out_items: std.ArrayList(V) = .empty;
        defer out_items.deinit(allocator);
        if (Iterator.canIterate(src)) {
            var iter = Iterator.initBorrowed(src);
            defer iter.deinit();
            var idx: usize = 0;
            while (iter.next()) |item| {
                if (has_map) {
                    defer item.drop();
                    const mapped = map_arg.callable.callback(&.{ item, Builtins.size(idx) });
                    if (pending != null) {
                        mapped.drop();
                        Builtins.release(out_items.items);
                        return .undef;
                    }
                    out_items.append(allocator, mapped) catch @panic("out of memory");
                } else {
                    out_items.append(allocator, item) catch @panic("out of memory");
                }
                idx += 1;
            }
        } else if (src == .collection and src.collection.kind == .object) {
            const len_v = Collection.getBorrowed(src, str("length"));
            defer len_v.drop();
            const raw = if (len_v == .undef) 0.0 else Builtins.integer(len_v);
            const len: usize = if (raw <= 0 or !std.math.isFinite(raw)) 0 else @intFromFloat(@min(raw, 4294967295.0));
            for (0..len) |i| {
                const item = Collection.getBorrowed(src, Builtins.size(i));
                if (has_map) {
                    defer item.drop();
                    const mapped = map_arg.callable.callback(&.{ item, Builtins.size(i) });
                    if (pending != null) {
                        mapped.drop();
                        Builtins.release(out_items.items);
                        return .undef;
                    }
                    out_items.append(allocator, mapped) catch @panic("out of memory");
                } else {
                    out_items.append(allocator, item) catch @panic("out of memory");
                }
            }
        }
        return Collection.make(true, out_items.items);
    }
};
