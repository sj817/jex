// Deterministic zero-GC WeakMap and WeakSet runtime gated by feat.weak.
// Keys are tracked by stable identity without strong references; when a keyed
// object is freed by ARC, WeakRuntime notifies every live WeakTable to drop it.
const WeakTable = struct {
    is_set: bool,
    entries: std.AutoHashMapUnmanaged(u64, V) = .empty,

    fn create(is_set: bool) *WeakTable {
        const self = allocator.create(WeakTable) catch @panic("out of memory");
        self.* = .{ .is_set = is_set };
        WeakRuntime.register(self);
        return self;
    }

    fn deinit(self: *WeakTable) void {
        WeakRuntime.unregister(self);
        var it = self.entries.iterator();
        while (it.next()) |kv| kv.value_ptr.*.drop();
        self.entries.deinit(allocator);
        allocator.destroy(self);
    }

    fn reaches(self: *WeakTable, target: *Collection) bool {
        if (self.is_set) return false;
        var it = self.entries.iterator();
        while (it.next()) |kv| {
            if (kv.value_ptr.*.storage()) |node| if (node.reaches(target)) return true;
        }
        return false;
    }

    fn keyId(key: V, mark_weak: bool) ?u64 {
        if (key == .collection) {
            if (mark_weak) key.collection.has_weak = true;
            return key.collection.id;
        }
        if (key == .callable) {
            if (key.callable.env) |env| {
                if (mark_weak) env.has_weak = true;
                return env.id;
            }
            return 0x8000_0000_0000_0000 | @as(u64, @intCast(key.callable.named));
        }
        return null;
    }

    fn set(self: *WeakTable, owner: *Collection, key: V, value: V) bool {
        const id = keyId(key, true) orelse return false;
        if (!self.is_set) {
            if (value.storage()) |node| {
                Collection.epoch += 1;
                if (node.reaches(owner)) fail("cyclic reference");
            }
        }
        if (self.entries.getPtr(id)) |existing| {
            if (!self.is_set) existing.replace(value.read());
            return true;
        }
        const stored: V = if (self.is_set) .undef else value.read();
        self.entries.put(allocator, id, stored) catch @panic("out of memory");
        return true;
    }

    fn get(self: *WeakTable, key: V) V {
        const id = keyId(key, false) orelse return .undef;
        const val = self.entries.get(id) orelse return .undef;
        return val.read();
    }

    fn has(self: *WeakTable, key: V) bool {
        const id = keyId(key, false) orelse return false;
        return self.entries.contains(id);
    }

    fn delete(self: *WeakTable, key: V) bool {
        const id = keyId(key, false) orelse return false;
        const kv = self.entries.fetchRemove(id) orelse return false;
        kv.value.drop();
        return true;
    }

    fn onKeyFreed(self: *WeakTable, id: u64) void {
        if (self.entries.fetchRemove(id)) |kv| kv.value.drop();
    }
};

const WeakRuntime = struct {
    var tables: std.ArrayList(*WeakTable) = .empty;

    fn register(t: *WeakTable) void {
        tables.append(allocator, t) catch @panic("out of memory");
    }

    fn unregister(t: *WeakTable) void {
        for (tables.items, 0..) |item, i| {
            if (item == t) {
                _ = tables.swapRemove(i);
                return;
            }
        }
    }

    fn onObjectFreed(id: u64) void {
        var i = tables.items.len;
        while (i > 0) {
            i -= 1;
            if (i < tables.items.len) tables.items[i].onKeyFreed(id);
        }
    }

    fn cleanup() void {
        tables.deinit(allocator);
        tables = .empty;
    }
};

const WeakCollections = struct {
    const eq = std.mem.eql;

    fn weakMapNew(args: []const V) V {
        if (!use_arc) fail("WeakMap requires ARC");
        defer Builtins.release(args);
        const result = Collection.makePtr(.weak_map, "weak_table", WeakTable.create(false));
        const src = Builtins.arg(args, 0);
        if (src == .undef or src == .nil) return result;
        if (!Iterator.canIterate(src)) {
            result.drop();
            return Flow.throwError("TypeError", "WeakMap input is not iterable");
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
            if (!result.collection.data.weak_table.?.set(result.collection, k, v)) {
                result.drop();
                return Flow.throwError("TypeError", "Invalid value used as weak map key");
            }
        }
        return result;
    }

    fn weakSetNew(args: []const V) V {
        if (!use_arc) fail("WeakSet requires ARC");
        defer Builtins.release(args);
        const result = Collection.makePtr(.weak_set, "weak_table", WeakTable.create(true));
        const src = Builtins.arg(args, 0);
        if (src == .undef or src == .nil) return result;
        if (!Iterator.canIterate(src)) {
            result.drop();
            return Flow.throwError("TypeError", "WeakSet input is not iterable");
        }
        var iter = Iterator.initBorrowed(src);
        defer iter.deinit();
        while (iter.next()) |item| {
            defer item.drop();
            if (!result.collection.data.weak_table.?.set(result.collection, item, .undef)) {
                result.drop();
                return Flow.throwError("TypeError", "Invalid value used in weak set");
            }
        }
        return result;
    }

    fn weakMapMethod(comptime name: []const u8, base: V, args: []const V) V {
        const c = base.collection;
        const wt = c.data.weak_table.?;
        if (comptime eq(u8, name, "set")) {
            if (!use_arc) fail("WeakMap requires ARC");
            if (!wt.set(c, Builtins.arg(args, 0), Builtins.arg(args, 1)))
                return Flow.throwError("TypeError", "Invalid value used as weak map key");
            return base.read();
        }
        if (comptime eq(u8, name, "get")) return wt.get(Builtins.arg(args, 0));
        if (comptime eq(u8, name, "has")) return boolean(wt.has(Builtins.arg(args, 0)));
        if (comptime eq(u8, name, "delete")) {
            if (!use_arc) fail("WeakMap requires ARC");
            return boolean(wt.delete(Builtins.arg(args, 0)));
        }
        fail("unsupported WeakMap method");
    }

    fn weakSetMethod(comptime name: []const u8, base: V, args: []const V) V {
        const c = base.collection;
        const wt = c.data.weak_table.?;
        if (comptime eq(u8, name, "add")) {
            if (!use_arc) fail("WeakSet requires ARC");
            if (!wt.set(c, Builtins.arg(args, 0), .undef))
                return Flow.throwError("TypeError", "Invalid value used in weak set");
            return base.read();
        }
        if (comptime eq(u8, name, "has")) return boolean(wt.has(Builtins.arg(args, 0)));
        if (comptime eq(u8, name, "delete")) {
            if (!use_arc) fail("WeakSet requires ARC");
            return boolean(wt.delete(Builtins.arg(args, 0)));
        }
        fail("unsupported WeakSet method");
    }

    fn getProperty(name: []const u8) V {
        const members = [_][]const u8{ "set", "get", "has", "delete", "add" };
        for (members) |m| if (eq(u8, name, m)) fail("collection methods require direct calls");
        return .undef;
    }
};
