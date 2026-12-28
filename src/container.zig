// Heap containers, live iterators and spread builders shared across runtime modules.
// Arrays store dense values. Objects store alternating literal keys and values.
// Maps and Sets store insertion-ordered tables with O(1) SameValueZero lookup.
// A no-ARC copy retains the source identity for strict equality. The frontend
// rejects shared writes in that mode, so copies can never diverge.
const Collection = struct {
    const Kind = enum { array, object, map, set, iterator, date, regexp, promise, async_frame, bytes, url, search_params, text_codec, crypto_hash, headers, http_request, http_response, http_server, http_incoming, http_server_res, http_client_req };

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
    bytes: ?*ByteView = null,
    url: ?*UrlObject = null,
    search_params: ?*SearchParams = null,
    text_codec: ?*TextCodec = null,
    crypto_hash: ?*CryptoHasher = null,
    headers: ?*HeadersObject = null,
    http_request: ?*RequestObject = null,
    http_response: ?*ResponseObject = null,
    http_server: ?*HttpServer = null,
    http_incoming: ?*HttpIncoming = null,
    http_server_res: ?*HttpServerRes = null,
    http_client_req: ?*HttpClientReq = null,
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
    fn makeBytes(view: *ByteView) V {
        next_id += 1;
        const self = create(.bytes, 0, next_id);
        self.bytes = view;
        return .{ .collection = self };
    }
    fn makeUrl(u: *UrlObject) V {
        next_id += 1;
        const self = create(.url, 0, next_id);
        self.url = u;
        return .{ .collection = self };
    }
    fn makeSearchParams(sp: *SearchParams) V {
        next_id += 1;
        const self = create(.search_params, 0, next_id);
        self.search_params = sp;
        return .{ .collection = self };
    }
    fn makeTextCodec(tc: *TextCodec) V {
        next_id += 1;
        const self = create(.text_codec, 0, next_id);
        self.text_codec = tc;
        return .{ .collection = self };
    }
    fn makeCryptoHash(h: *CryptoHasher) V {
        next_id += 1;
        const self = create(.crypto_hash, 0, next_id);
        self.crypto_hash = h;
        return .{ .collection = self };
    }
    fn makePtr(comptime kind: Kind, comptime field: []const u8, ptr: anytype) V {
        next_id += 1;
        const self = create(kind, 0, next_id);
        @field(self, field) = ptr;
        return .{ .collection = self };
    }
    fn makeHeaders(h: *HeadersObject) V {
        return makePtr(.headers, "headers", h);
    }
    fn makeHttpRequest(r: *RequestObject) V {
        return makePtr(.http_request, "http_request", r);
    }
    fn makeHttpResponse(r: *ResponseObject) V {
        return makePtr(.http_response, "http_response", r);
    }
    fn makeHttpServer(s: *HttpServer) V {
        return makePtr(.http_server, "http_server", s);
    }
    fn makeHttpIncoming(inc: *HttpIncoming) V {
        return makePtr(.http_incoming, "http_incoming", inc);
    }
    fn makeHttpServerRes(res: *HttpServerRes) V {
        return makePtr(.http_server_res, "http_server_res", res);
    }
    fn makeHttpClientReq(req: *HttpClientReq) V {
        return makePtr(.http_client_req, "http_client_req", req);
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
            .array, .set, .bytes => {
                defer src.drop();
                return makeIterator(c, .values);
            },
            .map, .search_params => {
                defer src.drop();
                return makeIterator(c, .entries);
            },
            .headers => {
                defer src.drop();
                const arr = c.headers.?.makePairsArray(.entries);
                defer arr.drop();
                return makeIterator(arr.collection, .values);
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
        if (self.kind == .crypto_hash) fail("stateful crypto Hash/Hmac requires ARC");
        if (self.kind == .url) {
            const copy = create(.url, 0, self.id);
            copy.url = self.url.?.clone();
            return .{ .collection = copy };
        }
        if (self.kind == .search_params) {
            const copy = create(.search_params, 0, self.id);
            copy.search_params = self.search_params.?.clone();
            return .{ .collection = copy };
        }
        if (self.kind == .text_codec) {
            const copy = create(.text_codec, 0, self.id);
            copy.text_codec = self.text_codec.?.clone();
            return .{ .collection = copy };
        }
        if (NodeDispatch.readHttp(self)) |copy| return copy;
        if (self.kind == .bytes) {
            const copy = create(.bytes, 0, self.id);
            copy.bytes = self.bytes.?.cloneCopy();
            return .{ .collection = copy };
        }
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
            .bytes => {
                if (self.bytes) |bv| bv.deinit();
            },
            .url => {
                if (self.url) |u| u.deinit();
            },
            .search_params => {
                if (self.search_params) |sp| sp.deinit();
            },
            .text_codec => {
                if (self.text_codec) |tc| tc.deinit();
            },
            .crypto_hash => {
                if (self.crypto_hash) |h| h.deinit();
            },
            .headers, .http_request, .http_response, .http_server, .http_incoming, .http_server_res, .http_client_req => NodeDispatch.dropHttp(self),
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
        if (self.kind == .bytes) return BufferBuiltin.getProperty(self.bytes.?, name);
        if (self.kind == .url) return UrlBuiltin.getProperty(self.url.?, name);
        if (self.kind == .search_params) return UrlParamsBuiltin.getProperty(self.search_params.?, name);
        if (self.kind == .text_codec) return TextCodecBuiltin.getProperty(self.text_codec.?, name);
        if (self.kind == .crypto_hash) return NodeCrypto.getProperty(self.crypto_hash.?, name);
        if (NodeDispatch.getHttpProperty(self, name)) |res| return res;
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
            .date, .regexp, .bytes, .url, .search_params, .text_codec, .crypto_hash, .headers, .http_server_res => {},
            .http_request, .http_response, .http_server, .http_incoming, .http_client_req => if (NodeDispatch.reachesHttp(self, target)) return true,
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
        if (base == .collection and base.collection.kind == .bytes) {
            defer value.drop();
            var buf: [64]u8 = undefined;
            if (Objects.arrayIndex(property(key, &buf))) |idx| {
                const s = base.collection.bytes.?.slice();
                if (idx < s.len) s[idx] = BufferBuiltin.toByte(value);
            }
            return;
        }
        if (base == .collection and base.collection.kind == .url) {
            defer value.drop();
            var buf: [64]u8 = undefined;
            UrlBuiltin.setProperty(base.collection.url.?, property(key, &buf), value);
            return;
        }
        if (base == .collection and base.collection.kind == .http_server_res) {
            defer value.drop();
            var buf: [64]u8 = undefined;
            NodeHttpServer.resSetProperty(base.collection.http_server_res.?, property(key, &buf), value);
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
