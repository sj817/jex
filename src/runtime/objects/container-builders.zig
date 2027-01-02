// Compact heap containers (<= 96B header with inline-tail slab pool), capacity-doubling
// dense items, lazy O(1) PropIndex for large objects, and 8-byte Payload union.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const report_memory = _zls.report_memory;
const feat = _zls.feat;
const AbortControllerObj = _zls.AbortControllerObj;
const AbortSignalObj = _zls.AbortSignalObj;
const ArrayBufferObj = _zls.ArrayBufferObj;
const AsyncFrame = _zls.AsyncFrame;
const AsyncLocalObj = _zls.AsyncLocalObj;
const BlobObj = _zls.BlobObj;
const Builtins = _zls.Builtins;
const ByteView = _zls.ByteView;
const ChildProcessObj = _zls.ChildProcessObj;
const ChildStreamObj = _zls.ChildStreamObj;
const Collection = _zls.Collection;
const CollectionOps = _zls.CollectionOps;
const ConsoleObj = _zls.ConsoleObj;
const CryptoCipherObj = _zls.CryptoCipherObj;
const CryptoHasher = _zls.CryptoHasher;
const CryptoKeyObj = _zls.CryptoKeyObj;
const CryptoSignObj = _zls.CryptoSignObj;
const DataViewObj = _zls.DataViewObj;
const DgramSocketObj = _zls.DgramSocketObj;
const DiagChannelObj = _zls.DiagChannelObj;
const EventEmitterObj = _zls.EventEmitterObj;
const EventObj = _zls.EventObj;
const EventTargetObj = _zls.EventTargetObj;
const FormDataObj = _zls.FormDataObj;
const Frame = _zls.Frame;
const HeadersObject = _zls.HeadersObject;
const HttpClientReq = _zls.HttpClientReq;
const HttpIncoming = _zls.HttpIncoming;
const HttpServer = _zls.HttpServer;
const HttpServerRes = _zls.HttpServerRes;
const IterMode = _zls.IterMode;
const IterState = _zls.IterState;
const MapTable = _zls.MapTable;
const MessageChannelObj = _zls.MessageChannelObj;
const MessagePortObj = _zls.MessagePortObj;
const NetServerObj = _zls.NetServerObj;
const NetSocketObj = _zls.NetSocketObj;
const NodeStreamObj = _zls.NodeStreamObj;
const PromiseState = _zls.PromiseState;
const PropIndex = _zls.PropIndex;
const ProtoSlackIC = _zls.ProtoSlackIC;
const ProxyObj = _zls.ProxyObj;
const ReadlineObj = _zls.ReadlineObj;
const RegexObject = _zls.RegexObject;
const RequestObject = _zls.RequestObject;
const ResponseObject = _zls.ResponseObject;
const SearchParams = _zls.SearchParams;
const ShapeTable = _zls.ShapeTable;
const StringDecoderObj = _zls.StringDecoderObj;
const TestCtxObj = _zls.TestCtxObj;
const TextCodec = _zls.TextCodec;
const TlsSocketObj = _zls.TlsSocketObj;
const TypedArrayObj = _zls.TypedArrayObj;
const UrlObject = _zls.UrlObject;
const V = _zls.V;
const WebSocketObj = _zls.WebSocketObj;
const WebStreamObj = _zls.WebStreamObj;
var allocator: std.mem.Allocator = undefined;
// @jex-zls:end
pub const CollectionBuilders = struct {
    const Kind = Collection.Kind;
    const create = Collection.create;
    const createWithCap = Collection.createWithCap;
    const Payload = Collection.Payload;
    fn ensurePairs(self: *Collection) void {
        if (!self.isDense()) return;
        const n = self.items.len;
        const buf = allocator.alloc(V, n * 2) catch @panic("out of memory");
        var kbuf: [ShapeTable.max_dense_props]V = undefined;
        if (ShapeTable.fillKeys(self.shape_id, kbuf[0..n]) != n) @panic("invalid dense shape");
        for (0..n) |i| {
            buf[i * 2] = kbuf[i].read();
            buf[i * 2 + 1] = self.items[i];
        }
        const old_shape = self.shape_id;
        self.freeItems();
        self.items = buf;
        self.cap = @intCast(n * 2);
        self.setDense(false);
        self.shape_id = 0;
        if (self.props) |pr| {
            self.props = null;
            const pitems = pr.items;
            if (pitems.len > 0) {
                const base_len = self.items.len;
                self.resizeItems(base_len + pitems.len);
                @memcpy(self.items[base_len .. base_len + pitems.len], pitems);
                pr.items = pr.items.ptr[0..0];
            }
            pr.drop();
        }
        ProtoSlackIC.materializeOnDeopt(self, old_shape);
    }

    fn allocItems(self: *Collection, len: usize) void {
        self.freeItems();
        self.invalidateIndex();
        self.setDense(false);
        self.shape_id = 0;
        if (len > 0) {
            self.items = allocator.alloc(V, len) catch @panic("out of memory");
            self.cap = @intCast(len);
        }
    }

    fn adoptItems(self: *Collection, slice: []V) void {
        self.freeItems();
        self.invalidateIndex();
        self.setDense(false);
        self.shape_id = 0;
        self.items = slice;
        self.cap = @intCast(slice.len);
    }

    fn reserveItems(self: *Collection, need: usize) void {
        const cur_cap: usize = if (self.cap > 0) self.cap else self.items.len;
        if (need <= cur_cap) return;
        var next_cap: usize = if (cur_cap == 0) cap_blk: {
            if (self.kind == .object) break :cap_blk @as(usize, 8);
            break :cap_blk @as(usize, 4);
        } else cur_cap * 2;
        while (next_cap < need) next_cap *= 2;
        if (self.inline_attached) {
            const buf = allocator.alloc(V, next_cap) catch @panic("out of memory");
            if (self.items.len > 0) @memcpy(buf[0..self.items.len], self.items);
            self.inline_attached = false;
            self.items = buf[0..self.items.len];
            self.cap = @intCast(next_cap);
            return;
        }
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
        self.markHasRef(value);
    }

    fn appendSymbolSide(self: *Collection, key: V, value: V) void {
        const side = self.props orelse blk: {
            Collection.next_id += 1;
            const pr = create(.object, 0, Collection.next_id);
            pr.setDense(false);
            pr.shape_id = 0;
            self.props = pr;
            break :blk pr;
        };
        side.appendPair(key, value);
    }

    fn appendPair(self: *Collection, key: V, value: V) void {
        if ((comptime feat.symbol) and self.kind == .object and key.isCol() and key.asCol().kind == .symbol) {
            const is_empty_dense = Collection.use_dense_vals and self.items.len == 0 and
                self.shape_id != 0 and !self.has_accessor and !self.has_proto;
            if (self.isDense() or is_empty_dense) {
                return appendSymbolSide(self, key, value);
            }
        }
        if (self.kind == .object and self.isDense()) {
            if (key.isStr() and self.items.len < ShapeTable.max_dense_props and
                !ShapeTable.isUnsafeSpecialKey(key.asStr().bytes))
            {
                const ns = ShapeTable.transition(self.shape_id, key.asStr().bytes);
                if (ns != ShapeTable.dict_shape) {
                    key.drop();
                    self.pushItem(value);
                    self.shape_id = ns;
                    return;
                }
            }
            self.ensurePairs();
        } else if (Collection.use_dense_vals and self.kind == .object and self.items.len == 0 and
            self.shape_id != 0 and !self.has_accessor and !self.has_proto)
        {
            if (key.isStr() and !ShapeTable.isUnsafeSpecialKey(key.asStr().bytes)) {
                const ns = ShapeTable.transition(self.shape_id, key.asStr().bytes);
                if (ns != ShapeTable.dict_shape) {
                    key.drop();
                    self.setDense(true);
                    self.pushItem(value);
                    self.shape_id = ns;
                    return;
                }
            }
        }
        const len = self.items.len;
        self.resizeItems(len + 2);
        self.items[len] = key;
        self.items[len + 1] = value;
        self.markHasRef(value);
        if (self.kind == .object) {
            if (key.isStr()) {
                const kb = key.asStr().bytes;
                const prev_shape = self.shape_id;
                self.noteSpecialKey(kb);
                if (self.shape_id != 0) {
                    self.shape_id = ShapeTable.transition(self.shape_id, kb);
                }
                if (prev_shape != 0 and self.shape_id == 0 and !std.mem.eql(u8, kb, "\x00proto")) {
                    ProtoSlackIC.materializeOnDeopt(self, prev_shape);
                }
                if (self.data.prop_index) |pi| {
                    pi.put(self.items, kb, @intCast(len >> 1));
                } else if (self.items.len >= PropIndex.threshold_items) {
                    self.data.prop_index = PropIndex.createFor(self.items);
                }
            } else {
                const prev_shape = self.shape_id;
                self.shape_id = 0;
                ProtoSlackIC.materializeOnDeopt(self, prev_shape);
            }
        }
    }

    fn removePairAt(self: *Collection, idx: usize) void {
        if (self.isDense()) self.ensurePairs();
        self.items[idx].drop();
        self.items[idx + 1].drop();
        const tail = self.items.len - (idx + 2);
        if (tail > 0) {
            std.mem.copyForwards(V, self.items[idx .. idx + tail], self.items[idx + 2 ..]);
        }
        self.items = self.items.ptr[0 .. self.items.len - 2];
        const prev_shape = self.shape_id;
        self.invalidateIndex();
        self.shape_id = 0;
        ProtoSlackIC.materializeOnDeopt(self, prev_shape);
    }

    fn make(array: bool, items: []const V) V {
        Collection.next_id += 1;
        const kind: Kind = if (array) .array else .object;
        const self = create(kind, items.len, Collection.next_id);
        if (items.len > 0) {
            @memcpy(self.items, items);
            self.markHasRefSlice(items);
        }
        if (!array) ShapeTable.initObject(self);
        return V.makeCol(self);
    }

    fn makeTable(kind: Kind) V {
        Collection.next_id += 1;
        const self = create(kind, 0, Collection.next_id);
        const table = allocator.create(MapTable) catch @panic("out of memory");
        table.* = .{};
        self.data = .{ .table = table };
        return V.makeCol(self);
    }

    fn makeIterator(target: *Collection, mode: IterMode) V {
        Collection.next_id += 1;
        const self = create(.iterator, 0, Collection.next_id);
        const owned = target.read().asCol();
        if (owned.kind == .map or owned.kind == .set) owned.data.table.?.iterators += 1;
        const state = allocator.create(IterState) catch @panic("out of memory");
        state.* = .{ .target = owned, .mode = mode };
        self.data = .{ .iter = state };
        return V.makeCol(self);
    }

    fn makeDate(ms: f64) V {
        Collection.next_id += 1;
        const self = create(.date, 0, Collection.next_id);
        self.data = .{ .time_ms = ms };
        return V.makeCol(self);
    }

    fn makeRegex(re: *RegexObject) V {
        return makePtr(.regexp, "regex", re);
    }

    fn makeRegexIterator(re: *RegexObject, input_v: V, start_pos: usize) V {
        Collection.next_id += 1;
        const self = create(.iterator, 0, Collection.next_id);
        const state = allocator.create(IterState) catch @panic("out of memory");
        state.* = .{
            .regex = re,
            .input_v = input_v.read(),
            .input_u16 = Builtins.units(input_v.asStr().bytes),
            .cursor = start_pos,
        };
        self.data = .{ .iter = state };
        return V.makeCol(self);
    }

    fn makePromise() V {
        Collection.next_id += 1;
        const self = create(.promise, 0, Collection.next_id);
        const state = allocator.create(PromiseState) catch @panic("out of memory");
        state.* = .{};
        self.data = .{ .promise = state };
        return V.makeCol(self);
    }

    pub fn initEmbeddedAsyncFrame(af: *AsyncFrame) V {
        Collection.next_id += 1;
        af.shell = .{
            .items = &.{},
            .id = Collection.next_id,
            .data = .{ .async_frame = af },
            .kind = .async_frame,
        };
        if (report_memory) {
            Collection.created += 1;
            Collection.peak = @max(Collection.peak, Collection.created - Collection.destroyed);
        }
        return V.makeCol(&af.shell);
    }

    fn makeAsyncFrame(
        slot_count: usize,
        frame: Frame,
        out: ?*Collection,
        step_fn: *const fn (*Collection) void,
    ) V {
        return initEmbeddedAsyncFrame(AsyncFrame.alloc(slot_count, frame, out, step_fn));
    }

    fn makePtr(comptime kind: Kind, comptime field: []const u8, ptr: anytype) V {
        Collection.next_id += 1;
        const self = create(kind, 0, Collection.next_id);
        self.data = @unionInit(Payload, field, ptr);
        return V.makeCol(self);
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
};
