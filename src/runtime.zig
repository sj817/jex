const std = @import("std");
fn globalSlot(i: usize) *V {
    if (globals.len == 0) unreachable;
    if (globals[i]) |*value| return value;
    fail("module variable used before initialization");
}
fn dropGlobals() void {
    for (globals) |slot| if (slot) |value| value.drop();
}
// Literal and argv bytes outlive all calls. Only concatenation and explicit
// copies own storage. In no-ARC builds no counter is allocated or updated.
const String = struct {
    bytes: []const u8,
    owner: if (use_arc) ?*usize else bool = if (use_arc) null else false,

    fn concat(left: []const u8, right: []const u8) V {
        const bytes = std.mem.concat(allocator, u8, &.{ left, right }) catch @panic("out of memory");
        return adopt(bytes);
    }
    fn adopt(bytes: []u8) V {
        var s = String{ .bytes = bytes };
        if (use_arc) {
            const count = allocator.create(usize) catch @panic("out of memory");
            count.* = 1;
            s.owner = count;
        } else s.owner = true;
        if (report_memory) {
            allocated += 1;
            live_bytes += bytes.len;
            peak_bytes = @max(peak_bytes, live_bytes);
        }
        return .{ .str = s };
    }
};
var allocated: usize = 0;
var freed: usize = 0;
var live_bytes: usize = 0;
var peak_bytes: usize = 0;

