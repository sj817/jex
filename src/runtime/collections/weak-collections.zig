// Deterministic zero-GC WeakMap (ephemeron), WeakSet, WeakRef, and FinalizationRegistry runtime.
// Keys are tracked by stable identity without strong references; when a keyed
// object is freed by ARC, WeakRuntime notifies every live WeakTable to drop/enqueue it.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const feat = _zls.feat;
const Builtins = _zls.Builtins;
const Callable = _zls.Callable;
const Collection = _zls.Collection;
const Flow = _zls.Flow;
const Frame = _zls.Frame;
const Iterator = _zls.Iterator;
const Microtasks = _zls.Microtasks;
const V = _zls.V;
const boolean = _zls.boolean;
const fail = _zls.fail;
const num = _zls.num;
var allocator: std.mem.Allocator = undefined;
// @jex-zls:end
const WeakKind = enum { weak_map, weak_set, weak_ref, finalization_registry };

const FinalizerEntry = struct {
    target_id: u64,
    held: V,
    token_id: u64 = 0,
};

pub const WeakTable = struct {
    kind: WeakKind,
    entries: std.AutoHashMapUnmanaged(u64, V) = .empty,
    key_cols: std.AutoHashMapUnmanaged(u64, *Collection) = .empty,
    has_ephemeron: bool = false,
    target_id: u64 = 0,
    target_col: ?*Collection = null,
    target_cb: ?Callable = null,
    cleanup_cb: V = .undef,
    finalizers: std.ArrayList(FinalizerEntry) = .empty,

    fn create(kind: WeakKind) *WeakTable {
        const self = allocator.create(WeakTable) catch @panic("out of memory");
        self.* = .{ .kind = kind };
        WeakRuntime.register(self);
        return self;
    }

    fn deinit(self: *WeakTable) void {
        WeakRuntime.unregister(self);
        if (self.kind == .weak_map and self.has_ephemeron) self.collectEphemerons();
        var it = self.entries.iterator();
        while (it.next()) |kv| kv.value_ptr.*.drop();
        self.entries.deinit(allocator);
        self.key_cols.deinit(allocator);
        for (self.finalizers.items) |e| e.held.drop();
        self.finalizers.deinit(allocator);
        self.cleanup_cb.drop();
        allocator.destroy(self);
    }

    fn reaches(self: *WeakTable, target: *Collection) bool {
        if (self.kind == .weak_map) {
            var it = self.entries.iterator();
            while (it.next()) |kv| {
                if (kv.value_ptr.*.storage()) |node| if (node.reaches(target)) return true;
            }
            return false;
        }
        if (self.kind == .finalization_registry) {
            if (self.cleanup_cb.storage()) |node| if (node.reaches(target)) return true;
            for (self.finalizers.items) |e| {
                if (e.held.storage()) |node| if (node.reaches(target)) return true;
            }
        }
        return false;
    }

    fn keyId(key: V, mark_weak: bool) ?u64 {
        if (key.isCol()) {
            if (mark_weak) key.asCol().has_weak = true;
            return key.asCol().id;
        }
        if (key.isCall()) {
            if (key.asCall().env) |env| {
                if (mark_weak) env.has_weak = true;
                return env.id;
            }
            return 0x8000_0000_0000_0000 | @as(u64, @intCast(key.asCall().named));
        }
        return null;
    }

    fn keyCol(key: V) ?*Collection {
        if (key.isCol()) return key.asCol();
        if (key.isCall()) return key.asCall().env;
        return null;
    }

    fn countRefsInCol(node: *Collection, target: *Collection, epoch: u64) usize {
        if (node == target) return 1;
        if (node.visited == epoch) return 0;
        node.visited = epoch;
        var total: usize = 0;
        switch (node.kind) {
            .array => {
                if (node.data.array_extra) |ex| {
                    if (ex.match_groups) |g| total += countRefsInVal(g, target, epoch);
                    if (ex.template_raw) |r| total += countRefsInVal(r, target, epoch);
                }
                for (node.items) |child| total += countRefsInVal(child, target, epoch);
            },
            .object => {
                const step: usize = if (node.isDense()) 1 else 2;
                var i: usize = if (node.isDense()) 0 else 1;
                while (i < node.items.len) : (i += step) total += countRefsInVal(node.items[i], target, epoch);
            },
            .map, .set => if (node.data.table) |tbl| {
                for (tbl.entries.items) |row| if (row.active) {
                    total += countRefsInVal(row.key, target, epoch);
                    total += countRefsInVal(row.value, target, epoch);
                };
            },
            .weak_map => if (node.data.weak_table) |wt| {
                var it = wt.entries.iterator();
                while (it.next()) |kv| total += countRefsInVal(kv.value_ptr.*, target, epoch);
            },
            else => {},
        }
        return total;
    }

    fn countRefsInVal(val: V, target: *Collection, epoch: u64) usize {
        if (val.isCol()) return countRefsInCol(val.asCol(), target, epoch);
        if (val.isCall()) if (val.asCall().env) |env| return countRefsInCol(env, target, epoch);
        return 0;
    }

    fn collectEphemerons(self: *WeakTable) void {
        if (self.kind != .weak_map or !self.has_ephemeron) return;
        var to_drop: std.ArrayList(u64) = .empty;
        defer to_drop.deinit(allocator);
        while (true) {
            to_drop.clearRetainingCapacity();
            var it = self.entries.iterator();
            while (it.next()) |kv| {
                const id = kv.key_ptr.*;
                const kc = self.key_cols.get(id) orelse continue;
                Collection.epoch += 1;
                const internal = countRefsInVal(kv.value_ptr.*, kc, Collection.epoch);
                if (internal > 0 and kc.refs <= internal) {
                    to_drop.append(allocator, id) catch @panic("out of memory");
                }
            }
            if (to_drop.items.len == 0) break;
            for (to_drop.items) |id| {
                _ = self.key_cols.remove(id);
                if (self.entries.fetchRemove(id)) |kv| kv.value.drop();
            }
        }
    }

    fn set(self: *WeakTable, key: V, value: V) bool {
        const id = keyId(key, true) orelse return false;
        const is_set = self.kind == .weak_set;
        if (!is_set) {
            if (keyCol(key)) |kc| {
                self.key_cols.put(allocator, id, kc) catch @panic("out of memory");
                Collection.epoch += 1;
                if (countRefsInVal(value, kc, Collection.epoch) > 0) self.has_ephemeron = true;
            }
        }
        if (self.entries.getPtr(id)) |existing| {
            if (!is_set) existing.replace(value.read());
            return true;
        }
        const stored: V = if (is_set) .undef else value.read();
        self.entries.put(allocator, id, stored) catch @panic("out of memory");
        return true;
    }

    fn get(self: *WeakTable, key: V) V {
        if (self.has_ephemeron) self.collectEphemerons();
        const id = keyId(key, false) orelse return .undef;
        const val = self.entries.get(id) orelse return .undef;
        return val.read();
    }

    fn has(self: *WeakTable, key: V) bool {
        if (self.has_ephemeron) self.collectEphemerons();
        const id = keyId(key, false) orelse return false;
        return self.entries.contains(id);
    }

    fn delete(self: *WeakTable, key: V) bool {
        const id = keyId(key, false) orelse return false;
        _ = self.key_cols.remove(id);
        const kv = self.entries.fetchRemove(id) orelse return false;
        kv.value.drop();
        return true;
    }

    fn deref(self: *WeakTable) V {
        if (self.target_id == 0) return .undef;
        if (self.target_col) |c| return c.read();
        if (self.target_cb) |cb| {
            if (cb.env) |env| _ = env.read();
            return .{ .callable = cb };
        }
        return .undef;
    }

    fn cleanupThunk(frame: Frame) V {
        defer Builtins.release(frame.args);
        if (frame.env.len >= 2 and frame.env[0].isCall()) {
            frame.env[0].asCall().call(&.{frame.env[1].read()}).drop();
        }
        return .undef;
    }

    fn registerFinalizer(self: *WeakTable, target: V, held: V, token: V) V {
        const tid = keyId(target, true) orelse return Flow.throwError("TypeError", "Invalid value used as weak reference target");
        if (target.storage() != null and held.storage() != null and target.storage().? == held.storage().?) {
            return Flow.throwError("TypeError", "Target and holdings must not be same");
        }
        const tok_id: u64 = if (token.isUndef()) 0 else keyId(token, false) orelse return Flow.throwError("TypeError", "Invalid unregister token");
        self.finalizers.append(allocator, .{ .target_id = tid, .held = held.read(), .token_id = tok_id }) catch @panic("out of memory");
        return .undef;
    }

    fn unregisterFinalizer(self: *WeakTable, token: V) V {
        const tok_id = keyId(token, false) orelse return Flow.throwError("TypeError", "Invalid unregister token");
        var removed = false;
        var i = self.finalizers.items.len;
        while (i > 0) {
            i -= 1;
            if (self.finalizers.items[i].token_id == tok_id) {
                const fin = self.finalizers.swapRemove(i);
                fin.held.drop();
                removed = true;
            }
        }
        return boolean(removed);
    }

    fn onKeyFreed(self: *WeakTable, id: u64) void {
        switch (self.kind) {
            .weak_map, .weak_set => {
                _ = self.key_cols.remove(id);
                if (self.entries.fetchRemove(id)) |kv| kv.value.drop();
            },
            .weak_ref => {
                if (self.target_id == id) {
                    self.target_id = 0;
                    self.target_col = null;
                    self.target_cb = null;
                }
            },
            .finalization_registry => {
                var i = self.finalizers.items.len;
                while (i > 0) {
                    i -= 1;
                    if (self.finalizers.items[i].target_id == id) {
                        const fin = self.finalizers.swapRemove(i);
                        if (comptime feat.async_rt) {
                            if (!Microtasks.pool_closed) {
                                const thunk = Callable.make(cleanupThunk, 0, 0, &.{ self.cleanup_cb.read(), fin.held });
                                Microtasks.enqueue(.{ .callback = thunk });
                            } else fin.held.drop();
                        } else fin.held.drop();
                    }
                }
            },
        }
    }
};

