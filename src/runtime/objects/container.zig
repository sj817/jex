// Compact heap containers (<= 96B header with inline-tail slab pool), capacity-doubling
// dense items, lazy O(1) PropIndex for large objects, and 8-byte Payload union.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const report_memory = _zls.report_memory;
const feat = _zls.feat;
const AbortControllerObj = _zls.AbortControllerObj;
const AbortSignalObj = _zls.AbortSignalObj;
const ArrayBufferObj = _zls.ArrayBufferObj;
const ArrayExtras = _zls.ArrayExtras;
const AsyncFrame = _zls.AsyncFrame;
const AsyncLocalObj = _zls.AsyncLocalObj;
const BlobObj = _zls.BlobObj;
const Builtins = _zls.Builtins;
const ByteView = _zls.ByteView;
const ChildProcessObj = _zls.ChildProcessObj;
const ChildStreamObj = _zls.ChildStreamObj;
const CollectionKind = _zls.CollectionKind;
const CollectionOps = _zls.CollectionOps;
const CollectionPayload = _zls.CollectionPayload;
const CollectionPool = _zls.CollectionPool;
const ConsoleObj = _zls.ConsoleObj;
const CryptoCipherObj = _zls.CryptoCipherObj;
const CryptoHasher = _zls.CryptoHasher;
const CryptoKeyObj = _zls.CryptoKeyObj;
const CryptoSignObj = _zls.CryptoSignObj;
const DataViewObj = _zls.DataViewObj;
const DgramSocketObj = _zls.DgramSocketObj;
const DiagChannelObj = _zls.DiagChannelObj;
const Es2025Extra = _zls.Es2025Extra;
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
const PropIC = _zls.PropIC;
const PropIndex = _zls.PropIndex;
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
const WeakRuntime = _zls.WeakRuntime;
const WebSocketObj = _zls.WebSocketObj;
const WebStreamObj = _zls.WebStreamObj;
var allocator: std.mem.Allocator = undefined;
// @jex-zls:end
pub const Collection = struct {
    const Kind = CollectionKind;
    const Payload = CollectionPayload;

    items: []V,
    class_id: ?usize = null,
    id: u64,
    visited: u64 = 0,
    props: ?*Collection = null,
    owner_slots: u64 = 0,
    data: Payload = .{ .none = {} },
    refs: if (use_arc) u32 else void = if (use_arc) 1 else {},
    cap: u32 = 0,
    shape_id: u32 = 0,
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
    inline_bucket: u8 = 0,
    inline_attached: bool = false,
    pub const use_dense_vals: bool = true;
    inline fn isDense(self: *const Collection) bool {
        return (self.inline_bucket & 0x80) != 0;
    }
    inline fn setDense(self: *Collection, v: bool) void {
        self.inline_bucket = if (v) (self.inline_bucket | 0x80) else (self.inline_bucket & 0x7f);
    }

    comptime {
        if ((@import("builtin").mode == .ReleaseSmall or @import("builtin").mode == .ReleaseFast) and @sizeOf(Collection) > 96)
            @compileError("Collection struct exceeded compact 96-byte budget");
    }

    var next_id: u64 = 0;
    var epoch: u64 = 0;
    var created: usize = 0;
    var destroyed: usize = 0;
    var peak: usize = 0;
    const max_shell_mag: usize = 512;
    var shell_head: ?*Collection = null;
    var shell_count: usize = 0;

    fn cleanup() void {
        while (shell_head) |p| {
            shell_head = p.props;
            allocator.destroy(p);
        }
        shell_count = 0;
    }
    fn createWithCap(kind: Kind, len: usize, min_cap: usize, id: u64) *Collection {
        const want_cap: usize = if (kind == .array or kind == .object) @max(len, min_cap) else 0;
        const self = if (want_cap > 16) blk: {
            const p = if (shell_head) |h| p_blk: {
                shell_head = h.props;
                shell_count -= 1;
                break :p_blk h;
            } else allocator.create(Collection) catch @panic("out of memory");
            const items = allocator.alloc(V, want_cap) catch @panic("out of memory");
            p.* = .{ .kind = kind, .id = id, .items = items[0..len], .cap = @intCast(want_cap), .inline_bucket = 0, .inline_attached = false, .data = CollectionPool.initPayload(kind) };
            break :blk p;
        } else CollectionPool.allocCap(kind, len, min_cap, id);
        if (report_memory) {
            created += 1;
            peak = @max(peak, created - destroyed);
        }
        return self;
    }
    fn create(kind: Kind, len: usize, id: u64) *Collection {
        return createWithCap(kind, len, 0, id);
    }
    fn noteSpecialKey(self: *Collection, key: []const u8) void {
        if (key.len == 0 or key[0] != 0) return;
        if (key.len >= 3 and (key[1] == 'g' or key[1] == 's') and key[2] == ':') {
            self.has_accessor = true;
            self.shape_id = 0;
        } else if (std.mem.eql(u8, key, "\x00proto")) {
            self.has_proto = true;
            self.shape_id = 0;
        } else if (ShapeTable.isUnsafeSpecialKey(key)) self.shape_id = 0;
    }
    fn freeItems(self: *Collection) void {
        if (self.inline_attached) {
            self.inline_attached = false;
            self.items = &.{};
            self.cap = 0;
            return;
        }
        if (self.cap > 0) {
            allocator.free(self.items.ptr[0..self.cap]);
        } else if (self.items.len > 0) {
            allocator.free(self.items);
        }
        self.items = &.{};
        self.cap = 0;
    }
    fn takeItems(self: *Collection) []V {
        if (self.items.len == 0) return &.{};
        const out = allocator.dupe(V, self.items) catch @panic("out of memory");
        self.freeItems();
        return out;
    }
    fn invalidateIndex(self: *Collection) void {
        if (self.kind == .object) if (self.data.prop_index) |pi| {
            pi.deinit();
            self.data.prop_index = null;
        };
    }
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
        self.freeItems();
        self.items = buf;
        self.cap = @intCast(n * 2);
        self.setDense(false);
        self.shape_id = 0;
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
        var next_cap: usize = if (cur_cap == 0) (if (self.kind == .object) @as(usize, 8) else @as(usize, 4)) else cur_cap * 2;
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
    }
    fn appendPair(self: *Collection, key: V, value: V) void {
        if (self.kind == .object and self.isDense()) {
            if (key.isStr() and self.items.len < ShapeTable.max_dense_props and !ShapeTable.isUnsafeSpecialKey(key.asStr().bytes)) {
                const ns = ShapeTable.transition(self.shape_id, key.asStr().bytes);
                if (ns != ShapeTable.dict_shape) {
                    key.drop();
                    self.pushItem(value);
                    self.shape_id = ns;
                    return;
                }
            }
            self.ensurePairs();
        } else if (use_dense_vals and self.kind == .object and self.items.len == 0 and self.shape_id != 0 and !self.has_accessor and !self.has_proto) {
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
        if (self.kind == .object) {
            if (key.isStr()) {
                const kb = key.asStr().bytes;
                self.noteSpecialKey(kb);
                if (self.shape_id != 0) self.shape_id = ShapeTable.transition(self.shape_id, kb);
                if (self.data.prop_index) |pi| {
                    pi.put(self.items, kb, @intCast(len >> 1));
                } else if (self.items.len >= PropIndex.threshold_items) {
                    self.data.prop_index = PropIndex.createFor(self.items);
                }
            } else self.shape_id = 0;
        }
    }
    fn removePairAt(self: *Collection, idx: usize) void {
        if (self.isDense()) self.ensurePairs();
        self.items[idx].drop();
        self.items[idx + 1].drop();
        const tail = self.items.len - (idx + 2);
        if (tail > 0) std.mem.copyForwards(V, self.items[idx .. idx + tail], self.items[idx + 2 ..]);
        self.items = self.items.ptr[0 .. self.items.len - 2];
        self.invalidateIndex();
        self.shape_id = 0;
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
        if (!array) ShapeTable.initObject(self);
        return V.makeCol(self);
    }
    fn makeTable(kind: Kind) V {
        next_id += 1;
        const self = create(kind, 0, next_id);
        const table = allocator.create(MapTable) catch @panic("out of memory");
        table.* = .{};
        self.data = .{ .table = table };
        return V.makeCol(self);
    }
    fn makeIterator(target: *Collection, mode: IterMode) V {
        next_id += 1;
        const self = create(.iterator, 0, next_id);
        const owned = target.read().asCol();
        if (owned.kind == .map or owned.kind == .set) owned.data.table.?.iterators += 1;
        const state = allocator.create(IterState) catch @panic("out of memory");
        state.* = .{ .target = owned, .mode = mode };
        self.data = .{ .iter = state };
        return V.makeCol(self);
    }
    fn makeDate(ms: f64) V {
        next_id += 1;
        const self = create(.date, 0, next_id);
        self.data = .{ .time_ms = ms };
        return V.makeCol(self);
    }
    fn makeRegex(re: *RegexObject) V {
        return makePtr(.regexp, "regex", re);
    }
    fn makeRegexIterator(re: *RegexObject, input_v: V, start_pos: usize) V {
        next_id += 1;
        const self = create(.iterator, 0, next_id);
        const state = allocator.create(IterState) catch @panic("out of memory");
        state.* = .{ .regex = re, .input_v = input_v.read(), .input_u16 = Builtins.units(input_v.asStr().bytes), .cursor = start_pos };
        self.data = .{ .iter = state };
        return V.makeCol(self);
    }
    fn makePromise() V {
        next_id += 1;
        const self = create(.promise, 0, next_id);
        const state = allocator.create(PromiseState) catch @panic("out of memory");
        state.* = .{};
        self.data = .{ .promise = state };
        return V.makeCol(self);
    }
    fn initEmbeddedAsyncFrame(af: *AsyncFrame) V {
        next_id += 1;
        af.shell = .{ .items = &.{}, .id = next_id, .data = .{ .async_frame = af }, .kind = .async_frame };
        if (report_memory) {
            created += 1;
            peak = @max(peak, created - destroyed);
        }
        return V.makeCol(&af.shell);
    }
    fn makeAsyncFrame(slot_count: usize, frame: Frame, out: ?*Collection, step_fn: *const fn (*Collection) void) V {
        return initEmbeddedAsyncFrame(AsyncFrame.alloc(slot_count, frame, out, step_fn));
    }
    fn makePtr(comptime kind: Kind, comptime field: []const u8, ptr: anytype) V {
        next_id += 1;
        const self = create(kind, 0, next_id);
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
    fn read(self: *Collection) V {
        if (use_arc) {
            self.refs += 1;
            return V.makeCol(self);
        }
        return CollectionPool.cloneNoArc(self);
    }
    fn drop(self: *Collection) void {
        if (use_arc) {
            self.refs -= 1;
            if (self.refs == 0) {
                @branchHint(.cold);
                @call(.never_inline, dropZero, .{self});
            }
            return;
        }
        @call(.never_inline, dropZero, .{self});
    }
    fn dropZero(self: *Collection) void {
        if (self.has_weak) {
            if (comptime feat.weak) WeakRuntime.onObjectFreed(self.id);
            if (comptime feat.obj_extra) Es2025Extra.onProtoFreed(self.id);
        }
        if (self.props) |p| p.drop();
        if (comptime feat.async_rt) if (self.kind == .async_frame) {
            if (self.data.async_frame) |af| af.deinit();
            if (report_memory) destroyed += 1;
            return;
        };
        CollectionPool.dropPayload(self);
        if ((self.inline_bucket & 0x7f) == 0 and shell_count < max_shell_mag) {
            self.props = shell_head;
            shell_head = self;
            shell_count += 1;
        } else CollectionPool.release(self);
        if (report_memory) destroyed += 1;
    }
    fn lookup(self: *Collection, key: []const u8) ?*V {
        if (self.kind == .object) {
            if (self.isDense()) return if (ShapeTable.findKeySlot(self.shape_id, key, self.items.len)) |idx| &self.items[idx] else null;
            if (self.data.prop_index) |pi| return pi.lookup(self.items, key);
            var i: usize = 0;
            while (i < self.items.len) : (i += 2) {
                if (self.items[i].isStr()) {
                    const kb = self.items[i].asStr().bytes;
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
    inline fn slotIndex(self: *const Collection, slot: *const V) usize {
        return (@intFromPtr(slot) - @intFromPtr(self.items.ptr)) / @sizeOf(V);
    }
    fn lookupIdx(self: *Collection, key: []const u8) ?usize {
        const slot = self.lookup(key) orelse return null;
        return self.slotIndex(slot);
    }
    fn lookupSymbol(self: *Collection, sym_id: u64) ?*V {
        if (comptime !feat.symbol) return null;
        if (self.kind != .object or self.isDense()) return null;
        var i: usize = 0;
        while (i < self.items.len) : (i += 2) {
            if (self.items[i].isCol() and self.items[i].asCol().kind == .symbol and self.items[i].asCol().data.symbol.?.id == sym_id) return &self.items[i + 1];
        }
        return null;
    }
    fn property(key: V, buf: *[64]u8) []const u8 {
        if (key.isStr()) return key.asStr().bytes;
        if (key.isNum() and key.asNum() == 0) return "0";
        return key.text(buf);
    }
    fn get(base: V, key: V) V {
        defer base.drop();
        return CollectionOps.getBorrowed(base, key);
    }
    fn getBorrowed(base: V, key: V) V {
        return CollectionOps.getBorrowed(base, key);
    }
    fn getStrIC(base: V, key: []const u8, ic: *PropIC) V {
        defer base.drop();
        return ShapeTable.getStrBorrowedIC(base, key, ic);
    }
    fn getStrBorrowedIC(base: V, key: []const u8, ic: *PropIC) V {
        return ShapeTable.getStrBorrowedIC(base, key, ic);
    }
    fn getNum(base: V, idx_f: f64) V {
        defer base.drop();
        return ShapeTable.getNumBorrowed(base, idx_f);
    }
    fn getNumBorrowed(base: V, idx_f: f64) V {
        return ShapeTable.getNumBorrowed(base, idx_f);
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
    fn setStrIC(base: V, key: []const u8, value: V, ic: *PropIC) void {
        if (!use_arc) @compileError("property writes require ARC");
        defer base.drop();
        ShapeTable.setStrBorrowedIC(base, key, value, ic);
    }
    fn setStrBorrowedIC(base: V, key: []const u8, value: V, ic: *PropIC) void {
        if (!use_arc) @compileError("property writes require ARC");
        ShapeTable.setStrBorrowedIC(base, key, value, ic);
    }
    fn setNum(base: V, idx_f: f64, value: V) void {
        if (!use_arc) @compileError("property writes require ARC");
        defer base.drop();
        ShapeTable.setNumBorrowed(base, idx_f, value);
    }
    fn setNumBorrowed(base: V, idx_f: f64, value: V) void {
        if (!use_arc) @compileError("property writes require ARC");
        ShapeTable.setNumBorrowed(base, idx_f, value);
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