// Arrays store dense values. Objects store alternating literal keys and values.
// A no-ARC copy retains the source identity for strict equality. The frontend
// rejects property writes in that mode, so copies can never diverge.
const Collection = struct {
    array: bool,
    items: []V,
    id: u64,
    refs: if (use_arc) usize else void = if (use_arc) 1 else {},
    visited: u64 = 0,
    class_id: ?usize = null,
    is_class: bool = false,
    is_error: bool = false,

    var next_id: u64 = 0;
    var epoch: u64 = 0;
    var created: usize = 0;
    var destroyed: usize = 0;
    var peak: usize = 0;

    fn create(array: bool, len: usize, id: u64) *Collection {
        const self = allocator.create(Collection) catch @panic("out of memory");
        self.* = .{ .array = array, .id = id, .items = allocator.alloc(V, len) catch @panic("out of memory") };
        if (report_memory) {
            created += 1;
            peak = @max(peak, created - destroyed);
        }
        return self;
    }
    fn make(array: bool, items: []const V) V {
        next_id += 1;
        const self = create(array, items.len, next_id);
        @memcpy(self.items, items);
        return .{ .collection = self };
    }
    fn read(self: *Collection) V {
        if (use_arc) {
            self.refs += 1;
            return .{ .collection = self };
        }
        const copy = create(self.array, self.items.len, self.id);
        copy.class_id = self.class_id;
        copy.is_class = self.is_class;
        copy.is_error = self.is_error;
        for (self.items, 0..) |v, i| copy.items[i] = v.read();
        return .{ .collection = copy };
    }
    fn drop(self: *Collection) void {
        if (use_arc) {
            self.refs -= 1;
            if (self.refs != 0) return;
        }
        for (self.items) |v| v.drop();
        allocator.free(self.items);
        allocator.destroy(self);
        if (report_memory) destroyed += 1;
    }
    fn lookup(self: *Collection, key: []const u8) ?*V {
        if (self.array) {
            if (key.len == 0 or (key.len > 1 and key[0] == '0')) return null;
            for (key) |c| if (c < '0' or c > '9') return null;
            const i = std.fmt.parseInt(usize, key, 10) catch return null;
            return if (i < self.items.len) &self.items[i] else null;
        }
        var i: usize = 0;
        while (i < self.items.len) : (i += 2) {
            if (std.mem.eql(u8, self.items[i].str.bytes, key)) return &self.items[i + 1];
        }
        return null;
    }
    fn property(key: V, buf: *[64]u8) []const u8 {
        if (key == .num and key.num == 0) return "0";
        return key.text(buf);
    }
    fn get(base: V, key: V) V {
        defer base.drop();
        return getBorrowed(base, key);
    }
    fn getBorrowed(base: V, key: V) V {
        defer key.drop();
        var buf: [64]u8 = undefined;
        const name = property(key, &buf);
        if (base == .str) return Builtins.stringProperty(base.str.bytes, name);
        if (base != .collection) fail("expected a string, array or plain object");
        const self = base.collection;
        if (self.array and std.mem.eql(u8, name, "length")) return num(@floatFromInt(self.items.len));
        // Acquire the result before a temporary parent releases its children.
        if (self.lookup(name)) |slot| return slot.read();
        if (self.class_id != null) {
            var next = self.class_id;
            while (next) |id| : (next = Class.table[id].parent) {
                if (self.is_class and id != self.class_id.?) {
                    if (globalSlot(id).collection.lookup(name)) |slot| return slot.read();
                }
                if (Class.find(id, if (self.is_class) .static_method else .method, name) != null)
                    fail("class methods require direct calls");
            }
        }
        const inherited = [_][]const u8{ "toString", "valueOf", "constructor", "__proto__", "isPrototypeOf", "propertyIsEnumerable", "toLocaleString", "hasOwnProperty" };
        for (inherited) |s| if (std.mem.eql(u8, name, s)) fail("prototype property");
        if (self.array and name.len > 0 and std.ascii.isAlphabetic(name[0])) fail("unsupported array property");
        return .undef;
    }
    // Only inspect the proposed child graph. Reject back edges before replacing
    // the old slot. Epoch marks bound the work for shared subgraphs.
    fn reaches(self: *Collection, target: *Collection) bool {
        if (self.id == target.id) return true;
        if (self.visited == epoch) return false;
        self.visited = epoch;
        for (self.items) |child| {
            if (child.storage()) |node| if (node.reaches(target)) return true;
        }
        return false;
    }
    fn set(base: V, key: V, value: V) void {
        if (!use_arc) @compileError("property writes require ARC");
        defer base.drop();
        define(base, key, value);
    }
    fn stepField(base: V, key: V, inc: bool, prefix: bool) V {
        defer base.drop();
        defer key.drop();
        if (base != .collection) fail("expected object");
        const slot = base.collection.lookup(key.str.bytes) orelse fail("expected existing field");
        return V.step(slot, inc, prefix);
    }
    // Initializers borrow the construction receiver. Never retain an interior
    // pointer across evaluation of a field initializer or a resize.
    fn define(base: V, key: V, value: V) void {
        defer key.drop();
        if (base != .collection) fail("expected an array or plain object");
        const self = base.collection;
        var buf: [64]u8 = undefined;
        const slot = self.lookup(property(key, &buf));
        if (value.storage()) |node| {
            epoch += 1;
            if (node.reaches(self)) fail("cyclic reference");
        }
        if (slot) |dest| return dest.replace(value);
        if (self.class_id == null or key != .str) fail("write requires an existing property or array index");
        const len = self.items.len;
        self.items = allocator.realloc(self.items, len + 2) catch @panic("out of memory");
        self.items[len] = key.read();
        self.items[len + 1] = value;
    }
};

// The iterator owns its source. Re-read the array on each step because a
// loop body may resize it. Strings advance by Unicode code point.
const Iterator = struct {
    source: V,
    index: usize = 0,

    fn next(self: *Iterator) ?V {
        const v = self.source;
        if (v == .str) {
            const bytes = v.str.bytes;
            if (self.index >= bytes.len) return null;
            const start = self.index;
            self.index += std.unicode.utf8ByteSequenceLength(bytes[start]) catch fail("invalid UTF-8");
            return String.adopt(allocator.dupe(u8, bytes[start..self.index]) catch @panic("out of memory"));
        }
        if (v != .collection or !v.collection.array) fail("expected iterable array or string");
        if (self.index >= v.collection.items.len) return null;
        self.index += 1;
        return v.collection.items[self.index - 1].read();
    }
};