pub const WeakRuntime = struct {
    var tables: std.ArrayList(*WeakTable) = .empty;
    var collecting: bool = false;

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

    fn collectEphemerons() void {
        if (collecting) return;
        collecting = true;
        defer collecting = false;
        var i = tables.items.len;
        while (i > 0) {
            i -= 1;
            if (i < tables.items.len and tables.items[i].kind == .weak_map) {
                tables.items[i].collectEphemerons();
            }
        }
    }

    fn cleanup() void {
        collectEphemerons();
        tables.deinit(allocator);
        tables = .empty;
    }
};

pub const WeakCollections = struct {
    const eq = std.mem.eql;

    fn weakMapNew(args: []const V) V {
        if (!use_arc) fail("WeakMap requires ARC");
        defer Builtins.release(args);
        const result = Collection.makePtr(.weak_map, "weak_table", WeakTable.create(.weak_map));
        const src = Builtins.arg(args, 0);
        if (src.isUndef() or src.isNil()) return result;
        if (!Iterator.canIterate(src)) {
            result.drop();
            return Flow.throwError("TypeError", "WeakMap input is not iterable");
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
            if (!result.asCol().data.weak_table.?.set(k, v)) {
                result.drop();
                return Flow.throwError("TypeError", "Invalid value used as weak map key");
            }
        }
        return result;
    }

    fn weakSetNew(args: []const V) V {
        if (!use_arc) fail("WeakSet requires ARC");
        defer Builtins.release(args);
        const result = Collection.makePtr(.weak_set, "weak_table", WeakTable.create(.weak_set));
        const src = Builtins.arg(args, 0);
        if (src.isUndef() or src.isNil()) return result;
        if (!Iterator.canIterate(src)) {
            result.drop();
            return Flow.throwError("TypeError", "WeakSet input is not iterable");
        }
        var iter = Iterator.initBorrowed(src);
        defer iter.deinit();
        while (iter.next()) |item| {
            defer item.drop();
            if (!result.asCol().data.weak_table.?.set(item, .undef)) {
                result.drop();
                return Flow.throwError("TypeError", "Invalid value used in weak set");
            }
        }
        return result;
    }

    fn weakRefNew(args: []const V) V {
        if (!use_arc) fail("WeakRef requires ARC");
        defer Builtins.release(args);
        const target = Builtins.arg(args, 0);
        const id = WeakTable.keyId(target, true) orelse return Flow.throwError("TypeError", "Invalid value used as weak reference target");
        const wt = WeakTable.create(.weak_ref);
        wt.target_id = id;
        if (target.isCol()) wt.target_col = target.asCol();
        if (target.isCall()) wt.target_cb = target.asCall();
        return Collection.makePtr(.weak_set, "weak_table", wt);
    }

    fn finalizationRegistryNew(args: []const V) V {
        if (!use_arc) fail("FinalizationRegistry requires ARC");
        defer Builtins.release(args);
        const cb = Builtins.arg(args, 0);
        if (!cb.isCall()) return Flow.throwError("TypeError", "FinalizationRegistry: cleanup callback must be a function");
        const wt = WeakTable.create(.finalization_registry);
        wt.cleanup_cb = cb.read();
        return Collection.makePtr(.weak_set, "weak_table", wt);
    }

    fn weakMapMethod(comptime name: []const u8, base: V, args: []const V) V {
        const wt = base.asCol().data.weak_table.?;
        if (comptime eq(u8, name, "set")) {
            if (!use_arc) fail("WeakMap requires ARC");
            if (!wt.set(Builtins.arg(args, 0), Builtins.arg(args, 1)))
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
        const wt = base.asCol().data.weak_table.?;
        if (comptime eq(u8, name, "deref")) {
            if (wt.kind != .weak_ref) fail("deref requires WeakRef");
            return wt.deref();
        }
        if (comptime eq(u8, name, "register")) {
            if (wt.kind != .finalization_registry) fail("register requires FinalizationRegistry");
            if (!use_arc) fail("FinalizationRegistry requires ARC");
            return wt.registerFinalizer(Builtins.arg(args, 0), Builtins.arg(args, 1), Builtins.arg(args, 2));
        }
        if (comptime eq(u8, name, "unregister")) {
            if (wt.kind != .finalization_registry) fail("unregister requires FinalizationRegistry");
            if (!use_arc) fail("FinalizationRegistry requires ARC");
            return wt.unregisterFinalizer(Builtins.arg(args, 0));
        }
        if (wt.kind != .weak_set) fail("method requires WeakSet");
        if (comptime eq(u8, name, "add")) {
            if (!use_arc) fail("WeakSet requires ARC");
            if (!wt.set(Builtins.arg(args, 0), .undef))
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
        const members = [_][]const u8{ "set", "get", "has", "delete", "add", "deref", "register", "unregister" };
        for (members) |m| if (eq(u8, name, m)) fail("collection methods require direct calls");
        return .undef;
    }
};
