// Native Map, Set and single-pass stateful iterators.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const feat = _zls.feat;
const BigIntTypedArray = _zls.BigIntTypedArray;
const Builtins = _zls.Builtins;
const Collection = _zls.Collection;
const Flow = _zls.Flow;
const Iterator = _zls.Iterator;
const RegexBuiltin = _zls.RegexBuiltin;
const RegexObject = _zls.RegexObject;
const RegexVm = _zls.RegexVm;
const SetExtra = _zls.SetExtra;
const String = _zls.String;
const V = _zls.V;
const boolean = _zls.boolean;
const fail = _zls.fail;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var pending: ?V = null;
// @jex-zls:end
pub const IterMode = enum { keys, values, entries };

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
                const bits: u64 = if (std.math.isNan(n)) 0x7ff8000000000000 else if (n == 0) 0 else @bitCast(n);
                break :blk mix64(bits);
            },
            .str => |s| mix64(String.hash(s)),
            .collection => |c| blk: {
                if (comptime feat.bigint) if (c.kind == .bigint) break :blk c.data.bigint.?.hash();
                if (comptime feat.symbol) if (c.kind == .symbol) break :blk mix64(@as(u64, c.data.symbol.?.id) ^ 0x517cc1b727220a95);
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
        return if (v.isNum() and v.asNum() == 0) num(0.0) else v;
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
        self.entries.append(allocator, .{ .active = true, .key = stored_key, .value = stored_val }) catch @panic("out of memory");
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
                self.entries.append(allocator, .{ .active = true, .key = stored_key, .value = stored_val }) catch @panic("out of memory");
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

pub const IterState = struct {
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
        if (!self.str_v.isUndef()) {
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
        if (self.str_v.isStr()) {
            const bytes = self.str_v.asStr().bytes;
            if (self.cursor >= bytes.len) {
                self.finish();
                return null;
            }
            const start = self.cursor;
            self.cursor += std.unicode.utf8ByteSequenceLength(bytes[start]) catch fail("invalid UTF-8");
            if (self.cursor > bytes.len) fail("invalid UTF-8");
            return String.sliceOf(self.str_v.asStr(), bytes[start..self.cursor]);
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

pub const Collections = struct {
    const eq = std.mem.eql;

    fn mapNew(args: []const V) V {
        defer Builtins.release(args);
        const result = Collection.makeTable(.map);
        const src = Builtins.arg(args, 0);
        if (src.isUndef() or src.isNil()) return result;
        if (!Iterator.canIterate(src)) {
            result.drop();
            return Flow.throwError("TypeError", "Map input is not iterable");
        }
        var iter = Iterator.initBorrowed(src);
        defer iter.deinit();
        while (iter.next()) |pair| {
            defer pair.drop();
            if (!pair.isCol() or (pair.asCol().kind != .array and pair.asCol().kind != .object)) {
                result.drop();
                return Flow.throwError("TypeError", "Iterator value is not an entry object");
            }
            const k = Collection.getBorrowed(pair, num(0));
            defer k.drop();
            const v = Collection.getBorrowed(pair, num(1));
            defer v.drop();
            result.asCol().data.table.?.set(result.asCol(), k, v, false);
        }
        return result;
    }
    fn setNew(args: []const V) V {
        defer Builtins.release(args);
        const result = Collection.makeTable(.set);
        const src = Builtins.arg(args, 0);
        if (src.isUndef() or src.isNil()) return result;
        if (!Iterator.canIterate(src)) {
            result.drop();
            return Flow.throwError("TypeError", "Set input is not iterable");
        }
        var iter = Iterator.initBorrowed(src);
        defer iter.deinit();
        while (iter.next()) |item| {
            defer item.drop();
            result.asCol().data.table.?.set(result.asCol(), item, .undef, true);
        }
        return result;
    }
    fn tableForEach(owner: *Collection, is_set: bool, args: []const V) V {
        const cb = Builtins.arg(args, 0);
        if (!cb.isCall()) fail("collection callback must be a function");
        if (args.len > 1 and !args[1].isUndef()) fail("forEach thisArg is not supported");
        const fn_value = cb.asCall();
        const original = V.makeCol(owner);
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
        const c = base.asCol();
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
        const c = base.asCol();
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
            return base.asCol().data.iter.?.nextObject();
        }
        fail("unsupported iterator method");
    }
};