// Builders transfer their elements into the final collection or call.
// Only the temporary backing buffer is released after that transfer.
const Pack = struct {
    values: std.ArrayList(V) = .empty,
    fn free(self: *Pack) void {
        self.values.deinit(allocator);
    }
    fn add(self: *Pack, v: V) void {
        self.values.append(allocator, v) catch @panic("out of memory");
    }
    fn expand(self: *Pack, v: V) void {
        defer v.drop();
        var iter = Iterator{ .source = v };
        while (iter.next()) |item| self.add(item);
    }
    fn field(self: *Pack, key: V, value: V) void {
        var i: usize = 0;
        while (i < self.values.items.len) : (i += 2) {
            if (std.mem.eql(u8, key.str.bytes, self.values.items[i].str.bytes)) {
                key.drop();
                self.values.items[i + 1].replace(value);
                return;
            }
        }
        self.add(key);
        self.add(value);
    }
    fn merge(self: *Pack, v: V, excluded: []const V) void {
        defer v.drop();
        if (v == .nil or v == .undef) return;
        if (v != .collection or v.collection.array) fail("expected plain object spread");
        const items = v.collection.items;
        var i: usize = 0;
        fields: while (i < items.len) : (i += 2) {
            for (excluded) |key| if (std.mem.eql(u8, key.str.bytes, items[i].str.bytes)) continue :fields;
            self.field(items[i].read(), items[i + 1].read());
        }
    }
    fn omit(v: V, keys: []const V) V {
        defer Builtins.release(keys);
        var pack: Pack = .{};
        defer pack.free();
        pack.merge(v, keys);
        return Collection.make(false, pack.values.items);
    }
    fn rest(args: []const V, start: usize) V {
        var pack: Pack = .{};
        defer pack.free();
        for (args[@min(start, args.len)..]) |item| pack.add(item.read());
        return Collection.make(true, pack.values.items);
    }
    fn pattern(v: V, array: bool) V {
        if (v == .collection and v.collection.array == array) return v;
        if (array and v == .str) {
            var pack: Pack = .{};
            defer pack.free();
            pack.expand(v);
            return Collection.make(true, pack.values.items);
        }
        fail("invalid destructuring source");
    }
};

// Class metadata contains only stable module slot numbers and native code
// pointers. Instances own their fields, never a copy of the method table.
const Class = struct {
    const Kind = enum { ctor, method, static_method, fields, statics };
    const Method = struct { kind: Kind, name: []const u8, code: *const fn (Frame) V };
    const Target = struct { kind: enum { construct, base, parent_method }, slot: usize, base: V, key: []const u8 };
    parent: ?usize,
    methods: []const Method,
    var table: [@max(1, globals.len)]Class = undefined;

    fn idOf(value: V) usize {
        if (value != .collection or !value.collection.is_class) fail("expected class constructor");
        return value.collection.class_id.?;
    }
    fn create(slot: usize, parent: V, derived: bool, methods: []const Method) V {
        defer parent.drop();
        table[slot] = .{ .parent = if (derived) idOf(parent) else null, .methods = methods };
        const value = Collection.make(false, &.{});
        value.collection.is_class = true;
        value.collection.class_id = slot;
        return value;
    }
    fn find(slot: usize, kind: Kind, name: []const u8) ?Method {
        for (table[slot].methods) |m| {
            if (m.kind == kind and std.mem.eql(u8, m.name, name)) return m;
        }
        return null;
    }
    fn fields(slot: usize, receiver: V, kind: Kind) void {
        if (find(slot, kind, "")) |init| init.code(.{ .receiver = receiver, .args = &.{} }).drop();
    }
    fn initialize(slot: usize) void {
        fields(slot, globalSlot(slot).*, .statics);
    }
    fn run(slot: usize, receiver: V, args: []const V) void {
        const ctor = find(slot, .ctor, "constructor");
        // Explicit derived constructors run the field initializers after
        // their super call. Implicit constructors forward the original args.
        if (table[slot].parent) |parent| {
            if (ctor == null) {
                run(parent, receiver, args);
                if (pending != null) return;
                fields(slot, receiver, .fields);
                return;
            }
        } else {
            fields(slot, receiver, .fields);
            if (pending != null) return Builtins.release(args);
        }
        if (ctor) |m| m.code(.{ .receiver = receiver, .args = args }).drop() else Builtins.release(args);
    }
    fn call(start: usize, receiver: V, name: []const u8, args: []const V) V {
        defer receiver.drop();
        const kind: Kind = if (receiver.collection.is_class) .static_method else .method;
        var cursor: ?usize = start;
        while (cursor) |slot| : (cursor = table[slot].parent) {
            if (find(slot, kind, name)) |m| return m.code(.{ .receiver = receiver, .args = args });
        }
        fail("unknown class method");
    }
    fn invoke(target: Target, args: []const V) V {
        switch (target.kind) {
            .construct => {
                defer target.base.drop();
                const slot = idOf(target.base);
                const receiver = Collection.make(false, &.{});
                receiver.collection.class_id = slot;
                run(slot, receiver, args);
                return receiver;
            },
            .base => {
                run(table[target.slot].parent.?, target.base, args);
                if (pending != null) return .undef;
                fields(target.slot, target.base, .fields);
                return .undef;
            },
            .parent_method => return call(table[target.slot].parent.?, target.base, target.key, args),
        }
    }
    fn instance(value: V, constructor: V) V {
        defer value.drop();
        defer constructor.drop();
        const expected = idOf(constructor);
        if (value != .collection or value.collection.is_class) return boolean(false);
        var cursor = value.collection.class_id;
        while (cursor) |slot| : (cursor = table[slot].parent) {
            if (slot == expected) return boolean(true);
        }
        return boolean(false);
    }
};

