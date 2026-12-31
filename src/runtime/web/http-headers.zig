// Native Fetch API Headers, Request objects and shared HTTP body helpers.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const feat = _zls.feat;
const ArrayBufferObj = _zls.ArrayBufferObj;
const BinaryViews = _zls.BinaryViews;
const BlobBuiltin = _zls.BlobBuiltin;
const BlobObj = _zls.BlobObj;
const BufferBuiltin = _zls.BufferBuiltin;
const Builtins = _zls.Builtins;
const ByteStorage = _zls.ByteStorage;
const Collection = _zls.Collection;
const Flow = _zls.Flow;
const FormDataBuiltin = _zls.FormDataBuiltin;
const IterMode = _zls.IterMode;
const Iterator = _zls.Iterator;
const JsonBuiltin = _zls.JsonBuiltin;
const Objects = _zls.Objects;
const PromiseBuiltin = _zls.PromiseBuiltin;
const RtHelpers = _zls.RtHelpers;
const ShapeTable = _zls.ShapeTable;
const String = _zls.String;
const TextCodecBuiltin = _zls.TextCodecBuiltin;
const UrlBuiltin = _zls.UrlBuiltin;
const UrlObject = _zls.UrlObject;
const V = _zls.V;
const WebStreams = _zls.WebStreams;
const boolean = _zls.boolean;
const fail = _zls.fail;
const str = _zls.str;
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
        self.entries.append(allocator, .{ .name = allocator.dupe(u8, name) catch @panic("out of memory"), .value = allocator.dupe(u8, value) catch @panic("out of memory") }) catch @panic("out of memory");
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
        return if (found) out.toOwnedSlice(allocator) catch @panic("out of memory") else null;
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
                    const joined = std.mem.concat(allocator, u8, &.{ p.value, ", ", e.value }) catch @panic("out of memory");
                    allocator.free(p.value);
                    p.value = joined;
                    merged = true;
                    break;
                }
                if (merged) continue;
            }
            const val = allocator.dupe(u8, e.value) catch @panic("out of memory");
            pairs.append(allocator, .{ .name = e.name, .value = val, .order = idx }) catch @panic("out of memory");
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
        if (!Iterator.canIterate(item) or item.isStr()) return HttpBody.failType("Headers sequence entry must be iterable");
        var inner = Iterator.initBorrowed(item);
        defer inner.deinit();
        var vals: [2]V = .{ .undef, .undef };
        var count: usize = 0;
        while (inner.next()) |elem| {
            if (count < 2) vals[count] = elem else elem.drop();
            count += 1;
            if (count > 2) break;
        }
        defer for (vals[0..@min(count, 2)]) |v| v.drop();
        if (count != 2) return HttpBody.failType("Headers sequence entry must have length 2");
        const k = RtHelpers.toWebString(vals[0]);
        defer allocator.free(k);
        const v = RtHelpers.toWebString(vals[1]);
        defer allocator.free(v);
        return if (self.appendChecked(k, v)) true else HttpBody.failType("Invalid header name or value");
    }
    fn initFromValue(self: *HeadersObject, init_v: V) bool {
        if (init_v.isUndef()) return true;
        if (!init_v.isCol()) return HttpBody.failType("Headers init must be an object, Headers, or iterable");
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
                if (!self.appendChecked(pairs[pos].asStr().bytes, v)) return HttpBody.failType("Invalid header name or value");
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
        const members = [_][]const u8{ "append", "delete", "get", "getSetCookie", "has", "set", "keys", "values", "entries", "forEach" };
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
        if (!cb.isCall()) return Flow.throwError("TypeError", "Headers.forEach callback must be a function");
        if (args.len > 1 and !args[1].isUndef()) fail("Headers.forEach thisArg is not supported");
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
            if (args.len < 2) return Flow.throwError("TypeError", "Headers mutation requires 2 arguments");
            const k = RtHelpers.toWebString(args[0]);
            defer allocator.free(k);
            const v = RtHelpers.toWebString(args[1]);
            defer allocator.free(v);
            const ok = if (comptime eq(u8, name, "append")) h.appendChecked(k, v) else h.setChecked(k, v);
            return if (ok) .undef else Flow.throwError("TypeError", "Invalid header name or value");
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
            return if (h.getJoined(k)) |val| String.adopt(val) else V.nil;
        }
        if (comptime eq(u8, name, "getSetCookie")) {
            var out: std.ArrayList(V) = .empty;
            defer out.deinit(allocator);
            for (h.entries.items) |e| {
                if (eq(u8, e.name, "set-cookie")) out.append(allocator, HttpBody.dupStr(e.value)) catch @panic("out of memory");
            }
            return Collection.make(true, out.items);
        }
        if (comptime eq(u8, name, "keys") or eq(u8, name, "values") or eq(u8, name, "entries")) {
            const mode: IterMode = if (comptime eq(u8, name, "keys")) .keys else if (comptime eq(u8, name, "values")) .values else .entries;
            const arr = h.makePairsArray(mode);
            defer arr.drop();
            return Collection.makeIterator(arr.asCol(), .values);
        }
        if (comptime eq(u8, name, "forEach")) return forEachEntry(h, base, args);
        fail("unsupported Headers method");
    }
};

