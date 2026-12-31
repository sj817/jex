// Native WHATWG URLSearchParams storage, form-urlencoded & URL percent-encoding codecs, and methods.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const BufferBuiltin = _zls.BufferBuiltin;
const Builtins = _zls.Builtins;
const Collection = _zls.Collection;
const Iterator = _zls.Iterator;
const Objects = _zls.Objects;
const RtHelpers = _zls.RtHelpers;
const ShapeTable = _zls.ShapeTable;
const String = _zls.String;
const TextCodecBuiltin = _zls.TextCodecBuiltin;
const UrlObject = _zls.UrlObject;
const V = _zls.V;
const boolean = _zls.boolean;
const fail = _zls.fail;
var allocator: std.mem.Allocator = undefined;
var pending: ?V = null;
// @jex-zls:end
pub const SearchParams = struct {
    const Pair = struct { key: []u8, value: []u8 };
    const hex_upper = "0123456789ABCDEF";
    const EncodeSet = enum { c0, fragment, query, special_query, path, userinfo, file_path };

    entries: std.ArrayList(Pair) = .empty,
    owner_url: ?*UrlObject = null,

    fn create() *SearchParams {
        const sp = allocator.create(SearchParams) catch @panic("out of memory");
        sp.* = .{};
        return sp;
    }
    fn deinit(self: *SearchParams) void {
        self.clearPairs();
        self.entries.deinit(allocator);
        allocator.destroy(self);
    }
    fn clone(self: *const SearchParams) *SearchParams {
        const copy = create();
        for (self.entries.items) |pair| copy.appendCopy(pair.key, pair.value);
        return copy;
    }
    fn clearPairs(self: *SearchParams) void {
        for (self.entries.items) |pair| {
            allocator.free(pair.key);
            allocator.free(pair.value);
        }
        self.entries.clearRetainingCapacity();
    }
    fn appendCopy(self: *SearchParams, key: []const u8, value: []const u8) void {
        const k = allocator.dupe(u8, key) catch @panic("out of memory");
        const v = allocator.dupe(u8, value) catch @panic("out of memory");
        self.entries.append(allocator, .{ .key = k, .value = v }) catch @panic("out of memory");
    }
    fn needsEncode(b: u8, mode: EncodeSet) bool {
        if (b <= 0x1F or b > 0x7E) return true;
        return switch (mode) {
            .c0 => false,
            .fragment => b == ' ' or b == '"' or b == '<' or b == '>' or b == '`',
            .query => b == ' ' or b == '"' or b == '#' or b == '<' or b == '>',
            .special_query => b == ' ' or b == '"' or b == '#' or b == '<' or b == '>' or b == '\'',
            .path => b == ' ' or b == '"' or b == '#' or b == '<' or b == '>' or b == '?' or b == '`' or b == '{' or b == '}',
            .file_path => b == '%' or b == ' ' or b == '"' or b == '#' or b == '<' or b == '>' or b == '?' or b == '`' or b == '{' or b == '}' or b == '[' or b == ']' or b == '^' or b == '|',
            .userinfo => b == ' ' or b == '"' or b == '#' or b == '<' or b == '>' or b == '?' or b == '`' or b == '{' or b == '}' or b == '/' or b == ':' or b == ';' or b == '=' or b == '@' or b == '[' or b == '\\' or b == ']' or b == '^' or b == '|',
        };
    }
    fn percentEncode(raw: []const u8, mode: EncodeSet) []u8 {
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(allocator);
        for (raw) |b| {
            if (needsEncode(b, mode)) {
                out.appendSlice(allocator, &.{ '%', hex_upper[b >> 4], hex_upper[b & 0x0F] }) catch @panic("out of memory");
            } else out.append(allocator, b) catch @panic("out of memory");
        }
        return out.toOwnedSlice(allocator) catch @panic("out of memory");
    }
    fn decodePercent(raw: []const u8, plus_as_space: bool) []u8 {
        var bytes: std.ArrayList(u8) = .empty;
        defer bytes.deinit(allocator);
        var i: usize = 0;
        while (i < raw.len) {
            if (plus_as_space and raw[i] == '+') {
                bytes.append(allocator, ' ') catch @panic("out of memory");
                i += 1;
            } else if (raw[i] == '%' and i + 2 < raw.len) {
                if (BufferBuiltin.hexNibble(raw[i + 1])) |hi| {
                    if (BufferBuiltin.hexNibble(raw[i + 2])) |lo| {
                        bytes.append(allocator, (hi << 4) | lo) catch @panic("out of memory");
                        i += 3;
                        continue;
                    }
                }
                bytes.append(allocator, '%') catch @panic("out of memory");
                i += 1;
            } else {
                bytes.append(allocator, raw[i]) catch @panic("out of memory");
                i += 1;
            }
        }
        return TextCodecBuiltin.decodeUtf8(bytes.items, false).?;
    }
    fn parseQueryInto(self: *SearchParams, raw: []const u8) void {
        const s = if (raw.len > 0 and raw[0] == '?') raw[1..] else raw;
        if (s.len == 0) return;
        var pos: usize = 0;
        while (pos <= s.len) {
            const end = if (std.mem.indexOfScalar(u8, s[pos..], '&')) |rel| pos + rel else s.len;
            const seg = s[pos..end];
            if (seg.len > 0) {
                const eq_pos = std.mem.indexOfScalar(u8, seg, '=');
                const raw_k = if (eq_pos) |idx| seg[0..idx] else seg;
                const raw_v = if (eq_pos) |idx| seg[idx + 1 ..] else "";
                self.entries.append(allocator, .{
                    .key = decodePercent(raw_k, true),
                    .value = decodePercent(raw_v, true),
                }) catch @panic("out of memory");
            }
            if (end == s.len) break;
            pos = end + 1;
        }
    }
    fn isFormSafe(b: u8) bool {
        return (b >= 'A' and b <= 'Z') or (b >= 'a' and b <= 'z') or (b >= '0' and b <= '9') or
            b == '*' or b == '-' or b == '.' or b == '_';
    }
    fn appendFormEncoded(out: *std.ArrayList(u8), bytes: []const u8) void {
        for (bytes) |b| {
            if (b == ' ') {
                out.append(allocator, '+') catch @panic("out of memory");
            } else if (isFormSafe(b)) {
                out.append(allocator, b) catch @panic("out of memory");
            } else {
                out.appendSlice(allocator, &.{ '%', hex_upper[b >> 4], hex_upper[b & 0x0F] }) catch @panic("out of memory");
            }
        }
    }
    fn serialize(self: *const SearchParams) []u8 {
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(allocator);
        for (self.entries.items, 0..) |pair, idx| {
            if (idx > 0) out.append(allocator, '&') catch @panic("out of memory");
            appendFormEncoded(&out, pair.key);
            out.append(allocator, '=') catch @panic("out of memory");
            appendFormEncoded(&out, pair.value);
        }
        return out.toOwnedSlice(allocator) catch @panic("out of memory");
    }
    fn syncOwner(self: *SearchParams) void {
        if (self.owner_url) |u| u.syncFromParams(self);
    }
};