// Arguments are transferred into parameter slots. Captures stay borrowed
// until the caller drops the function value, including during recursion.
const Frame = struct {
    receiver: V = .undef,
    args: []const V,
    env: []const V = &.{},
    fn releaseExtra(self: Frame, arity: usize) void {
        if (self.args.len > arity) Builtins.release(self.args[arity..]);
    }
    fn take(self: Frame, cursor: *usize, i: usize) V {
        cursor.* = i + 1;
        return Builtins.arg(self.args, i);
    }
};
const Callable = struct {
    code: *const fn (Frame) V,
    arity: usize,
    named: usize,
    env: ?*Collection,

    fn make(code: *const fn (Frame) V, arity: usize, named: usize, values: []const V) V {
        // Even a capture-free arrow has a new identity on each evaluation.
        const env = if (named == 0) Collection.make(true, values).collection else null;
        return .{ .callable = .{ .code = code, .arity = arity, .named = named, .env = env } };
    }
    fn call(self: Callable, args: []const V) V {
        return self.code(.{ .args = args, .env = if (self.env) |e| e.items else &.{} });
    }
    fn invoke(value: V, args: []const V) V {
        defer value.drop();
        if (value != .callable) fail("expected callable value");
        return value.callable.call(args);
    }
    fn callback(self: Callable, borrowed: []const V) V {
        var args: [4]V = undefined;
        const len = @min(self.arity, borrowed.len);
        for (borrowed[0..len], 0..) |v, i| args[i] = v.read();
        return self.call(args[0..len]);
    }
};