pub const HttpBody = struct {
    const Extracted = struct { bytes: []u8, content_type: ?[]const u8, owned_ct: ?[]u8 = null, has_body: bool };
    const eq = std.mem.eql;

    fn failType(msg: []const u8) bool {
        _ = Flow.throwError("TypeError", msg);
        return false;
    }
    fn dupStr(s: []const u8) V {
        return if (s.len == 0) str("") else String.adopt(allocator.dupe(u8, s) catch @panic("out of memory"));
    }
    fn parseUrlArg(v: V) ?[]u8 {
        if (v.isCol() and v.asCol().kind == .url) return v.asCol().data.url.?.formatHref();
        if (v.isUndef() or v.isCol() or v.isCall()) {
            _ = Flow.throwError("TypeError", "Invalid URL");
            return null;
        }
        const raw = RtHelpers.toWebString(v);
        defer allocator.free(raw);
        const parsed = UrlBuiltin.parseUrl(raw, null) orelse {
            _ = Flow.throwError("TypeError", "Failed to parse URL");
            return null;
        };
        defer parsed.deinit();
        return parsed.formatHref();
    }
    fn setDefaultContentType(headers_col: *Collection, ct: ?[]const u8) void {
        if (ct) |val| if (!headers_col.data.headers.?.hasName("content-type")) {
            _ = headers_col.data.headers.?.appendChecked("content-type", val);
        };
    }
    fn extract(v: V) ?Extracted {
        if (v.isUndef() or v.isNil()) return .{ .bytes = &.{}, .content_type = null, .has_body = false };
        if (v.isStr()) return .{ .bytes = UrlObject.dupe(v.asStr().bytes), .content_type = "text/plain;charset=UTF-8", .has_body = true };
        if (v.isCol()) {
            if (v.asCol().kind == .search_params) {
                return .{ .bytes = v.asCol().data.search_params.?.serialize(), .content_type = "application/x-www-form-urlencoded;charset=UTF-8", .has_body = true };
            }
            if (v.asCol().kind == .form_data) {
                const ser = FormDataBuiltin.serializeMultipart(v.asCol().data.form_data.?);
                return .{ .bytes = ser.bytes, .content_type = ser.content_type, .owned_ct = ser.content_type, .has_body = true };
            }
            if (v.asCol().kind == .blob) {
                const b = v.asCol().data.blob.?;
                return .{ .bytes = UrlObject.dupe(b.data), .content_type = if (b.mime.len > 0) b.mime else null, .has_body = true };
            }
            if (BinaryViews.extractBytes(v)) |bs| return .{ .bytes = UrlObject.dupe(bs), .content_type = null, .has_body = true };
            if (comptime feat.streams) if (v.asCol().kind == .web_stream and v.asCol().data.web_stream.?.kind == .readable) {
                const ws = v.asCol().data.web_stream.?;
                var out: std.ArrayList(u8) = .empty;
                defer out.deinit(allocator);
                for (ws.r_queue.items) |chunk| {
                    if (BinaryViews.extractBytes(chunk)) |bs| {
                        out.appendSlice(allocator, bs) catch @panic("out of memory");
                    } else if (chunk.isStr()) {
                        out.appendSlice(allocator, chunk.asStr().bytes) catch @panic("out of memory");
                    }
                    chunk.drop();
                }
                ws.r_queue.clearRetainingCapacity();
                ws.r_state = .closed;
                return .{ .bytes = out.toOwnedSlice(allocator) catch @panic("out of memory"), .content_type = null, .has_body = true };
            };
            if (v.asCol().kind == .url) return .{ .bytes = v.asCol().data.url.?.formatHref(), .content_type = "text/plain;charset=UTF-8", .has_body = true };
            _ = Flow.throwError("TypeError", "Unsupported body type");
            return null;
        }
        if (v.isCall()) {
            _ = Flow.throwError("TypeError", "Unsupported body type");
            return null;
        }
        return .{ .bytes = RtHelpers.toWebString(v), .content_type = "text/plain;charset=UTF-8", .has_body = true };
    }
    fn consume(comptime name: []const u8, body: []const u8, headers_col: *Collection, body_used: *bool) V {
        if (!use_arc) fail("Promise and async require ARC");
        const p = Collection.makePromise();
        if (body_used.*) {
            PromiseBuiltin.rejectPromise(p.asCol(), Flow.makeNamedError("TypeError", str("Body is unusable")));
            return p;
        }
        body_used.* = true;
        if (comptime eq(u8, name, "bytes")) {
            const copy = allocator.dupe(u8, body) catch @panic("out of memory");
            PromiseBuiltin.resolvePromise(p.asCol(), BufferBuiltin.makeFromRaw(copy, false));
            return p;
        }
        if (comptime eq(u8, name, "arrayBuffer")) {
            const copy = allocator.dupe(u8, body) catch @panic("out of memory");
            PromiseBuiltin.resolvePromise(p.asCol(), Collection.makeArrayBuffer(ArrayBufferObj.wrap(ByteStorage.adopt(copy))));
            return p;
        }
        if (comptime eq(u8, name, "blob")) {
            const raw_ct = headers_col.data.headers.?.getJoined("content-type");
            defer if (raw_ct) |ct| allocator.free(ct);
            const mime: []u8 = if (raw_ct) |ct| BlobBuiltin.normalizeType(ct) else &.{};
            const blob = allocator.create(BlobObj) catch @panic("out of memory");
            blob.* = .{ .data = BlobObj.dupeBytes(body), .mime = mime };
            PromiseBuiltin.resolvePromise(p.asCol(), Collection.makeBlob(blob));
            return p;
        }
        if (comptime eq(u8, name, "formData")) {
            const raw_ct = headers_col.data.headers.?.getJoined("content-type");
            defer if (raw_ct) |ct| allocator.free(ct);
            if (FormDataBuiltin.parseFromBody(body, raw_ct)) |fd| {
                PromiseBuiltin.resolvePromise(p.asCol(), Collection.makeFormData(fd));
            } else {
                PromiseBuiltin.rejectPromise(p.asCol(), Flow.caught());
            }
            return p;
        }
        const trimmed = if (body.len >= 3 and body[0] == 0xEF and body[1] == 0xBB and body[2] == 0xBF) body[3..] else body;
        const decoded = TextCodecBuiltin.decodeUtf8(trimmed, false).?;
        if (comptime eq(u8, name, "text")) {
            PromiseBuiltin.resolvePromise(p.asCol(), String.adopt(decoded));
            return p;
        }
        if (comptime eq(u8, name, "json")) {
            const parsed = JsonBuiltin.parse(&.{String.adopt(decoded)});
            if (pending != null) {
                parsed.drop();
                PromiseBuiltin.rejectPromise(p.asCol(), Flow.caught());
            } else PromiseBuiltin.resolvePromise(p.asCol(), parsed);
            return p;
        }
        fail("unsupported body method");
    }
};