pub const UrlParamsBuiltin = struct {
    const eq = std.mem.eql;
    const throwCodeError = RtHelpers.throwCodeError;
    const toWebString = RtHelpers.toWebString;

    const Utf16Cursor = struct {
        bytes: []const u8,
        pos: usize = 0,
        pending_low: ?u16 = null,

        fn next(self: *Utf16Cursor) ?u16 {
            if (self.pending_low) |lo| {
                self.pending_low = null;
                return lo;
            }
            if (self.pos >= self.bytes.len) return null;
            const n = std.unicode.utf8ByteSequenceLength(self.bytes[self.pos]) catch 1;
            if (self.pos + n > self.bytes.len) {
                const b = self.bytes[self.pos];
                self.pos += 1;
                return b;
            }
            const cp = std.unicode.utf8Decode(self.bytes[self.pos..][0..n]) catch 0xFFFD;
            self.pos += n;
            if (cp <= 0xFFFF) return @intCast(cp);
            const adj = cp - 0x10000;
            self.pending_low = @intCast(0xDC00 | (adj & 0x3FF));
            return @intCast(0xD800 | (adj >> 10));
        }
    };

    fn compareUtf16(a: []const u8, b: []const u8) std.math.Order {
        var ca = Utf16Cursor{ .bytes = a };
        var cb = Utf16Cursor{ .bytes = b };
        while (true) {
            const ua = ca.next();
            const ub = cb.next();
            if (ua == null and ub == null) return .eq;
            if (ua == null) return .lt;
            if (ub == null) return .gt;
            if (ua.? < ub.?) return .lt;
            if (ua.? > ub.?) return .gt;
        }
    }
    fn sortPairsStable(items: []SearchParams.Pair) void {
        if (items.len <= 1) return;
        const scratch = allocator.alloc(SearchParams.Pair, items.len) catch @panic("out of memory");
        defer allocator.free(scratch);
        var width: usize = 1;
        while (width < items.len) : (width *= 2) {
            var lo: usize = 0;
            while (lo < items.len) : (lo += width * 2) {
                const mid = @min(lo + width, items.len);
                const hi = @min(lo + width * 2, items.len);
                var i = lo;
                var j = mid;
                var k = lo;
                while (i < mid and j < hi) : (k += 1) {
                    if (compareUtf16(items[i].key, items[j].key) != .gt) {
                        scratch[k] = items[i];
                        i += 1;
                    } else {
                        scratch[k] = items[j];
                        j += 1;
                    }
                }
                while (i < mid) : ({
                    i += 1;
                    k += 1;
                }) scratch[k] = items[i];
                while (j < hi) : ({
                    j += 1;
                    k += 1;
                }) scratch[k] = items[j];
            }
            @memcpy(items, scratch);
        }
    }
    fn initFromTuple(sp: *SearchParams, item: V) bool {
        if (item.isCol() and item.asCol().kind == .array) {
            if (item.asCol().items.len != 2) {
                _ = throwCodeError("TypeError", "ERR_INVALID_TUPLE", "Each query pair must be an iterable [name, value] tuple");
                return false;
            }
            sp.entries.append(allocator, .{
                .key = toWebString(item.asCol().items[0]),
                .value = toWebString(item.asCol().items[1]),
            }) catch @panic("out of memory");
            return true;
        }
        if (!Iterator.canIterate(item) or item.isStr()) {
            _ = throwCodeError("TypeError", "ERR_INVALID_TUPLE", "Each query pair must be an iterable [name, value] tuple");
            return false;
        }
        var inner = Iterator.initBorrowed(item);
        defer inner.deinit();
        var vals: [2]V = .{ .undef, .undef };
        var count: usize = 0;
        while (inner.next()) |elem| {
            if (count < 2) {
                vals[count] = elem;
                count += 1;
            } else {
                elem.drop();
                count += 1;
                break;
            }
        }
        defer for (vals[0..@min(count, 2)]) |v| v.drop();
        if (count != 2) {
            _ = throwCodeError("TypeError", "ERR_INVALID_TUPLE", "Each query pair must be an iterable [name, value] tuple");
            return false;
        }
        sp.entries.append(allocator, .{ .key = toWebString(vals[0]), .value = toWebString(vals[1]) }) catch @panic("out of memory");
        return true;
    }
    fn create(args: []const V) V {
        defer Builtins.release(args);
        const sp = SearchParams.create();
        const init = Builtins.arg(args, 0);
        if (init.isUndef()) return Collection.makeSearchParams(sp);
        if (init.isStr()) {
            sp.parseQueryInto(init.asStr().bytes);
            return Collection.makeSearchParams(sp);
        }
        if (init.isCol()) {
            const c = init.asCol();
            if (c.kind == .search_params) {
                for (c.data.search_params.?.entries.items) |pair| sp.appendCopy(pair.key, pair.value);
                return Collection.makeSearchParams(sp);
            }
            if (c.kind == .object) {
                if (!c.is_error) {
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
                        const k = allocator.dupe(u8, pairs[pos].asStr().bytes) catch @panic("out of memory");
                        sp.entries.append(allocator, .{ .key = k, .value = toWebString(pairs[pos + 1]) }) catch @panic("out of memory");
                    }
                }
                return Collection.makeSearchParams(sp);
            }
            if (Iterator.canIterate(init)) {
                var iter = Iterator.initBorrowed(init);
                defer iter.deinit();
                while (iter.next()) |item| {
                    defer item.drop();
                    if (!initFromTuple(sp, item)) {
                        sp.deinit();
                        return .undef;
                    }
                }
            }
            return Collection.makeSearchParams(sp);
        }
        const raw = toWebString(init);
        defer allocator.free(raw);
        sp.parseQueryInto(raw);
        return Collection.makeSearchParams(sp);
    }
    fn getProperty(sp: *SearchParams, name: []const u8) V {
        if (eq(u8, name, "size")) return Builtins.size(sp.entries.items.len);
        const members = [_][]const u8{
            "append", "delete",   "get",  "getAll", "has",     "set",
            "sort",   "toString", "keys", "values", "entries", "forEach",
        };
        for (members) |m| if (eq(u8, name, m)) fail("URLSearchParams methods require direct calls");
        return .undef;
    }
    fn deleteEntries(sp: *SearchParams, args: []const V) V {
        if (args.len < 1) return throwCodeError("TypeError", "ERR_MISSING_ARGS", "The \"name\" argument must be specified");
        if (!use_arc) fail("URLSearchParams mutation requires ARC");
        const key = toWebString(args[0]);
        defer allocator.free(key);
        const val_filter: ?[]u8 = if (args.len > 1 and !args[1].isUndef()) toWebString(args[1]) else null;
        defer if (val_filter) |vf| allocator.free(vf);
        var write: usize = 0;
        for (sp.entries.items) |pair| {
            const match_k = eq(u8, pair.key, key);
            const match_v = if (val_filter) |vf| eq(u8, pair.value, vf) else true;
            if (match_k and match_v) {
                allocator.free(pair.key);
                allocator.free(pair.value);
            } else {
                sp.entries.items[write] = pair;
                write += 1;
            }
        }
        sp.entries.items.len = write;
        sp.syncOwner();
        return .undef;
    }
    fn setEntry(sp: *SearchParams, args: []const V) V {
        if (args.len < 2) return throwCodeError("TypeError", "ERR_MISSING_ARGS", "The \"name\" and \"value\" arguments must be specified");
        if (!use_arc) fail("URLSearchParams mutation requires ARC");
        const key = toWebString(args[0]);
        const val = toWebString(args[1]);
        var found = false;
        var write: usize = 0;
        for (sp.entries.items) |pair| {
            if (eq(u8, pair.key, key)) {
                if (!found) {
                    allocator.free(pair.value);
                    sp.entries.items[write] = .{ .key = pair.key, .value = val };
                    write += 1;
                    found = true;
                } else {
                    allocator.free(pair.key);
                    allocator.free(pair.value);
                }
            } else {
                sp.entries.items[write] = pair;
                write += 1;
            }
        }
        sp.entries.items.len = write;
        if (found) allocator.free(key) else sp.entries.append(allocator, .{ .key = key, .value = val }) catch @panic("out of memory");
        sp.syncOwner();
        return .undef;
    }
    fn forEachEntry(sp: *SearchParams, base: V, args: []const V) V {
        const cb = Builtins.arg(args, 0);
        if (!cb.isCall()) fail("collection callback must be a function");
        if (args.len > 1 and !args[1].isUndef()) fail("URLSearchParams.forEach thisArg is not supported");
        const fn_val = cb.asCall();
        var i: usize = 0;
        while (i < sp.entries.items.len) : (i += 1) {
            const k = String.adopt(allocator.dupe(u8, sp.entries.items[i].key) catch @panic("out of memory"));
            defer k.drop();
            const v = String.adopt(allocator.dupe(u8, sp.entries.items[i].value) catch @panic("out of memory"));
            defer v.drop();
            const res = fn_val.callback(&.{ v, k, base });
            res.drop();
            if (pending != null) return .undef;
        }
        return .undef;
    }
    fn method(comptime name: []const u8, base: V, args: []const V) V {
        const sp = base.asCol().data.search_params.?;
        if (comptime eq(u8, name, "append")) {
            if (args.len < 2) return throwCodeError("TypeError", "ERR_MISSING_ARGS", "The \"name\" and \"value\" arguments must be specified");
            if (!use_arc) fail("URLSearchParams mutation requires ARC");
            sp.entries.append(allocator, .{ .key = toWebString(args[0]), .value = toWebString(args[1]) }) catch @panic("out of memory");
            sp.syncOwner();
            return .undef;
        }
        if (comptime eq(u8, name, "delete")) return deleteEntries(sp, args);
        if (comptime eq(u8, name, "get")) {
            if (args.len < 1) return throwCodeError("TypeError", "ERR_MISSING_ARGS", "The \"name\" argument must be specified");
            const key = toWebString(args[0]);
            defer allocator.free(key);
            for (sp.entries.items) |pair| {
                if (eq(u8, pair.key, key)) return String.adopt(allocator.dupe(u8, pair.value) catch @panic("out of memory"));
            }
            return .nil;
        }
        if (comptime eq(u8, name, "getAll")) {
            if (args.len < 1) return throwCodeError("TypeError", "ERR_MISSING_ARGS", "The \"name\" argument must be specified");
            const key = toWebString(args[0]);
            defer allocator.free(key);
            var out: std.ArrayList(V) = .empty;
            defer out.deinit(allocator);
            for (sp.entries.items) |pair| {
                if (eq(u8, pair.key, key)) {
                    out.append(allocator, String.adopt(allocator.dupe(u8, pair.value) catch @panic("out of memory"))) catch @panic("out of memory");
                }
            }
            return Collection.make(true, out.items);
        }
        if (comptime eq(u8, name, "has")) {
            if (args.len < 1) return throwCodeError("TypeError", "ERR_MISSING_ARGS", "The \"name\" argument must be specified");
            const key = toWebString(args[0]);
            defer allocator.free(key);
            const val_filter: ?[]u8 = if (args.len > 1 and !args[1].isUndef()) toWebString(args[1]) else null;
            defer if (val_filter) |vf| allocator.free(vf);
            for (sp.entries.items) |pair| {
                if (eq(u8, pair.key, key) and (val_filter == null or eq(u8, pair.value, val_filter.?))) return boolean(true);
            }
            return boolean(false);
        }
        if (comptime eq(u8, name, "set")) return setEntry(sp, args);
        if (comptime eq(u8, name, "sort")) {
            if (!use_arc) fail("URLSearchParams mutation requires ARC");
            sortPairsStable(sp.entries.items);
            sp.syncOwner();
            return .undef;
        }
        if (comptime eq(u8, name, "toString")) return String.adopt(sp.serialize());
        if (comptime eq(u8, name, "keys")) return Collection.makeIterator(base.asCol(), .keys);
        if (comptime eq(u8, name, "values")) return Collection.makeIterator(base.asCol(), .values);
        if (comptime eq(u8, name, "entries")) return Collection.makeIterator(base.asCol(), .entries);
        if (comptime eq(u8, name, "forEach")) return forEachEntry(sp, base, args);
        fail("unsupported URLSearchParams method");
    }
};
