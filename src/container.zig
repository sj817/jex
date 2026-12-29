// Compact heap containers (~88-96B vs ~750B prior), capacity-doubling dense items,
// lazy O(1) PropIndex for large objects, and 8-byte Payload union across all container kinds.
const Collection = struct {
    const Kind = enum { array, object, map, set, weak_map, weak_set, bigint, symbol, iterator, date, regexp, promise, async_frame, bytes, url, search_params, text_codec, crypto_hash, headers, http_request, http_response, http_server, http_incoming, http_server_res, http_client_req, event_emitter, web_event, event_target, abort_signal, abort_controller, array_buffer, typed_array, data_view, blob, string_decoder, child_process, child_stream, node_stream, net_server, net_socket, net_blocklist, net_sockaddr, dgram_socket, readline, web_stream, form_data, crypto_cipher, console_obj, crypto_key, crypto_sign, crypto_ecdh, crypto_dh, x509_cert, diag_channel, async_local, web_socket, message_channel, message_port, broadcast_channel, tls_socket, test_ctx, test_mock, fs_dir, fs_handle, mime_type, mime_params, proxy };
    const Payload = union {
        none: void,
        prop_index: ?*PropIndex,
        array_extra: ?*ArrayExtras,
        time_ms: f64,
        table: ?*MapTable,
        weak_table: ?*WeakTable,
        bigint: ?*BigIntObj,
        symbol: ?*SymbolObj,
        iter: ?*IterState,
        regex: ?*RegexObject,
        promise: ?*PromiseState,
        async_frame: ?*AsyncFrame,
        bytes: ?*ByteView,
        url: ?*UrlObject,
        search_params: ?*SearchParams,
        text_codec: ?*TextCodec,
        crypto_hash: ?*CryptoHasher,
        headers: ?*HeadersObject,
        http_request: ?*RequestObject,
        http_response: ?*ResponseObject,
        http_server: ?*HttpServer,
        http_incoming: ?*HttpIncoming,
        http_server_res: ?*HttpServerRes,
        http_client_req: ?*HttpClientReq,
        event_emitter: ?*EventEmitterObj,
        web_event: ?*EventObj,
        event_target: ?*EventTargetObj,
        abort_signal: ?*AbortSignalObj,
        abort_controller: ?*AbortControllerObj,
        array_buffer: ?*ArrayBufferObj,
        typed_array: ?*TypedArrayObj,
        data_view: ?*DataViewObj,
        blob: ?*BlobObj,
        string_decoder: ?*StringDecoderObj,
        child_process: ?*ChildProcessObj,
        child_stream: ?*ChildStreamObj,
        node_stream: ?*NodeStreamObj,
        net_server: ?*NetServerObj,
        net_socket: ?*NetSocketObj,
        net_blocklist: ?*NetBlockListObj,
        net_sockaddr: ?*NetSocketAddrObj,
        dgram_socket: ?*DgramSocketObj,
        readline: ?*ReadlineObj,
        web_stream: ?*WebStreamObj,
        form_data: ?*FormDataObj,
        crypto_cipher: ?*CryptoCipherObj,
        console_obj: ?*ConsoleObj,
        crypto_key: ?*CryptoKeyObj,
        crypto_sign: ?*CryptoSignObj,
        crypto_ecdh: ?*CryptoEcdhObj,
        crypto_dh: ?*CryptoDhObj,
        x509_cert: ?*X509CertObj,
        diag_channel: ?*DiagChannelObj,
        async_local: ?*AsyncLocalObj,
        web_socket: ?*WebSocketObj,
        message_channel: ?*MessageChannelObj,
        message_port: ?*MessagePortObj,
        broadcast_channel: ?*BroadcastChannelObj,
        tls_socket: ?*TlsSocketObj,
        test_ctx: ?*TestCtxObj,
        test_mock: ?*TestMockObj,
        fs_dir: ?*FsDirObj,
        fs_handle: ?*FsFileHandleObj,
        mime_type: ?*MimeTypeObj,
        mime_params: ?*MimeParamsObj,
        proxy: ?*ProxyObj,
    };

    kind: Kind,
    is_class: bool = false,
    is_error: bool = false,
    is_dom_exception: bool = false,
    is_frozen: bool = false,
    is_sealed: bool = false,
    is_extensible: bool = true,
    has_weak: bool = false,
    has_accessor: bool = false,
    has_proto: bool = false,
    cap: u32 = 0,
    items: []V,
    id: u64,
    refs: if (use_arc) usize else void = if (use_arc) 1 else {},
    visited: u64 = 0,
    class_id: ?usize = null,
    props: ?*Collection = null,
    owner_slots: u64 = 0,
    data: Payload = .{ .none = {} },

    comptime {
        if (@sizeOf(Collection) > 104) @compileError("Collection struct exceeded compact 104-byte budget");
    }

    var next_id: u64 = 0;
    var epoch: u64 = 0;
    var created: usize = 0;
    var destroyed: usize = 0;
    var peak: usize = 0;

    fn create(kind: Kind, len: usize, id: u64) *Collection {
        const self = allocator.create(Collection) catch @panic("out of memory");
        const items: []V = if ((kind == .array or kind == .object) and len > 0)
            allocator.alloc(V, len) catch @panic("out of memory")
        else
            &.{};
        const init_data: Payload = switch (kind) {
            .object => .{ .prop_index = null },
            .array => .{ .array_extra = null },
            .date => .{ .time_ms = std.math.nan(f64) },
            else => .{ .none = {} },
        };
        self.* = .{ .kind = kind, .id = id, .items = items, .cap = @intCast(items.len), .data = init_data };
        if (report_memory) {
            created += 1;
            peak = @max(peak, created - destroyed);
        }
        return self;
    }
    fn noteSpecialKey(self: *Collection, key: []const u8) void {
        if (key.len == 0 or key[0] != 0) return;
        if (key.len >= 3 and (key[1] == 'g' or key[1] == 's') and key[2] == ':') self.has_accessor = true;
        if (std.mem.eql(u8, key, "\x00proto")) self.has_proto = true;
    }
    fn freeItems(self: *Collection) void {
        if (self.cap > 0) {
            allocator.free(self.items.ptr[0..self.cap]);
        } else if (self.items.len > 0) {
            allocator.free(self.items);
        }
        self.items = &.{};
        self.cap = 0;
    }
    fn invalidateIndex(self: *Collection) void {
        if (self.kind == .object) if (self.data.prop_index) |pi| {
            pi.deinit();
            self.data.prop_index = null;
        };
    }
    fn allocItems(self: *Collection, len: usize) void {
        self.freeItems();
        self.invalidateIndex();
        if (len > 0) {
            self.items = allocator.alloc(V, len) catch @panic("out of memory");
            self.cap = @intCast(len);
        }
    }
    fn adoptItems(self: *Collection, slice: []V) void {
        self.freeItems();
        self.invalidateIndex();
        self.items = slice;
        self.cap = @intCast(slice.len);
    }
    fn reserveItems(self: *Collection, need: usize) void {
        const cur_cap: usize = if (self.cap > 0) self.cap else self.items.len;
        if (need <= cur_cap) return;
        var next_cap: usize = if (cur_cap == 0) (if (self.kind == .object) @as(usize, 8) else @as(usize, 4)) else cur_cap * 2;
        while (next_cap < need) next_cap *= 2;
        const cur_slice: []V = if (cur_cap > 0) self.items.ptr[0..cur_cap] else &.{};
        const buf = if (cur_slice.len > 0)
            allocator.realloc(cur_slice, next_cap) catch @panic("out of memory")
        else
            allocator.alloc(V, next_cap) catch @panic("out of memory");
        self.items = buf[0..self.items.len];
        self.cap = @intCast(next_cap);
    }
    fn resizeItems(self: *Collection, new_len: usize) void {
        if (new_len > self.items.len) self.reserveItems(new_len);
        self.items = self.items.ptr[0..new_len];
    }
    fn pushItem(self: *Collection, value: V) void {
        const len = self.items.len;
        self.resizeItems(len + 1);
        self.items[len] = value;
    }
    fn appendPair(self: *Collection, key: V, value: V) void {
        const len = self.items.len;
        self.resizeItems(len + 2);
        self.items[len] = key;
        self.items[len + 1] = value;
        if (self.kind == .object and key == .str) {
            self.noteSpecialKey(key.str.bytes);
            if (self.data.prop_index) |pi| {
                pi.put(self.items, key.str.bytes, @intCast(len >> 1));
            } else if (self.items.len >= PropIndex.threshold_items) {
                self.data.prop_index = PropIndex.createFor(self.items);
            }
        }
    }
    fn removePairAt(self: *Collection, idx: usize) void {
        self.items[idx].drop();
        self.items[idx + 1].drop();
        const tail = self.items.len - (idx + 2);
        if (tail > 0) std.mem.copyForwards(V, self.items[idx .. idx + tail], self.items[idx + 2 ..]);
        self.items = self.items.ptr[0 .. self.items.len - 2];
        self.invalidateIndex();
    }
    fn arrayExtras(self: *const Collection) ?*ArrayExtras {
        return if (self.kind == .array) self.data.array_extra else null;
    }
    fn ensureArrayExtras(self: *Collection) *ArrayExtras {
        if (self.data.array_extra) |ex| return ex;
        const ex = allocator.create(ArrayExtras) catch @panic("out of memory");
        ex.* = .{};
        self.data.array_extra = ex;
        return ex;
    }
    fn make(array: bool, items: []const V) V {
        next_id += 1;
        const self = create(if (array) .array else .object, items.len, next_id);
        if (items.len > 0) @memcpy(self.items, items);
        if (!array and items.len > 0) {
            var i: usize = 0;
            while (i < items.len) : (i += 2) {
                if (items[i] == .str) self.noteSpecialKey(items[i].str.bytes);
            }
            if (items.len >= PropIndex.threshold_items) self.data.prop_index = PropIndex.createFor(self.items);
        }
        return .{ .collection = self };
    }
    fn makeTable(kind: Kind) V {
        next_id += 1;
        const self = create(kind, 0, next_id);
        const table = allocator.create(MapTable) catch @panic("out of memory");
        table.* = .{};
        self.data = .{ .table = table };
        return .{ .collection = self };
    }
    fn makeIterator(target: *Collection, mode: IterMode) V {
        next_id += 1;
        const self = create(.iterator, 0, next_id);
        const owned = target.read().collection;
        if (owned.kind == .map or owned.kind == .set) owned.data.table.?.iterators += 1;
        const state = allocator.create(IterState) catch @panic("out of memory");
        state.* = .{ .target = owned, .mode = mode };
        self.data = .{ .iter = state };
        return .{ .collection = self };
    }
    fn makeDate(ms: f64) V {
        next_id += 1;
        const self = create(.date, 0, next_id);
        self.data = .{ .time_ms = ms };
        return .{ .collection = self };
    }
    fn makeRegex(re: *RegexObject) V {
        return makePtr(.regexp, "regex", re);
    }
    fn makeRegexIterator(re: *RegexObject, input_v: V, start_pos: usize) V {
        next_id += 1;
        const self = create(.iterator, 0, next_id);
        const state = allocator.create(IterState) catch @panic("out of memory");
        state.* = .{ .regex = re, .input_v = input_v.read(), .input_u16 = Builtins.units(input_v.str.bytes), .cursor = start_pos };
        self.data = .{ .iter = state };
        return .{ .collection = self };
    }
    fn makePromise() V {
        next_id += 1;
        const self = create(.promise, 0, next_id);
        const state = allocator.create(PromiseState) catch @panic("out of memory");
        state.* = .{};
        self.data = .{ .promise = state };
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
        af.* = .{ .slots = slots, .env = env, .receiver = frame.receiver.read(), .out = if (out) |o| o.read().collection else null, .step_fn = step_fn };
        self.data = .{ .async_frame = af };
        return .{ .collection = self };
    }
    fn makePtr(comptime kind: Kind, comptime field: []const u8, ptr: anytype) V {
        next_id += 1;
        const self = create(kind, 0, next_id);
        self.data = @unionInit(Payload, field, ptr);
        return .{ .collection = self };
    }
    fn makeBytes(view: *ByteView) V {
        return makePtr(.bytes, "bytes", view);
    }
    fn makeUrl(u: *UrlObject) V {
        return makePtr(.url, "url", u);
    }
    fn makeSearchParams(sp: *SearchParams) V {
        return makePtr(.search_params, "search_params", sp);
    }
    fn makeTextCodec(tc: *TextCodec) V {
        return makePtr(.text_codec, "text_codec", tc);
    }
    fn makeCryptoHash(h: *CryptoHasher) V {
        return makePtr(.crypto_hash, "crypto_hash", h);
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
        return CollectionOps.makeForOf(src);
    }
    fn cloneCoreNoArc(self: *Collection) ?V {
        return switch (self.kind) {
            .iterator => fail("iterator variable requires ARC"),
            .promise, .async_frame => fail("Promise and async require ARC"),
            .crypto_hash => fail("stateful crypto Hash/Hmac requires ARC"),
            .proxy => fail("Proxy requires ARC"),
            .url => if (comptime feat.url) makePtrId(.url, "url", self.data.url.?.clone(), self.id) else unreachable,
            .search_params => if (comptime feat.url) makePtrId(.search_params, "search_params", self.data.search_params.?.clone(), self.id) else unreachable,
            .text_codec => if (comptime feat.binary) makePtrId(.text_codec, "text_codec", self.data.text_codec.?.clone(), self.id) else unreachable,
            .bytes => if (comptime feat.binary) makePtrId(.bytes, "bytes", self.data.bytes.?.cloneCopy(), self.id) else unreachable,
            .date => blk: {
                const c = create(.date, 0, self.id);
                c.data = .{ .time_ms = self.data.time_ms };
                break :blk .{ .collection = c };
            },
            .regexp => if (comptime feat.regex) makePtrId(.regexp, "regex", self.data.regex.?.clone(), self.id) else unreachable,
            .map, .set => blk: {
                const c = create(self.kind, 0, self.id);
                c.data = .{ .table = self.data.table.?.clone() };
                break :blk .{ .collection = c };
            },
            .bigint => if (comptime feat.bigint) makePtrId(.bigint, "bigint", self.data.bigint.?.clone(), self.id) else unreachable,
            .symbol => if (comptime feat.symbol) makePtrId(.symbol, "symbol", self.data.symbol.?.clone(), self.id) else unreachable,
            else => null,
        };
    }
    fn makePtrId(comptime kind: Kind, comptime field: []const u8, ptr: anytype, id: u64) V {
        const self = create(kind, 0, id);
        self.data = @unionInit(Payload, field, ptr);
        return .{ .collection = self };
    }
    fn read(self: *Collection) V {
        if (use_arc) {
            self.refs += 1;
            return .{ .collection = self };
        }
        if (cloneCoreNoArc(self)) |copy| return copy;
        if (NodeDispatch.readExtended(self)) |copy| return copy;
        const copy = create(self.kind, self.items.len, self.id);
        copy.class_id = self.class_id;
        copy.is_class = self.is_class;
        copy.is_error = self.is_error;
        copy.is_dom_exception = self.is_dom_exception;
        copy.is_frozen = self.is_frozen;
        copy.is_sealed = self.is_sealed;
        copy.is_extensible = self.is_extensible;
        copy.has_accessor = self.has_accessor;
        copy.has_proto = self.has_proto;
        if (self.kind == .array) if (self.data.array_extra) |ex| {
            copy.data.array_extra = ex.clone();
        };
        if (self.props) |p| copy.props = p.read().collection;
        copy.owner_slots = self.owner_slots;
        for (self.items, 0..) |v, i| copy.items[i] = v.read();
        if (self.kind == .object and copy.items.len >= PropIndex.threshold_items) copy.data.prop_index = PropIndex.createFor(copy.items);
        return .{ .collection = copy };
    }
    fn drop(self: *Collection) void {
        if (use_arc) {
            self.refs -= 1;
            if (self.refs != 0) return;
        }
        @call(.never_inline, dropZero, .{self});
    }
    fn dropZero(self: *Collection) void {
        if (self.has_weak) {
            if (comptime feat.weak) WeakRuntime.onObjectFreed(self.id);
            if (comptime feat.obj_extra) Es2025Extra.onProtoFreed(self.id);
        }
        if (self.props) |p| p.drop();
        switch (self.kind) {
            .array => {
                if (self.data.array_extra) |ex| ex.deinit();
                for (self.items) |v| v.drop();
                self.freeItems();
            },
            .object => {
                if (self.data.prop_index) |pi| pi.deinit();
                for (self.items) |v| v.drop();
                self.freeItems();
            },
            .map, .set => if (self.data.table) |table| table.deinit(),
            .weak_map, .weak_set => if (comptime feat.weak) if (self.data.weak_table) |wt| wt.deinit(),
            .bigint => if (comptime feat.bigint) if (self.data.bigint) |bi| bi.deinit(),
            .symbol => if (comptime feat.symbol) if (self.data.symbol) |sy| sy.deinit(),
            .iterator => if (self.data.iter) |state| state.deinit(),
            .date => {},
            .regexp => if (comptime feat.regex) if (self.data.regex) |re| re.deinit(),
            .promise => if (comptime feat.async_rt) if (self.data.promise) |ps| ps.deinit(),
            .async_frame => if (comptime feat.async_rt) if (self.data.async_frame) |af| af.deinit(),
            .bytes => if (comptime feat.binary) if (self.data.bytes) |bv| bv.deinit(),
            .url => if (comptime feat.url) if (self.data.url) |u| u.deinit(),
            .search_params => if (comptime feat.url) if (self.data.search_params) |sp| sp.deinit(),
            .text_codec => if (comptime feat.binary) if (self.data.text_codec) |tc| tc.deinit(),
            .crypto_hash => if (comptime feat.crypto) if (self.data.crypto_hash) |h| h.deinit(),
            .proxy => if (comptime feat.proxy) if (self.data.proxy) |p| p.deinit(),
            .headers, .http_request, .http_response, .http_server, .http_incoming, .http_server_res, .http_client_req, .event_emitter, .web_event, .event_target, .abort_signal, .abort_controller, .array_buffer, .typed_array, .data_view, .blob, .string_decoder, .child_process, .child_stream, .node_stream, .net_server, .net_socket, .net_blocklist, .net_sockaddr, .dgram_socket, .readline, .web_stream, .form_data, .crypto_cipher, .console_obj, .crypto_key, .crypto_sign, .crypto_ecdh, .crypto_dh, .x509_cert, .diag_channel, .async_local, .web_socket, .message_channel, .message_port, .broadcast_channel, .tls_socket, .test_ctx, .test_mock, .fs_dir, .fs_handle, .mime_type, .mime_params => NodeDispatch.dropExtended(self),
        }
        allocator.destroy(self);
        if (report_memory) destroyed += 1;
    }
    fn lookup(self: *Collection, key: []const u8) ?*V {
        if (self.kind == .object) {
            if (self.data.prop_index) |pi| return pi.lookup(self.items, key);
            var i: usize = 0;
            while (i < self.items.len) : (i += 2) {
                if (self.items[i] == .str) {
                    const kb = self.items[i].str.bytes;
                    if (kb.len == key.len and (kb.ptr == key.ptr or std.mem.eql(u8, kb, key))) return &self.items[i + 1];
                }
            }
            return null;
        }
        if (self.kind == .array) {
            if (key.len == 0 or (key.len > 1 and key[0] == '0')) return null;
            for (key) |c| if (c < '0' or c > '9') return null;
            const i = std.fmt.parseInt(usize, key, 10) catch return null;
            return if (i < self.items.len) &self.items[i] else null;
        }
        return null;
    }
    fn lookupSymbol(self: *Collection, sym_id: u64) ?*V {
        if (comptime !feat.symbol) return null;
        if (self.kind != .object) return null;
        var i: usize = 0;
        while (i < self.items.len) : (i += 2) {
            if (self.items[i] == .collection and self.items[i].collection.kind == .symbol and self.items[i].collection.data.symbol.?.id == sym_id) return &self.items[i + 1];
        }
        return null;
    }
    fn property(key: V, buf: *[64]u8) []const u8 {
        if (key == .str) return key.str.bytes;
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
    fn setBorrowed(base: V, key: V, value: V) void {
        if (!use_arc) @compileError("property writes require ARC");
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
