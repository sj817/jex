// Native Fetch API Headers, Request objects and shared HTTP body helpers.
// @jex-rt:begin
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const Builtins = _zls.Builtins;
const Collection = _zls.Collection;
const Flow = _zls.Flow;
const HttpBody = _zls.HttpBody;
const IterMode = _zls.IterMode;
const Iterator = _zls.Iterator;
const Objects = _zls.Objects;
const RtHelpers = _zls.RtHelpers;
const ShapeTable = _zls.ShapeTable;
const String = _zls.String;
const V = _zls.V;
const boolean = _zls.boolean;
const fail = _zls.fail;
var allocator: std.mem.Allocator = undefined;
var pending: ?V = null;
// @jex-zls:end
pub const HeadersObject = struct {
    const Entry = struct { name: []u8, value: []u8 };

    const SortPair = struct { name: []const u8, value: []u8, order: usize };
    const eq = std.mem.eql;

    entries: std.ArrayList(Entry) = .empty,

    fn create() *HeadersObject {
        const h = allocator.create(HeadersObject) catch @panic("out of memory");
        h.* = .{};
        return h;
    }

    fn deinit(self: *HeadersObject) void {
        for (self.entries.items) |e| {
            allocator.free(e.name);
            allocator.free(e.value);
        }

        self.entries.deinit(allocator);
        allocator.destroy(self);
    }

    fn appendRaw(self: *HeadersObject, name: []const u8, value: []const u8) void {
        self.entries.append(
            allocator,
            .{ .name = allocator.dupe(u8, name) catch @panic("out of memory"), .value = allocator.dupe(
                u8,
                value,
            ) catch @panic("out of memory") },
        ) catch @panic("out of memory");
    }

    fn clone(self: *const HeadersObject) *HeadersObject {
        const copy = create();
        for (self.entries.items) |e| copy.appendRaw(e.name, e.value);
        return copy;
    }

    fn isValidName(name: []const u8) bool {
        if (name.len == 0) return false;
        for (name) |c| {
            const ok = (c >= '0' and c <= '9') or (c >= 'A' and c <= 'Z') or (c >= 'a' and c <= 'z') or
                std.mem.indexOfScalar(u8, "!#$%&'*+-.^_`|~", c) != null;
            if (!ok) return false;
        }

        return true;
    }

    fn trimValue(val: []const u8) ?[]const u8 {
        const trimmed = std.mem.trim(u8, val, " \t\r\n");
        for (trimmed) |c| if (c == 0 or c == '\r' or c == '\n') return null;
        return trimmed;
    }

    fn lowerDup(name: []const u8) []u8 {
        const out = allocator.alloc(u8, name.len) catch @panic("out of memory");
        for (name, 0..) |c, i| out[i] = std.ascii.toLower(c);
        return out;
    }

    fn removeMatches(self: *HeadersObject, lower_name: []const u8) void {
        var write: usize = 0;
        for (self.entries.items) |e| {
            if (eq(u8, e.name, lower_name)) {
                allocator.free(e.name);
                allocator.free(e.value);
            } else {
                self.entries.items[write] = e;
                write += 1;
            }
        }

        self.entries.items.len = write;
    }

    fn appendChecked(self: *HeadersObject, name: []const u8, value: []const u8) bool {
        if (!isValidName(name)) return false;
        const clean = trimValue(value) orelse return false;
        const k = lowerDup(name);
        const v = allocator.dupe(u8, clean) catch @panic("out of memory");
        self.entries.append(allocator, .{ .name = k, .value = v }) catch @panic("out of memory");
        return true;
    }

    fn setChecked(self: *HeadersObject, name: []const u8, value: []const u8) bool {
        if (!isValidName(name)) return false;
        const clean = trimValue(value) orelse return false;
        const k = lowerDup(name);
        const v = allocator.dupe(u8, clean) catch @panic("out of memory");
        self.removeMatches(k);
        self.entries.append(allocator, .{ .name = k, .value = v }) catch @panic("out of memory");
        return true;
    }

    fn deleteName(self: *HeadersObject, name: []const u8) bool {
        if (!isValidName(name)) return false;
        const k = lowerDup(name);
        defer allocator.free(k);
        self.removeMatches(k);
        return true;
    }

    fn getJoined(self: *const HeadersObject, name: []const u8) ?[]u8 {
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(allocator);
        var found = false;
        for (self.entries.items) |e| {
            if (!std.ascii.eqlIgnoreCase(e.name, name)) continue;
            if (found) out.appendSlice(allocator, ", ") catch @panic("out of memory");
            out.appendSlice(allocator, e.value) catch @panic("out of memory");
            found = true;
        }

        return if (found)
            out.toOwnedSlice(allocator) catch @panic("out of memory")
        else
            null;
    }

    fn hasName(self: *const HeadersObject, name: []const u8) bool {
        for (self.entries.items) |e| if (std.ascii.eqlIgnoreCase(e.name, name)) return true;
        return false;
    }

    fn lessPair(_: void, a: SortPair, b: SortPair) bool {
        return switch (std.mem.order(u8, a.name, b.name)) {
            .lt => true,
            .gt => false,
            .eq => a.order < b.order,
        };
    }

    fn makePairsArray(self: *const HeadersObject, mode: IterMode) V {
        var pairs: std.ArrayList(SortPair) = .empty;
        defer pairs.deinit(allocator);
        for (self.entries.items, 0..) |e, idx| {
            if (!eq(u8, e.name, "set-cookie")) {
                var merged = false;
                for (pairs.items) |*p| {
                    if (!eq(u8, p.name, e.name)) continue;
                    const joined = std.mem.concat(
                        allocator,
                        u8,
                        &.{ p.value, ", ", e.value },
                    ) catch @panic("out of memory");
                    allocator.free(p.value);
                    p.value = joined;
                    merged = true;
                    break;
                }

                if (merged) continue;
            }

            const val = allocator.dupe(u8, e.value) catch @panic("out of memory");
            pairs.append(
                allocator,
                .{ .name = e.name, .value = val, .order = idx },
            ) catch @panic("out of memory");
        }

        std.mem.sort(SortPair, pairs.items, {}, lessPair);
        var out: std.ArrayList(V) = .empty;
        defer out.deinit(allocator);
        for (pairs.items) |p| {
            const item: V = switch (mode) {
                .keys => blk: {
                    allocator.free(p.value);
                    break :blk HttpBody.dupStr(p.name);
                },
                .values => String.adopt(p.value),
                .entries => Collection.make(true, &.{ HttpBody.dupStr(p.name), String.adopt(p.value) }),
            };
            out.append(allocator, item) catch @panic("out of memory");
        }

        return Collection.make(true, out.items);
    }

    fn initFromTuple(self: *HeadersObject, item: V) bool {
        if (!Iterator.canIterate(item) or item.isStr()) {
            return HttpBody.failType("Headers sequence entry must be iterable");
        }

        var inner = Iterator.initBorrowed(item);
        defer inner.deinit();
        var vals: [2]V = .{ .undef, .undef };
        var count: usize = 0;
        while (inner.next()) |elem| {
            if (count < 2) {
                vals[count] = elem;
            } else {
                elem.drop();
            }

            count += 1;
            if (count > 2) break;
        }

        defer for (vals[0..@min(count, 2)]) |v| v.drop();
        if (count != 2) return HttpBody.failType("Headers sequence entry must have length 2");
        const k = RtHelpers.toWebString(vals[0]);
        defer allocator.free(k);
        const v = RtHelpers.toWebString(vals[1]);
        defer allocator.free(v);
        return if (self.appendChecked(k, v))
            true
        else
            HttpBody.failType("Invalid header name or value");
    }

    fn initFromValue(self: *HeadersObject, init_v: V) bool {
        if (init_v.isUndef()) return true;
        if (!init_v.isCol()) {
            return HttpBody.failType("Headers init must be an object, Headers, or iterable");
        }

        const c = init_v.asCol();
        if (c.kind == .headers) {
            for (c.data.headers.?.entries.items) |e| self.appendRaw(e.name, e.value);
            return true;
        }

        if (c.kind == .object) {
            if (c.is_error) return true;
            var pbuf: [ShapeTable.max_dense_props * 2]V = undefined;
            const pairs: []const V = if (c.isDense()) blk: {
                var kbuf: [ShapeTable.max_dense_props]V = undefined;
                const n = ShapeTable.fillKeys(c.shape_id, kbuf[0..c.items.len]);
                for (0..n) |j| {
                    pbuf[j * 2] = kbuf[j];
                    pbuf[j * 2 + 1] = c.items[j];
                }

                break :blk pbuf[0 .. n * 2];
            } else c.items;
            const order = Objects.ownIndices(pairs);
            defer allocator.free(order);
            for (order) |pos| {
                const v = RtHelpers.toWebString(pairs[pos + 1]);
                defer allocator.free(v);
                if (!self.appendChecked(pairs[pos].asStr().bytes, v)) {
                    return HttpBody.failType("Invalid header name or value");
                }
            }

            return true;
        }

        if (Iterator.canIterate(init_v)) {
            var iter = Iterator.initBorrowed(init_v);
            defer iter.deinit();
            while (iter.next()) |item| {
                defer item.drop();
                if (!self.initFromTuple(item)) return false;
            }
        }

        return true;
    }
};