pub const RequestObject = struct {
    url: []u8,
    method: []u8,
    headers_col: *Collection,
    body: []u8,
    has_body: bool,
    body_used: bool = false,
    redirect: []u8,

    fn deinit(self: *RequestObject) void {
        if (self.url.len > 0) allocator.free(self.url);
        if (self.method.len > 0) allocator.free(self.method);
        self.headers_col.drop();
        if (self.body.len > 0) allocator.free(self.body);
        if (self.redirect.len > 0) allocator.free(self.redirect);
        allocator.destroy(self);
    }
    fn clone(self: *const RequestObject) *RequestObject {
        const r = allocator.create(RequestObject) catch @panic("out of memory");
        r.* = .{
            .url = UrlObject.dupe(self.url),
            .method = UrlObject.dupe(self.method),
            .headers_col = Collection.makeHeaders(self.headers_col.data.headers.?.clone()).asCol(),
            .body = UrlObject.dupe(self.body),
            .has_body = self.has_body,
            .redirect = UrlObject.dupe(self.redirect),
        };
        return r;
    }
    fn reaches(self: *const RequestObject, target: *Collection) bool {
        return self.headers_col.reaches(target);
    }
};

pub const RequestBuiltin = struct {
    const eq = std.mem.eql;

    fn normalizeMethod(raw: []const u8) ?[]u8 {
        if (!HeadersObject.isValidName(raw)) return null;
        if (std.ascii.eqlIgnoreCase(raw, "connect") or std.ascii.eqlIgnoreCase(raw, "trace") or std.ascii.eqlIgnoreCase(raw, "track")) return null;
        for ([_][]const u8{ "GET", "POST", "PUT", "DELETE", "PATCH", "HEAD", "OPTIONS" }) |m| {
            if (std.ascii.eqlIgnoreCase(raw, m)) return UrlObject.dupe(m);
        }
        return UrlObject.dupe(raw);
    }
    fn initBase(input: V) ?*RequestObject {
        if (input.isCol() and input.asCol().kind == .http_request) {
            const src = input.asCol().data.http_request.?;
            if (src.body_used) {
                _ = Flow.throwError("TypeError", "Body is unusable");
                return null;
            }
            return src.clone();
        }
        const href = HttpBody.parseUrlArg(input) orelse return null;
        const r = allocator.create(RequestObject) catch @panic("out of memory");
        r.* = .{ .url = href, .method = UrlObject.dupe("GET"), .headers_col = Collection.makeHeaders(HeadersObject.create()).asCol(), .body = &.{}, .has_body = false, .redirect = UrlObject.dupe("follow") };
        return r;
    }
    fn applyInit(r: *RequestObject, init_v: V) bool {
        if (init_v.isUndef() or init_v.isNil()) return true;
        if (!init_v.isCol() or init_v.asCol().kind != .object) return HttpBody.failType("RequestInit must be an object");
        const obj = init_v.asCol();
        if (obj.lookup("method")) |slot| if (!slot.*.isUndef()) {
            const raw = RtHelpers.toWebString(slot.*);
            defer allocator.free(raw);
            UrlObject.replace(&r.method, normalizeMethod(raw) orelse return HttpBody.failType("Invalid HTTP method"));
        };
        if (obj.lookup("redirect")) |slot| if (!slot.*.isUndef()) {
            const raw = RtHelpers.toWebString(slot.*);
            if (!eq(u8, raw, "follow") and !eq(u8, raw, "error") and !eq(u8, raw, "manual")) {
                allocator.free(raw);
                return HttpBody.failType("Invalid redirect mode");
            }
            UrlObject.replace(&r.redirect, raw);
        };
        if (obj.lookup("headers")) |slot| if (!slot.*.isUndef()) {
            const next_h = HeadersObject.create();
            if (!next_h.initFromValue(slot.*)) {
                next_h.deinit();
                return false;
            }
            r.headers_col.drop();
            r.headers_col = Collection.makeHeaders(next_h).asCol();
        };
        if (obj.lookup("body")) |slot| if (!slot.*.isUndef()) {
            const ext = HttpBody.extract(slot.*) orelse return false;
            defer if (ext.owned_ct) |ct| allocator.free(ct);
            UrlObject.replace(&r.body, ext.bytes);
            r.has_body = ext.has_body;
            HttpBody.setDefaultContentType(r.headers_col, ext.content_type);
        };
        return true;
    }
    fn build(input: V, init_v: V) ?*RequestObject {
        const r = initBase(input) orelse return null;
        var ok = false;
        defer if (!ok) r.deinit();
        if (!applyInit(r, init_v)) return null;
        if (r.has_body and (eq(u8, r.method, "GET") or eq(u8, r.method, "HEAD"))) {
            _ = Flow.throwError("TypeError", "Request with GET/HEAD method cannot have body");
            return null;
        }
        ok = true;
        return r;
    }
    fn create(args: []const V) V {
        defer Builtins.release(args);
        if (args.len < 1) return Flow.throwError("TypeError", "Request requires at least 1 argument");
        return if (build(Builtins.arg(args, 0), Builtins.arg(args, 1))) |r| Collection.makeHttpRequest(r) else .undef;
    }
    fn getProperty(r: *const RequestObject, name: []const u8) V {
        if (eq(u8, name, "url")) return HttpBody.dupStr(r.url);
        if (eq(u8, name, "method")) return HttpBody.dupStr(r.method);
        if (eq(u8, name, "headers")) return r.headers_col.read();
        if (eq(u8, name, "bodyUsed")) return boolean(r.body_used);
        if (eq(u8, name, "body")) return if (r.has_body) (if (comptime feat.streams) WebStreams.fromBytes(r.body) else V.nil) else V.nil;
        if (eq(u8, name, "redirect")) return HttpBody.dupStr(r.redirect);
        if (eq(u8, name, "text") or eq(u8, name, "json") or eq(u8, name, "bytes") or eq(u8, name, "arrayBuffer") or eq(u8, name, "blob") or eq(u8, name, "formData") or eq(u8, name, "clone")) {
            fail("Request methods require direct calls");
        }
        return .undef;
    }
    fn method(comptime name: []const u8, base: V, args: []const V) V {
        _ = args;
        const r = base.asCol().data.http_request.?;
        if (comptime eq(u8, name, "text") or eq(u8, name, "json") or eq(u8, name, "bytes") or eq(u8, name, "arrayBuffer") or eq(u8, name, "blob") or eq(u8, name, "formData")) {
            return HttpBody.consume(name, r.body, r.headers_col, &r.body_used);
        }
        if (comptime eq(u8, name, "clone")) {
            return if (r.body_used) Flow.throwError("TypeError", "Body is unusable") else Collection.makeHttpRequest(r.clone());
        }
        fail("unsupported Request method");
    }
};
