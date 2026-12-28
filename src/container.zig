// Heap containers, live iterators and spread builders shared across runtime modules.
// Arrays store dense values. Objects store alternating literal keys and values.
// Maps and Sets store insertion-ordered tables with O(1) SameValueZero lookup.
// A no-ARC copy retains the source identity for strict equality. The frontend
// rejects shared writes in that mode, so copies can never diverge.
const Collection = struct {
    const Kind = enum { array, object, map, set, iterator, date, regexp, promise, async_frame };

    kind: Kind,
    items: []V,
    id: u64,
    refs: if (use_arc) usize else void = if (use_arc) 1 else {},
    visited: u64 = 0,
    class_id: ?usize = null,
    is_class: bool = false,
    is_error: bool = false,
    table: ?*MapTable = null,
    iter: ?*IterState = null,
    time_ms: f64 = std.math.nan(f64),
    regex: ?*RegexObject = null,
    promise: ?*PromiseState = null,
    async_frame: ?*AsyncFrame = null,
    match_index: ?usize = null,
    match_input: ?V = null,

    var next_id: u64 = 0;
    var epoch: u64 = 0;
    var created: usize = 0;
    var destroyed: usize = 0;
    var peak: usize = 0;

    fn create(kind: Kind, len: usize, id: u64) *Collection {
        const self = allocator.create(Collection) catch @panic("out of memory");
        const items: []V = if (kind == .array or kind == .object)
            allocator.alloc(V, len) catch @panic("out of memory")
        else
            &.{};
        self.* = .{ .kind = kind, .id = id, .items = items };
        if (report_memory) {
            created += 1;
            peak = @max(peak, created - destroyed);
        }
        return self;
    }
    fn make(array: bool, items: []const V) V {
        next_id += 1;
        const self = create(if (array) .array else .object, items.len, next_id);
        @memcpy(self.items, items);
        return .{ .collection = self };
    }
    fn makeTable(kind: Kind) V {
        next_id += 1;
        const self = create(kind, 0, next_id);
        const table = allocator.create(MapTable) catch @panic("out of memory");
        table.* = .{};
        self.table = table;
        return .{ .collection = self };
    }
    fn makeIterator(target: *Collection, mode: IterMode) V {
        next_id += 1;
        const self = create(.iterator, 0, next_id);
        const owned = target.read().collection;
        if (owned.kind == .map or owned.kind == .set) owned.table.?.iterators += 1;
        const state = allocator.create(IterState) catch @panic("out of memory");
        state.* = .{ .target = owned, .mode = mode };
        self.iter = state;
        return .{ .collection = self };
    }
    fn makeDate(ms: f64) V {
        next_id += 1;
        const self = create(.date, 0, next_id);
        self.time_ms = ms;
        return .{ .collection = self };
    }
    fn makeRegex(re: *RegexObject) V {
        next_id += 1;
        const self = create(.regexp, 0, next_id);
        self.regex = re;
        return .{ .collection = self };
    }
    fn makeRegexIterator(re: *RegexObject, input_v: V, start_pos: usize) V {
        next_id += 1;
        const self = create(.iterator, 0, next_id);
        const state = allocator.create(IterState) catch @panic("out of memory");
        state.* = .{
            .regex = re,
            .input_v = input_v.read(),
            .input_u16 = Builtins.units(input_v.str.bytes),
            .cursor = start_pos,
        };
        self.iter = state;
        return .{ .collection = self };
    }
    fn makePromise() V {
        next_id += 1;
        const self = create(.promise, 0, next_id);
        const state = allocator.create(PromiseState) catch @panic("out of memory");
        state.* = .{};
        self.promise = state;
        return .{ .collection = self };
    }
    fn makeAsyncFrame(slot_count: usize, frame: Frame, out: *Collection, step_fn: *const fn (*Collection) void) V {
        next_id += 1;
        const self = create(.async_frame, 0, next_id);
        const af = allocator.create(AsyncFrame) catch @panic("out of memory");
        const slots = allocator.alloc(V, slot_count) catch @panic("out of memory");
        @memset(slots, .undef);
        const env = allocator.alloc(V, frame.env.len) catch @panic("out of memory");
        for (frame.env, 0..) |v, i| env[i] = v.read();
        af.* = .{
            .slots = slots,
            .env = env,
            .receiver = frame.receiver.read(),
            .out = out.read().collection,
            .step_fn = step_fn,
        };
        self.async_frame = af;
        return .{ .collection = self };
    }
    fn makeForOf(src: V) V {
        if (src == .str) {
            next_id += 1;
            const self = create(.iterator, 0, next_id);
            const state = allocator.create(IterState) catch @panic("out of memory");
            state.* = .{ .str_v = src };
            self.iter = state;
            return .{ .collection = self };
        }
        if (src != .collection) {
            src.drop();
            fail("expected iterable value");
        }
        const c = src.collection;
        switch (c.kind) {
            .iterator => return src,
            .array, .set => {
                defer src.drop();
                return makeIterator(c, .values);
            },
            .map => {
                defer src.drop();
                return makeIterator(c, .entries);
            },
            else => {
                src.drop();
                fail("expected iterable value");
            },
        }
    }
    fn read(self: *Collection) V {
        if (use_arc) {
            self.refs += 1;
            return .{ .collection = self };
        }
        if (self.kind == .iterator) fail("iterator variable requires ARC");
        if (self.kind == .promise or self.kind == .async_frame) fail("Promise and async require ARC");
        if (self.kind == .date) {
            const copy = create(.date, 0, self.id);
            copy.time_ms = self.time_ms;
            return .{ .collection = copy };
        }
        if (self.kind == .regexp) {
            const copy = create(.regexp, 0, self.id);
            copy.regex = self.regex.?.clone();
            return .{ .collection = copy };
        }
        if (self.kind == .map or self.kind == .set) {
            const copy = create(self.kind, 0, self.id);
            copy.table = self.table.?.clone();
            return .{ .collection = copy };
        }
        const copy = create(self.kind, self.items.len, self.id);
        copy.class_id = self.class_id;
        copy.is_class = self.is_class;
        copy.is_error = self.is_error;
        copy.match_index = self.match_index;
        if (self.match_input) |inp| copy.match_input = inp.read();
        for (self.items, 0..) |v, i| copy.items[i] = v.read();
        return .{ .collection = copy };
    }
    fn drop(self: *Collection) void {
        if (use_arc) {
            self.refs -= 1;
            if (self.refs != 0) return;
        }
        switch (self.kind) {
            .array, .object => {
                if (self.match_input) |inp| inp.drop();
                for (self.items) |v| v.drop();
                allocator.free(self.items);
            },
            .map, .set => {
                if (self.table) |table| table.deinit();
            },
            .iterator => {
                if (self.iter) |state| state.deinit();
            },
            .date => {},
            .regexp => {
                if (self.regex) |re| re.deinit();
            },
            .promise => {
                if (self.promise) |ps| ps.deinit();
            },
            .async_frame => {
                if (self.async_frame) |af| af.deinit();
            },
        }
        allocator.destroy(self);
        if (report_memory) destroyed += 1;
    }
    fn lookup(self: *Collection, key: []const u8) ?*V {
        if (self.kind == .array) {
            if (key.len == 0 or (key.len > 1 and key[0] == '0')) return null;
            for (key) |c| if (c < '0' or c > '9') return null;
            const i = std.fmt.parseInt(usize, key, 10) catch return null;
            return if (i < self.items.len) &self.items[i] else null;
        }
        if (self.kind != .object) return null;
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
        if (self.kind == .array) {
            if (std.mem.eql(u8, name, "length")) return num(@floatFromInt(self.items.len));
            if (self.match_index) |idx| {
                if (std.mem.eql(u8, name, "index")) return num(@floatFromInt(idx));
                if (std.mem.eql(u8, name, "input")) return if (self.match_input) |inp| inp.read() else .undef;
                if (std.mem.eql(u8, name, "groups")) return .undef;
            }
        }
        if (self.kind == .regexp) {
            if (std.mem.eql(u8, name, "toString")) fail("prototype property");
            return RegexBuiltin.getProperty(self.regex.?, name);
        }
        if (self.kind == .promise) {
            if (std.mem.eql(u8, name, "then") or std.mem.eql(u8, name, "catch") or std.mem.eql(u8, name, "finally"))
                fail("promise methods require direct calls");
            return .undef;
        }
        if ((self.kind == .map or self.kind == .set) and std.mem.eql(u8, name, "size")) return num(@floatFromInt(self.table.?.count));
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
        if (self.kind == .map or self.kind == .set or self.kind == .iterator) {
            const members = [_][]const u8{ "set", "get", "has", "delete", "clear", "add", "keys", "values", "entries", "forEach", "next" };
            for (members) |s| if (std.mem.eql(u8, name, s)) fail("collection methods require direct calls");
            return .undef;
        }
        if (self.kind == .date) {
            const date_members = [_][]const u8{
                "getTime",         "setTime",            "toISOString",     "toUTCString",
                "toJSON",          "getTimezoneOffset",  "getFullYear",     "getUTCFullYear",
                "getMonth",        "getUTCMonth",        "getDate",         "getUTCDate",
                "getDay",          "getUTCDay",          "getHours",        "getUTCHours",
                "getMinutes",      "getUTCMinutes",      "getSeconds",      "getUTCSeconds",
                "getMilliseconds", "getUTCMilliseconds", "setFullYear",     "setUTCFullYear",
                "setMonth",        "setUTCMonth",        "setDate",         "setUTCDate",
                "setHours",        "setUTCHours",        "setMinutes",      "setUTCMinutes",
                "setSeconds",      "setUTCSeconds",      "setMilliseconds", "setUTCMilliseconds",
            };
            for (date_members) |s| if (std.mem.eql(u8, name, s)) fail("date methods require direct calls");
            return .undef;
        }
        if (self.kind == .array and name.len > 0 and std.ascii.isAlphabetic(name[0])) fail("unsupported array property");
        return .undef;
    }
    // Only inspect the proposed child graph. Reject back edges before replacing
    // the old slot. Epoch marks bound the work for shared subgraphs.
    fn reaches(self: *Collection, target: *Collection) bool {
        if (self.id == target.id) return true;
        if (self.visited == epoch) return false;
        self.visited = epoch;
        switch (self.kind) {
            .array, .object => {
                for (self.items) |child| {
                    if (child.storage()) |node| if (node.reaches(target)) return true;
                }
            },
            .map, .set => {
                for (self.table.?.entries.items) |row| {
                    if (!row.active) continue;
                    if (row.key.storage()) |node| if (node.reaches(target)) return true;
                    if (row.value.storage()) |node| if (node.reaches(target)) return true;
                }
            },
            .iterator => {
                if (self.iter) |state| {
                    if (!state.done) if (state.target) |t| if (t.reaches(target)) return true;
                }
            },
            .date, .regexp => {},
            .promise => {
                if (self.promise) |ps| {
                    if (ps.value.storage()) |node| if (node.reaches(target)) return true;
                    for (ps.reactions.items) |r| {
                        if (r.on_fulfilled) |f| if (f.storage()) |node| if (node.reaches(target)) return true;
                        if (r.on_rejected) |f| if (f.storage()) |node| if (node.reaches(target)) return true;
                        if (r.child) |c| if (c.reaches(target)) return true;
                        if (r.async_frame) |af_c| if (af_c.reaches(target)) return true;
                    }
                }
            },
            .async_frame => {
                if (self.async_frame) |af| {
                    for (af.slots) |v| if (v.storage()) |node| if (node.reaches(target)) return true;
                    for (af.env) |v| if (v.storage()) |node| if (node.reaches(target)) return true;
                    if (af.receiver.storage()) |node| if (node.reaches(target)) return true;
                    if (af.resume_val.storage()) |node| if (node.reaches(target)) return true;
                    if (af.out) |o| if (o.reaches(target)) return true;
                }
            },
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
        if (base == .collection and base.collection.kind == .regexp and std.mem.eql(u8, key.str.bytes, "lastIndex")) {
            const old = base.collection.regex.?.last_index;
            const next = if (inc) old + 1 else old - 1;
            base.collection.regex.?.last_index = next;
            return num(if (prefix) next else old);
        }
        if (base != .collection or base.collection.kind != .object) fail("expected object");
        const slot = base.collection.lookup(key.str.bytes) orelse fail("expected existing field");
        return V.step(slot, inc, prefix);
    }
    // Initializers borrow the construction receiver. Never retain an interior
    // pointer across evaluation of a field initializer or a resize.
    fn define(base: V, key: V, value: V) void {
        defer key.drop();
        if (base == .collection and base.collection.kind == .regexp) {
            defer value.drop();
            var buf: [64]u8 = undefined;
            if (!std.mem.eql(u8, property(key, &buf), "lastIndex")) fail("write requires lastIndex on RegExp");
            base.collection.regex.?.last_index = NumberBuiltin.toNumber(value);
            return;
        }
        if (base != .collection or (base.collection.kind != .array and base.collection.kind != .object))
            fail("expected an array or plain object");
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
    fn assignProp(self: *Collection, key: V, value: V) void {
        defer key.drop();
        if (self.kind != .object) fail("Object.assign target must be a plain object or instance");
        if (value.storage()) |node| {
            epoch += 1;
            if (node.reaches(self)) fail("cyclic reference");
        }
        if (self.lookup(key.str.bytes)) |dest| return dest.replace(value);
        const len = self.items.len;
        self.items = allocator.realloc(self.items, len + 2) catch @panic("out of memory");
        self.items[len] = key.read();
        self.items[len + 1] = value;
    }
};

// The iterator owns or borrows its source. Re-read arrays and tables on each
// step because a loop body may mutate them. Strings advance by code point.
const Iterator = struct {
    source: V,
    index: usize = 0,
    registered: bool = false,
    owned: bool = true,

    fn canIterate(v: V) bool {
        if (v == .str) return true;
        if (v != .collection) return false;
        return switch (v.collection.kind) {
            .array, .map, .set, .iterator => true,
            .object, .date, .regexp, .promise, .async_frame => false,
        };
    }
    fn init(source: V) Iterator {
        return initMode(source, true);
    }
    fn initBorrowed(source: V) Iterator {
        return initMode(source, false);
    }
    fn initMode(source: V, owned: bool) Iterator {
        var it = Iterator{ .source = source, .owned = owned };
        if (source == .collection and (source.collection.kind == .map or source.collection.kind == .set)) {
            source.collection.table.?.iterators += 1;
            it.registered = true;
        }
        return it;
    }
    fn deinit(self: *Iterator) void {
        if (self.registered) {
            self.source.collection.table.?.iterators -= 1;
            self.registered = false;
        }
        if (self.owned) self.source.drop();
    }
    fn next(self: *Iterator) ?V {
        const v = self.source;
        if (v == .str) {
            const bytes = v.str.bytes;
            if (self.index >= bytes.len) return null;
            const start = self.index;
            self.index += std.unicode.utf8ByteSequenceLength(bytes[start]) catch fail("invalid UTF-8");
            return String.adopt(allocator.dupe(u8, bytes[start..self.index]) catch @panic("out of memory"));
        }
        if (v != .collection) fail("expected iterable value");
        const c = v.collection;
        switch (c.kind) {
            .array => {
                if (self.index >= c.items.len) return null;
                self.index += 1;
                return c.items[self.index - 1].read();
            },
            .map, .set => {
                const table = c.table.?;
                while (self.index < table.entries.items.len) {
                    const row = table.entries.items[self.index];
                    self.index += 1;
                    if (!row.active) continue;
                    if (c.kind == .set) return row.key.read();
                    return Collection.make(true, &.{ row.key.read(), row.value.read() });
                }
                return null;
            },
            .iterator => return c.iter.?.step(),
            .object, .date, .regexp, .promise, .async_frame => fail("expected iterable value"),
        }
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
        var iter = Iterator.init(v);
        defer iter.deinit();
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
        if (v != .collection or v.collection.kind != .object) fail("expected plain object spread");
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
        if (array) {
            if (v == .collection and v.collection.kind == .array) return v;
            if (Iterator.canIterate(v)) {
                var pack: Pack = .{};
                defer pack.free();
                pack.expand(v);
                return Collection.make(true, pack.values.items);
            }
            fail("invalid destructuring source");
        }
        if (v == .collection and (v.collection.kind == .object or v.collection.kind == .map or v.collection.kind == .set or v.collection.kind == .regexp or (v.collection.kind == .array and v.collection.match_index != null)))
            return v;
        fail("invalid destructuring source");
    }
};