pub const HeadersBuiltin = struct {
    const eq = std.mem.eql;

    fn create(args: []const V) V {
        defer Builtins.release(args);
        const h = HeadersObject.create();
        if (!h.initFromValue(Builtins.arg(args, 0))) {
            h.deinit();
            return .undef;
        }

        return Collection.makeHeaders(h);
    }

    fn getProperty(h: *const HeadersObject, name: []const u8) V {
        _ = h;
        const members =
            [_][]const u8{
                "append",
                "delete",
                "get",
                "getSetCookie",
                "has",
                "set",
                "keys",
                "values",
                "entries",
                "forEach",
            };
        for (members) |m| if (eq(u8, name, m)) fail("Headers methods require direct calls");
        return .undef;
    }

    fn readValidName(args: []const V) ?[]u8 {
        if (args.len < 1) {
            _ = Flow.throwError("TypeError", "Headers method requires a name argument");
            return null;
        }

        const k = RtHelpers.toWebString(args[0]);
        if (!HeadersObject.isValidName(k)) {
            allocator.free(k);
            _ = Flow.throwError("TypeError", "Invalid header name");
            return null;
        }

        return k;
    }

    fn forEachEntry(h: *const HeadersObject, base: V, args: []const V) V {
        const cb = Builtins.arg(args, 0);
        if (!cb.isCall()) {
            return Flow.throwError("TypeError", "Headers.forEach callback must be a function");
        }

        if (args.len > 1 and !args[1].isUndef()) {
            fail("Headers.forEach thisArg is not supported");
        }

        const arr = h.makePairsArray(.entries);
        defer arr.drop();
        for (arr.asCol().items) |pair| {
            const res = cb.asCall().callback(&.{ pair.asCol().items[1], pair.asCol().items[0], base });
            res.drop();
            if (pending != null) return .undef;
        }

        return .undef;
    }

    fn method(comptime name: []const u8, base: V, args: []const V) V {
        const h = base.asCol().data.headers.?;
        if (comptime eq(u8, name, "append") or eq(u8, name, "set")) {
            if (!use_arc) fail("Headers mutation requires ARC");
            if (args.len < 2) {
                return Flow.throwError("TypeError", "Headers mutation requires 2 arguments");
            }

            const k = RtHelpers.toWebString(args[0]);
            defer allocator.free(k);
            const v = RtHelpers.toWebString(args[1]);
            defer allocator.free(v);
            const ok = if (comptime eq(u8, name, "append"))
                h.appendChecked(k, v)
            else
                h.setChecked(k, v);
            return if (ok)
                .undef
            else
                Flow.throwError("TypeError", "Invalid header name or value");
        }

        if (comptime eq(u8, name, "delete")) {
            if (!use_arc) fail("Headers mutation requires ARC");
            const k = readValidName(args) orelse return .undef;
            defer allocator.free(k);
            _ = h.deleteName(k);
            return .undef;
        }

        if (comptime eq(u8, name, "get") or eq(u8, name, "has")) {
            const k = readValidName(args) orelse return .undef;
            defer allocator.free(k);
            if (comptime eq(u8, name, "has")) return boolean(h.hasName(k));
            return if (h.getJoined(k)) |val|
                String.adopt(val)
            else
                V.nil;
        }

        if (comptime eq(u8, name, "getSetCookie")) {
            var out: std.ArrayList(V) = .empty;
            defer out.deinit(allocator);
            for (h.entries.items) |e| {
                if (eq(u8, e.name, "set-cookie")) {
                    out.append(allocator, HttpBody.dupStr(e.value)) catch @panic("out of memory");
                }
            }

            return Collection.make(true, out.items);
        }

        if (comptime eq(u8, name, "keys") or eq(u8, name, "values") or eq(u8, name, "entries")) {
            const mode: IterMode = if (comptime eq(u8, name, "keys"))
                .keys
            else if (comptime eq(u8, name, "values"))
                .values
            else
                .entries;
            const arr = h.makePairsArray(mode);
            defer arr.drop();
            return Collection.makeIterator(arr.asCol(), .values);
        }

        if (comptime eq(u8, name, "forEach")) return forEachEntry(h, base, args);
        fail("unsupported Headers method");
    }
};

// @jex-rt:end
