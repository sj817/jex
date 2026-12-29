// Native Map, Set and single-pass stateful iterators.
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
            .collection => |c| blk: {
                if (comptime feat.bigint) if (c.kind == .bigint) break :blk c.data.bigint.?.hash();
                if (comptime feat.symbol) if (c.kind == .symbol) break :blk std.hash.Wyhash.hash(7, std.mem.asBytes(&c.data.symbol.?.id));
                break :blk std.hash.Wyhash.hash(3, std.mem.asBytes(&c.id));
            },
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
    target: ?*Collection = null,
    mode: IterMode = .values,
    regex: ?*RegexObject = null,
    input_v: V = .undef,
    input_u16: []u16 = &.{},
    str_v: V = .undef,
    cursor: usize = 0,
    done: bool = false,

    fn finish(self: *IterState) void {
        if (self.done) return;
        self.done = true;
        if (self.str_v != .undef) {
            self.str_v.drop();
            self.str_v = .undef;
        }
        if (comptime feat.regex) if (self.regex) |re| {
            re.deinit();
            self.regex = null;
            allocator.free(self.input_u16);
            self.input_u16 = &.{};
            self.input_v.drop();
            self.input_v = .undef;
        };
        if (self.target) |t| {
            if (t.kind == .map or t.kind == .set) {
                t.data.table.?.iterators -= 1;
                t.data.table.?.compact();
            }
            t.drop();
            self.target = null;
        }
    }
    fn deinit(self: *IterState) void {
        self.finish();
        allocator.destroy(self);
    }
    fn step(self: *IterState) ?V {
        if (self.done) return null;
        if (self.str_v == .str) {
            const bytes = self.str_v.str.bytes;
            if (self.cursor >= bytes.len) {
                self.finish();
                return null;
            }
            const start = self.cursor;
            self.cursor += std.unicode.utf8ByteSequenceLength(bytes[start]) catch fail("invalid UTF-8");
            return String.adopt(allocator.dupe(u8, bytes[start..self.cursor]) catch @panic("out of memory"));
        }
        if (comptime feat.regex) if (self.regex) |re| {
            if (self.cursor > self.input_u16.len) {
                self.finish();
                return null;
            }
            const m = RegexVm.execAt(re, self.input_u16, self.cursor, re.flags.sticky) orelse {
                self.finish();
                return null;
            };
            defer m.deinit();
            self.cursor = if (m.end == m.start)
                RegexBuiltin.advanceIndex(self.input_u16, m.end, re.flags.isUnicode())
            else
                m.end;
            return RegexBuiltin.buildMatchArray(self.input_v, self.input_u16, m);
        };
        const t = self.target.?;
        switch (t.kind) {
            .array => {
                if (self.cursor >= t.items.len) {
                    self.finish();
                    return null;
                }
                const i = self.cursor;
                self.cursor += 1;
                return switch (self.mode) {
                    .keys => Builtins.size(i),
                    .values => t.items[i].read(),
                    .entries => Collection.make(true, &.{ Builtins.size(i), t.items[i].read() }),
                };
            },
            .bytes => if (comptime feat.binary) {
                const slice = t.data.bytes.?.slice();
                if (self.cursor >= slice.len) {
                    self.finish();
                    return null;
                }
                const i = self.cursor;
                self.cursor += 1;
                const val = num(@floatFromInt(slice[i]));
                return switch (self.mode) {
                    .keys => Builtins.size(i),
                    .values => val,
                    .entries => Collection.make(true, &.{ Builtins.size(i), val }),
                };
            } else unreachable,
            .typed_array => if (comptime feat.binary) {
                const ta = t.data.typed_array.?;
                if (self.cursor >= ta.len) {
                    self.finish();
                    return null;
                }
                const i = self.cursor;
                self.cursor += 1;
                const val = if (BigIntTypedArray.isBigIntKind(ta.elem_kind)) BigIntTypedArray.readElemV(ta, i) else num(ta.getElem(i));
                return switch (self.mode) {
                    .keys => blk: {
                        val.drop();
                        break :blk Builtins.size(i);
                    },
                    .values => val,
                    .entries => Collection.make(true, &.{ Builtins.size(i), val }),
                };
            } else unreachable,
            .map, .set => {
                const table = t.data.table.?;
                while (self.cursor < table.entries.items.len) {
                    const row = table.entries.items[self.cursor];
                    self.cursor += 1;
                    if (!row.active) continue;
                    if (t.kind == .set) {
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
            .search_params => if (comptime feat.url) {
                const pairs = t.data.search_params.?.entries.items;
                if (self.cursor >= pairs.len) {
                    self.finish();
                    return null;
                }
                const row = pairs[self.cursor];
                self.cursor += 1;
                return switch (self.mode) {
                    .keys => String.adopt(allocator.dupe(u8, row.key) catch @panic("out of memory")),
                    .values => String.adopt(allocator.dupe(u8, row.value) catch @panic("out of memory")),
                    .entries => Collection.make(true, &.{
                        String.adopt(allocator.dupe(u8, row.key) catch @panic("out of memory")),
                        String.adopt(allocator.dupe(u8, row.value) catch @panic("out of memory")),
                    }),
                };
            } else unreachable,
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
            result.collection.data.table.?.set(result.collection, k, v, false);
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
            result.collection.data.table.?.set(result.collection, item, .undef, true);
        }
        return result;
    }
    fn tableForEach(owner: *Collection, is_set: bool, args: []const V) V {
        const cb = Builtins.arg(args, 0);
        if (cb != .callable) fail("collection callback must be a function");
        if (args.len > 1 and args[1] != .undef) fail("forEach thisArg is not supported");
        const fn_value = cb.callable;
        const original = V{ .collection = owner };
        const table = owner.data.table.?;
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
        const table = c.data.table.?;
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
        if (comptime feat.obj_extra) if (SetExtra.setMethodExtra(name, base, args)) |res| return res;
        const c = base.collection;
        const table = c.data.table.?;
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
            return base.collection.data.iter.?.nextObject();
        }
        fail("unsupported iterator method");
    }
};