// Each expression yields one owned value. Calls consume their arguments
// and return ownership to the caller. Reading a slot preserves the slot.
const V = union(enum) {
    undef,
    nil,
    num: f64,
    boolean: bool,
    str: String,
    collection: *Collection,
    callable: Callable,

    fn storage(v: V) ?*Collection {
        return switch (v) {
            .collection => v.collection,
            .callable => v.callable.env,
            else => null,
        };
    }

    fn read(v: V) V {
        if (v == .callable) {
            var c = v.callable;
            if (c.env) |env| c.env = env.read().collection;
            return .{ .callable = c };
        }
        if (v == .collection) return v.collection.read();
        if (v != .str) return v;
        if (use_arc) {
            if (v.str.owner) |count| count.* += 1;
        } else if (v.str.owner) return String.concat(v.str.bytes, "");
        return v;
    }
    fn drop(v: V) void {
        if (v.storage()) |node| return node.drop();
        if (v != .str) return;
        if (use_arc) {
            const count = v.str.owner orelse return;
            count.* -= 1;
            if (count.* != 0) return;
            allocator.destroy(count);
        } else if (!v.str.owner) return;
        if (report_memory) {
            freed += 1;
            live_bytes -= v.str.bytes.len;
        }
        allocator.free(v.str.bytes);
    }
    fn stepCell(cell: V, inc: bool, prefix: bool) V {
        defer cell.drop();
        return step(&cell.collection.items[0], inc, prefix);
    }
    fn step(slot: *V, inc: bool, prefix: bool) V {
        const old = slot.numeric();
        const next = num(if (inc) old + 1 else old - 1);
        slot.replace(next);
        return if (prefix) next else num(old);
    }
    fn replace(slot: *V, next: V) void {
        slot.drop();
        slot.* = next;
    }

    fn truth(v: V) bool {
        defer v.drop();
        return v.truthy();
    }
    fn truthy(v: V) bool {
        return switch (v) {
            .nil, .undef => false,
            .num => |x| x != 0 and !std.math.isNan(x),
            .boolean => |x| x,
            .str => |s| s.bytes.len > 0,
            .collection, .callable => true,
        };
    }
    fn number(v: V) f64 {
        defer v.drop();
        return v.numeric();
    }
    fn numeric(v: V) f64 {
        return switch (v) {
            .num => |x| x,
            .boolean => |b| if (b) 1 else 0,
            .nil => 0,
            .undef => std.math.nan(f64),
            .str => fail("string coercion"),
            .collection => fail("collection coercion"),
            .callable => fail("function coercion"),
        };
    }
    fn equal(a: V, b: V) bool {
        defer a.drop();
        defer b.drop();
        return same(a, b);
    }
    fn same(a: V, b: V) bool {
        if (std.meta.activeTag(a) != std.meta.activeTag(b)) return false;
        return switch (a) {
            .nil, .undef => true,
            .num => |n| n == b.num,
            .boolean => |x| x == b.boolean,
            .str => |s| std.mem.eql(u8, s.bytes, b.str.bytes),
            .collection => |c| c.id == b.collection.id,
            .callable => |c| if (c.env) |env| b.callable.env != null and env.id == b.callable.env.?.id else c.named == b.callable.named,
        };
    }
    fn text(v: V, buf: *[64]u8) []const u8 {
        return switch (v) {
            .undef => "undefined",
            .nil => "null",
            .boolean => |b| if (b) "true" else "false",
            .str => |s| s.bytes,
            .collection => fail("print a property instead of a collection"),
            .callable => fail("function text conversion"),
            .num => |n| blk: {
                if (std.math.isNan(n)) return "NaN";
                if (std.math.isInf(n)) return if (n < 0) "-Infinity" else "Infinity";
                if (n == 0) return if (std.math.signbit(n)) "-0" else "0";
                if (@abs(n) >= 1e21 or @abs(n) < 1e-6) {
                    const s = std.fmt.bufPrint(buf, "{e}", .{n}) catch unreachable;
                    const i = std.mem.indexOfScalar(u8, s, 'e') orelse return s;
                    if (s[i + 1] == '-' or s[i + 1] == '+') return s;
                    std.mem.copyBackwards(u8, buf[i + 2 .. s.len + 1], s[i + 1 ..]);
                    buf[i + 1] = '+';
                    break :blk buf[0 .. s.len + 1];
                }
                break :blk std.fmt.bufPrint(buf, "{d}", .{n}) catch unreachable;
            },
        };
    }
};
// Explicit throws cross native call boundaries here. All other completions
// belong to the current function. A finalizer temporarily owns both states.
var pending: ?V = null;
const Flow = struct {
    kind: enum { normal, returned, stop, next } = .normal,
    value: V = .undef,
    saved: ?V = null,
    fn abrupt(self: *const Flow) bool {
        return pending != null or self.kind != .normal;
    }
    fn pause(self: *Flow) Flow {
        var prior = self.*;
        prior.saved = pending;
        pending = null;
        self.* = .{};
        return prior;
    }
    fn restore(self: *Flow, prior: Flow) void {
        if (self.abrupt()) {
            prior.value.drop();
            if (prior.saved) |v| v.drop();
        } else {
            self.* = prior;
            pending = prior.saved;
            self.saved = null;
        }
    }
    fn caught() V {
        const value = pending.?;
        pending = null;
        return value;
    }
    fn checked(value: V) ?V {
        if (pending == null) return value;
        value.drop();
        return null;
    }
    fn ignore(value: V) V {
        value.drop();
        return .undef;
    }
    fn typeName(value: V) V {
        defer value.drop();
        return str(switch (value) {
            .nil => "object",
            .undef => "undefined",
            .str => "string",
            .boolean => "boolean",
            .num => "number",
            .collection => |obj| if (obj.is_class) "function" else "object",
            .callable => "function",
        });
    }
    fn isError(value: V) V {
        defer value.drop();
        return boolean(value == .collection and value.collection.is_error);
    }
    fn makeError(message: V) V {
        const text = if (message == .undef) str("") else if (message == .str) message else plus(str(""), message);
        const value = Collection.make(false, &.{ str("name"), str("Error"), str("message"), text });
        value.collection.is_error = true;
        return value;
    }
    fn report(value: V) void {
        defer value.drop();
        var buf: [64]u8 = undefined;
        if (value == .collection and value.collection.is_error) {
            const message = value.collection.lookup("message").?.*;
            if (message == .str) return std.debug.print("Uncaught Error: {s}\n", .{message.str.bytes});
        }
        const text = switch (value) {
            .collection => "[object]",
            .callable => "[function]",
            else => value.text(&buf),
        };
        std.debug.print("Uncaught {s}\n", .{text});
    }
};
fn fail(msg: []const u8) noreturn {
    std.debug.print("Jex 0.1 unsupported: {s}\n", .{msg});
    std.process.exit(2);
}
fn num(n: f64) V {
    return .{ .num = n };
}
fn boolean(b: bool) V {
    return .{ .boolean = b };
}
fn str(s: []const u8) V {
    return .{ .str = .{ .bytes = s } };
}
var allocator: std.mem.Allocator = undefined;
var output: *std.Io.Writer = undefined;
fn plus(a: V, b: V) V {
    if (a != .str and b != .str) return num(a.number() + b.number());
    defer a.drop();
    defer b.drop();
    var x: [64]u8 = undefined;
    var y: [64]u8 = undefined;
    const sa = if (a == .num and a.num == 0) "0" else a.text(&x);
    const sb = if (b == .num and b.num == 0) "0" else b.text(&y);
    return String.concat(sa, sb);
}
fn log(values: []const V) V {
    var buf: [64]u8 = undefined;
    for (values, 0..) |v, i| {
        defer v.drop();
        if (i > 0) output.writeByte(' ') catch @panic("stdout");
        output.writeAll(v.text(&buf)) catch @panic("stdout");
    }
    output.writeByte('\n') catch @panic("stdout");
    output.flush() catch @panic("stdout");
    return .undef;
}
var argv: []const [:0]const u8 = &.{};
fn argument(i: usize) V {
    return if (i < argv.len) str(argv[i]) else .undef;
}
pub fn main(init: std.process.Init) !void {
    allocator = init.gpa;
    argv = try init.minimal.args.toSlice(init.arena.allocator());
    var buf: [4096]u8 = undefined;
    var file = std.Io.File.Writer.init(.stdout(), init.io, &buf);
    output = &file.interface;
    entry().drop();
    const failed = pending != null;
    if (failed) Flow.report(Flow.caught());
    if (report_memory) {
        std.debug.print("JEX_MEMORY mode={s} allocated={d} freed={d} live_bytes={d} peak_bytes={d}\n", .{ if (use_arc) "arc" else "no-arc", allocated, freed, live_bytes, peak_bytes });
        if (Collection.created > 0) std.debug.print("JEX_COLLECTIONS created={d} destroyed={d} peak_live={d}\n", .{ Collection.created, Collection.destroyed, Collection.peak });
        if (allocated != freed or live_bytes != 0 or Collection.created != Collection.destroyed) std.process.exit(3);
    }
    if (failed) std.process.exit(1);
}
