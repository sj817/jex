// Heap containers, live iterators and spread builders shared across runtime modules.
// Arrays store dense values. Objects store alternating literal keys and values.
// Maps and Sets store insertion-ordered tables with O(1) SameValueZero lookup.
// A no-ARC copy retains the source identity for strict equality. The frontend
// rejects shared writes in that mode, so copies can never diverge.
const Collection = struct {
    const Kind = enum { array, object, map, set, weak_map, weak_set, bigint, symbol, iterator, date, regexp, promise, async_frame, bytes, url, search_params, text_codec, crypto_hash, headers, http_request, http_response, http_server, http_incoming, http_server_res, http_client_req, event_emitter, web_event, event_target, abort_signal, abort_controller, array_buffer, typed_array, data_view, blob, string_decoder, child_process, child_stream, node_stream, net_server, net_socket, net_blocklist, net_sockaddr, dgram_socket, readline, web_stream, form_data, crypto_cipher, console_obj, crypto_key, crypto_sign, crypto_ecdh, crypto_dh, x509_cert, diag_channel, async_local, web_socket, message_channel, message_port, broadcast_channel, tls_socket, test_ctx, test_mock, fs_dir, fs_handle, mime_type, mime_params, proxy };

    kind: Kind,
    items: []V,
    id: u64,
    refs: if (use_arc) usize else void = if (use_arc) 1 else {},
    visited: u64 = 0,
    class_id: ?usize = null,
    is_class: bool = false,
    is_error: bool = false,
    is_dom_exception: bool = false,
    is_frozen: bool = false,
    is_sealed: bool = false,
    is_extensible: bool = true,
    has_weak: bool = false,
    table: ?*MapTable = null,
    weak_table: ?*WeakTable = null,
    bigint: ?*BigIntObj = null,
    symbol: ?*SymbolObj = null,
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
    event_emitter: ?*EventEmitterObj = null,
    web_event: ?*EventObj = null,
    event_target: ?*EventTargetObj = null,
    abort_signal: ?*AbortSignalObj = null,
    abort_controller: ?*AbortControllerObj = null,
    array_buffer: ?*ArrayBufferObj = null,
    typed_array: ?*TypedArrayObj = null,
    data_view: ?*DataViewObj = null,
    blob: ?*BlobObj = null,
    string_decoder: ?*StringDecoderObj = null,
    child_process: ?*ChildProcessObj = null,
    child_stream: ?*ChildStreamObj = null,
    node_stream: ?*NodeStreamObj = null,
    net_server: ?*NetServerObj = null,
    net_socket: ?*NetSocketObj = null,
    net_blocklist: ?*NetBlockListObj = null,
    net_sockaddr: ?*NetSocketAddrObj = null,
    dgram_socket: ?*DgramSocketObj = null,
    readline: ?*ReadlineObj = null,
    web_stream: ?*WebStreamObj = null,
    form_data: ?*FormDataObj = null,
    crypto_cipher: ?*CryptoCipherObj = null,
    console_obj: ?*ConsoleObj = null,
    crypto_key: ?*CryptoKeyObj = null,
    crypto_sign: ?*CryptoSignObj = null,
    crypto_ecdh: ?*CryptoEcdhObj = null,
    crypto_dh: ?*CryptoDhObj = null,
    x509_cert: ?*X509CertObj = null,
    diag_channel: ?*DiagChannelObj = null,
    async_local: ?*AsyncLocalObj = null,
    web_socket: ?*WebSocketObj = null,
    message_channel: ?*MessageChannelObj = null,
    message_port: ?*MessagePortObj = null,
    broadcast_channel: ?*BroadcastChannelObj = null,
    tls_socket: ?*TlsSocketObj = null,
    test_ctx: ?*TestCtxObj = null,
    test_mock: ?*TestMockObj = null,
    fs_dir: ?*FsDirObj = null,
    fs_handle: ?*FsFileHandleObj = null,
    mime_type: ?*MimeTypeObj = null,
    mime_params: ?*MimeParamsObj = null,
    proxy: ?*ProxyObj = null,
    match_index: ?usize = null,
    match_input: ?V = null,
    match_groups: ?V = null,
    template_raw: ?V = null,
    props: ?*Collection = null,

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
    fn makeAsyncFrame(slot_count: usize, frame: Frame, out: ?*Collection, step_fn: *const fn (*Collection) void) V {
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
            .out = if (out) |o| o.read().collection else null,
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
    fn makeEventEmitter(e: *EventEmitterObj) V {
        return makePtr(.event_emitter, "event_emitter", e);
    }
    fn makeWebEvent(ev: *EventObj) V {
        return makePtr(.web_event, "web_event", ev);
    }
    fn makeEventTarget(t: *EventTargetObj) V {
        return makePtr(.event_target, "event_target", t);
    }
    fn makeAbortSignal(s: *AbortSignalObj) V {
        return makePtr(.abort_signal, "abort_signal", s);
    }
    fn makeAbortController(c: *AbortControllerObj) V {
        return makePtr(.abort_controller, "abort_controller", c);
    }
    fn makeArrayBuffer(ab: *ArrayBufferObj) V {
        return makePtr(.array_buffer, "array_buffer", ab);
    }
    fn makeTypedArray(ta: *TypedArrayObj) V {
        return makePtr(.typed_array, "typed_array", ta);
    }
    fn makeDataView(dv: *DataViewObj) V {
        return makePtr(.data_view, "data_view", dv);
    }
    fn makeBlob(b: *BlobObj) V {
        return makePtr(.blob, "blob", b);
    }
    fn makeStringDecoder(sd: *StringDecoderObj) V {
        return makePtr(.string_decoder, "string_decoder", sd);
    }
    fn makeChildProcess(cp: *ChildProcessObj) V {
        return makePtr(.child_process, "child_process", cp);
    }
    fn makeChildStream(cs: *ChildStreamObj) V {
        return makePtr(.child_stream, "child_stream", cs);
    }
    fn makeNodeStream(ns: *NodeStreamObj) V {
        return makePtr(.node_stream, "node_stream", ns);
    }
    fn makeNetServer(ns: *NetServerObj) V {
        return makePtr(.net_server, "net_server", ns);
    }
    fn makeNetSocket(ns: *NetSocketObj) V {
        return makePtr(.net_socket, "net_socket", ns);
    }
    fn makeDgramSocket(ds: *DgramSocketObj) V {
        return makePtr(.dgram_socket, "dgram_socket", ds);
    }
    fn makeReadline(rl: *ReadlineObj) V {
        return makePtr(.readline, "readline", rl);
    }
    fn makeWebStream(ws: *WebStreamObj) V {
        return makePtr(.web_stream, "web_stream", ws);
    }
    fn makeFormData(fd: *FormDataObj) V {
        return makePtr(.form_data, "form_data", fd);
    }
    fn makeCryptoCipher(c: *CryptoCipherObj) V {
        return makePtr(.crypto_cipher, "crypto_cipher", c);
    }
    fn makeConsoleObj(c: *ConsoleObj) V {
        return makePtr(.console_obj, "console_obj", c);
    }
    fn makeCryptoKey(k: *CryptoKeyObj) V {
        return makePtr(.crypto_key, "crypto_key", k);
    }
    fn makeCryptoSign(s: *CryptoSignObj) V {
        return makePtr(.crypto_sign, "crypto_sign", s);
    }
    fn makeDiagChannel(ch: *DiagChannelObj) V {
        return makePtr(.diag_channel, "diag_channel", ch);
    }
    fn makeAsyncLocal(a: *AsyncLocalObj) V {
        return makePtr(.async_local, "async_local", a);
    }
    fn makeWebSocket(ws: *WebSocketObj) V {
        return makePtr(.web_socket, "web_socket", ws);
    }
    fn makeMessageChannel(mc: *MessageChannelObj) V {
        return makePtr(.message_channel, "message_channel", mc);
    }
    fn makeMessagePort(mp: *MessagePortObj) V {
        return makePtr(.message_port, "message_port", mp);
    }
    fn makeTlsSocket(ts: *TlsSocketObj) V {
        return makePtr(.tls_socket, "tls_socket", ts);
    }
    fn makeTestCtx(tc: *TestCtxObj) V {
        return makePtr(.test_ctx, "test_ctx", tc);
    }
    fn makeProxy(p: *ProxyObj) V {
        return makePtr(.proxy, "proxy", p);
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
            .async_frame => {
                if (comptime feat.async_rt) if (c.async_frame.?.gen_mode == .sync_gen) return src;
                src.drop();
                fail("expected iterable value");
            },
            .array, .set, .bytes, .typed_array => {
                defer src.drop();
                return makeIterator(c, .values);
            },
            .map, .search_params => {
                defer src.drop();
                return makeIterator(c, .entries);
            },
            .headers => {
                defer src.drop();
                if (comptime !feat.http_web) unreachable;
                const arr = c.headers.?.makePairsArray(.entries);
                defer arr.drop();
                return makeIterator(arr.collection, .values);
            },
            .form_data => {
                defer src.drop();
                if (comptime !feat.http_web) unreachable;
                const arr = c.form_data.?.makePairsArray(.entries);
                defer arr.drop();
                return makeIterator(arr.collection, .values);
            },
            .mime_params => {
                defer src.drop();
                if (comptime !feat.util_web) unreachable;
                return MimeParamsObj.method("entries", src, &.{});
            },
            .object => {
                if (comptime feat.symbol) if (c.lookupSymbol(SymbolRuntime.ITERATOR_ID)) |slot| if (slot.* == .callable) {
                    const iter_obj = slot.callable.callWithReceiver(src, &.{});
                    src.drop();
                    if (pending != null) {
                        iter_obj.drop();
                        return .undef;
                    }
                    return iter_obj;
                };
                src.drop();
                fail("expected iterable value");
            },
            .proxy => if (comptime feat.proxy) return ProxyHooks.makeForOfProxy(src) else {
                src.drop();
                fail("expected iterable value");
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
        if (self.kind == .proxy) fail("Proxy requires ARC");
        if (self.kind == .url) {
            if (comptime !feat.url) unreachable;
            const copy = create(.url, 0, self.id);
            copy.url = self.url.?.clone();
            return .{ .collection = copy };
        }
        if (self.kind == .search_params) {
            if (comptime !feat.url) unreachable;
            const copy = create(.search_params, 0, self.id);
            copy.search_params = self.search_params.?.clone();
            return .{ .collection = copy };
        }
        if (self.kind == .text_codec) {
            if (comptime !feat.binary) unreachable;
            const copy = create(.text_codec, 0, self.id);
            copy.text_codec = self.text_codec.?.clone();
            return .{ .collection = copy };
        }
        if (NodeDispatch.readExtended(self)) |copy| return copy;
        if (self.kind == .bytes) {
            if (comptime !feat.binary) unreachable;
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
            if (comptime !feat.regex) unreachable;
            const copy = create(.regexp, 0, self.id);
            copy.regex = self.regex.?.clone();
            return .{ .collection = copy };
        }
        if (self.kind == .map or self.kind == .set) {
            const copy = create(self.kind, 0, self.id);
            copy.table = self.table.?.clone();
            return .{ .collection = copy };
        }
        if (self.kind == .bigint) {
            if (comptime !feat.bigint) unreachable;
            const copy = create(.bigint, 0, self.id);
            copy.bigint = self.bigint.?.clone();
            return .{ .collection = copy };
        }
        if (self.kind == .symbol) {
            if (comptime !feat.symbol) unreachable;
            const copy = create(.symbol, 0, self.id);
            copy.symbol = self.symbol.?.clone();
            return .{ .collection = copy };
        }
        const copy = create(self.kind, self.items.len, self.id);
        copy.class_id = self.class_id;
        copy.is_class = self.is_class;
        copy.is_error = self.is_error;
        copy.is_dom_exception = self.is_dom_exception;
        copy.is_frozen = self.is_frozen;
        copy.is_sealed = self.is_sealed;
        copy.is_extensible = self.is_extensible;
        copy.match_index = self.match_index;
        if (self.match_input) |inp| copy.match_input = inp.read();
        if (self.match_groups) |grp| copy.match_groups = grp.read();
        if (self.template_raw) |raw| copy.template_raw = raw.read();
        if (self.props) |p| copy.props = p.read().collection;
        for (self.items, 0..) |v, i| copy.items[i] = v.read();
        return .{ .collection = copy };
    }
    fn drop(self: *Collection) void {
        if (use_arc) {
            self.refs -= 1;
            if (self.refs != 0) return;
        }
        if (comptime feat.weak) if (self.has_weak) WeakRuntime.onObjectFreed(self.id);
        if (self.props) |p| p.drop();
        switch (self.kind) {
            .array, .object => {
                if (self.match_input) |inp| inp.drop();
                if (self.match_groups) |grp| grp.drop();
                if (self.template_raw) |raw| raw.drop();
                for (self.items) |v| v.drop();
                allocator.free(self.items);
            },
            .map, .set => {
                if (self.table) |table| table.deinit();
            },
            .weak_map, .weak_set => {
                if (comptime feat.weak) if (self.weak_table) |wt| wt.deinit();
            },
            .bigint => {
                if (comptime feat.bigint) if (self.bigint) |bi| bi.deinit();
            },
            .symbol => {
                if (comptime feat.symbol) if (self.symbol) |sy| sy.deinit();
            },
            .iterator => {
                if (self.iter) |state| state.deinit();
            },
            .date => {},
            .regexp => {
                if (comptime feat.regex) if (self.regex) |re| re.deinit();
            },
            .promise => {
                if (comptime feat.async_rt) if (self.promise) |ps| ps.deinit();
            },
            .async_frame => {
                if (comptime feat.async_rt) if (self.async_frame) |af| af.deinit();
            },
            .bytes => {
                if (comptime feat.binary) if (self.bytes) |bv| bv.deinit();
            },
            .url => {
                if (comptime feat.url) if (self.url) |u| u.deinit();
            },
            .search_params => {
                if (comptime feat.url) if (self.search_params) |sp| sp.deinit();
            },
            .text_codec => {
                if (comptime feat.binary) if (self.text_codec) |tc| tc.deinit();
            },
            .crypto_hash => {
                if (comptime feat.crypto) if (self.crypto_hash) |h| h.deinit();
            },
            .proxy => if (comptime feat.proxy) if (self.proxy) |p| p.deinit(),
            .headers, .http_request, .http_response, .http_server, .http_incoming, .http_server_res, .http_client_req, .event_emitter, .web_event, .event_target, .abort_signal, .abort_controller, .array_buffer, .typed_array, .data_view, .blob, .string_decoder, .child_process, .child_stream, .node_stream, .net_server, .net_socket, .net_blocklist, .net_sockaddr, .dgram_socket, .readline, .web_stream, .form_data, .crypto_cipher, .console_obj, .crypto_key, .crypto_sign, .crypto_ecdh, .crypto_dh, .x509_cert, .diag_channel, .async_local, .web_socket, .message_channel, .message_port, .broadcast_channel, .tls_socket, .test_ctx, .test_mock, .fs_dir, .fs_handle, .mime_type, .mime_params => NodeDispatch.dropExtended(self),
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
            if (self.items[i] == .str and std.mem.eql(u8, self.items[i].str.bytes, key)) return &self.items[i + 1];
        }
        return null;
    }
    fn lookupSymbol(self: *Collection, sym_id: u64) ?*V {
        if (comptime !feat.symbol) return null;
        if (self.kind != .object) return null;
        var i: usize = 0;
        while (i < self.items.len) : (i += 2) {
            if (self.items[i] == .collection and self.items[i].collection.kind == .symbol and self.items[i].collection.symbol.?.id == sym_id) return &self.items[i + 1];
        }
        return null;
    }
    fn property(key: V, buf: *[64]u8) []const u8 {
        if (key == .num and key.num == 0) return "0";
        return key.text(buf);
    }
    fn get(base: V, key: V) V {
        defer base.drop();
        return CollectionOps.getBorrowed(base, key);
    }
    fn getBorrowed(base: V, key: V) V {
        return CollectionOps.getBorrowed(base, key);
    }
    fn reaches(self: *Collection, target: *Collection) bool {
        return CollectionOps.reaches(self, target);
    }
    fn set(base: V, key: V, value: V) void {
        if (!use_arc) @compileError("property writes require ARC");
        defer base.drop();
        CollectionOps.define(base, key, value);
    }
    fn stepField(base: V, key: V, inc: bool, prefix: bool) V {
        return CollectionOps.stepField(base, key, inc, prefix);
    }
    fn define(base: V, key: V, value: V) void {
        CollectionOps.define(base, key, value);
    }
    fn assignProp(self: *Collection, key: V, value: V) void {
        CollectionOps.assignProp(self, key, value);
    }
};
