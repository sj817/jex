// O(1) open-addressing property hash index for large JS objects (> 12 props),
// ArrayExtras, Collection kinds/payloads, and bump-first CollectionPool slabs.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const AbortControllerObj = _zls.AbortControllerObj;
const AbortSignalObj = _zls.AbortSignalObj;
const ArrayBufferObj = _zls.ArrayBufferObj;
const AsyncFrame = _zls.AsyncFrame;
const AsyncLocalObj = _zls.AsyncLocalObj;
const BigIntObj = _zls.BigIntObj;
const BlobObj = _zls.BlobObj;
const BroadcastChannelObj = _zls.BroadcastChannelObj;
const ByteView = _zls.ByteView;
const ChildProcessObj = _zls.ChildProcessObj;
const ChildStreamObj = _zls.ChildStreamObj;
const ConsoleObj = _zls.ConsoleObj;
const CryptoCipherObj = _zls.CryptoCipherObj;
const CryptoDhObj = _zls.CryptoDhObj;
const CryptoEcdhObj = _zls.CryptoEcdhObj;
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
const FsDirObj = _zls.FsDirObj;
const FsFileHandleObj = _zls.FsFileHandleObj;
const HeadersObject = _zls.HeadersObject;
const HttpClientReq = _zls.HttpClientReq;
const HttpIncoming = _zls.HttpIncoming;
const HttpServer = _zls.HttpServer;
const HttpServerRes = _zls.HttpServerRes;
const IterState = _zls.IterState;
const MapTable = _zls.MapTable;
const MessageChannelObj = _zls.MessageChannelObj;
const MessagePortObj = _zls.MessagePortObj;
const MimeParamsObj = _zls.MimeParamsObj;
const MimeTypeObj = _zls.MimeTypeObj;
const NetBlockListObj = _zls.NetBlockListObj;
const NetServerObj = _zls.NetServerObj;
const NetSocketAddrObj = _zls.NetSocketAddrObj;
const NetSocketObj = _zls.NetSocketObj;
const NodeStreamObj = _zls.NodeStreamObj;
const PromiseState = _zls.PromiseState;
const ProxyObj = _zls.ProxyObj;
const ReadlineObj = _zls.ReadlineObj;
const RegexObject = _zls.RegexObject;
const RequestObject = _zls.RequestObject;
const ResponseObject = _zls.ResponseObject;
const SearchParams = _zls.SearchParams;
const StringDecoderObj = _zls.StringDecoderObj;
const SymbolObj = _zls.SymbolObj;
const TestCtxObj = _zls.TestCtxObj;
const TestMockObj = _zls.TestMockObj;
const TextCodec = _zls.TextCodec;
const TlsSocketObj = _zls.TlsSocketObj;
const TypedArrayObj = _zls.TypedArrayObj;
const UrlObject = _zls.UrlObject;
const V = _zls.V;
const WeakTable = _zls.WeakTable;
const WebSocketObj = _zls.WebSocketObj;
const WebStreamObj = _zls.WebStreamObj;
const X509CertObj = _zls.X509CertObj;
var allocator: std.mem.Allocator = undefined;
// @jex-zls:end
pub const CollectionKind = enum {
    array,
    object,
    map,
    set,
    weak_map,
    weak_set,
    bigint,
    symbol,
    iterator,
    date,
    regexp,
    promise,
    async_frame,
    bytes,
    url,
    search_params,
    text_codec,
    crypto_hash,
    headers,
    http_request,
    http_response,
    http_server,
    http_incoming,
    http_server_res,
    http_client_req,
    event_emitter,
    web_event,
    event_target,
    abort_signal,
    abort_controller,
    array_buffer,
    typed_array,
    data_view,
    blob,
    string_decoder,
    child_process,
    child_stream,
    node_stream,
    net_server,
    net_socket,
    net_blocklist,
    net_sockaddr,
    dgram_socket,
    readline,
    web_stream,
    form_data,
    crypto_cipher,
    console_obj,
    crypto_key,
    crypto_sign,
    crypto_ecdh,
    crypto_dh,
    x509_cert,
    diag_channel,
    async_local,
    web_socket,
    message_channel,
    message_port,
    broadcast_channel,
    tls_socket,
    test_ctx,
    test_mock,
    fs_dir,
    fs_handle,
    mime_type,
    mime_params,
    proxy,
};

pub const CollectionPayload = union {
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

pub const ArrayExtras = struct {
    match_index: ?usize = null,
    match_input: ?V = null,
    match_groups: ?V = null,
    template_raw: ?V = null,

    fn deinit(self: *ArrayExtras) void {
        if (self.match_input) |v| v.drop();
        if (self.match_groups) |v| v.drop();
        if (self.template_raw) |v| v.drop();
        allocator.destroy(self);
    }

    fn clone(self: *const ArrayExtras) *ArrayExtras {
        const copy = allocator.create(ArrayExtras) catch @panic("out of memory");
        copy.* = .{
            .match_index = self.match_index,
            .match_input = if (self.match_input) |v| v.read() else null,
            .match_groups = if (self.match_groups) |v| v.read() else null,
            .template_raw = if (self.template_raw) |v| v.read() else null,
        };
        return copy;
    }
};

pub const PropIndex = struct {
    // Each slot packs `(hash_tag << 24) | (pair_index + 1)`, or 0 for empty.
    slots: []u32,
    count: u32,

    const threshold_items: usize = 24; // Build hash index once object has >= 12 properties.
    const idx_mask: u32 = 0x00ff_ffff;
    const tag_mask: u32 = 0xff00_0000;

    inline fn hashKey(key: []const u8) u32 {
        var h: u32 = 2166136261 ^ @as(u32, @truncate(key.len));
        var i: usize = 0;
        while (i + 4 <= key.len) : (i += 4) {
            const w = std.mem.readInt(u32, key[i..][0..4], .little);
            h = (h ^ w) *% 0x85eb_ca6b;
            h = std.math.rotl(u32, h, 13);
        }

        while (i < key.len) : (i += 1) {
            h ^= key[i];
            h *%= 16777619;
        }
        h ^= h >> 16;
        h *%= 0x7feb_352d;
        h ^= h >> 15;
        return h;
    }

    inline fn hashTag(h: u32) u32 {
        return h & tag_mask;
    }

    fn createFor(items: []const V) *PropIndex {
        const pairs = items.len >> 1;
        var cap: usize = 32;
        while (cap < pairs * 2) cap <<= 1;
        const self = allocator.create(PropIndex) catch @panic("out of memory");
        const slots = allocator.alloc(u32, cap) catch @panic("out of memory");
        @memset(slots, 0);
        self.* = .{ .slots = slots, .count = 0 };
        var i: usize = 0;
        while (i < items.len) : (i += 2) {
            if (items[i].isStr()) {
                self.insertNoGrow(items, items[i].asStr().bytes, @intCast(i >> 1));
            }
        }

        return self;
    }

    fn deinit(self: *PropIndex) void {
        allocator.free(self.slots);
        allocator.destroy(self);
    }

    fn insertNoGrow(self: *PropIndex, items: []const V, key: []const u8, pair_idx: u32) void {
        const mask = self.slots.len - 1;
        const h = hashKey(key);
        const tag = hashTag(h);
        var pos = @as(usize, h) & mask;
        while (true) {
            const sl = self.slots[pos];
            if (sl == 0) {
                self.slots[pos] = tag | (pair_idx + 1);
                self.count += 1;
                return;
            }

            if ((sl & tag_mask) == tag) {
                const existing = items[@as(usize, (sl & idx_mask) - 1) * 2].asStr().bytes;
                if (existing.len == key.len and (existing.ptr == key.ptr or std.mem.eql(u8, existing, key))) {
                    return;
                }
            }
            pos = (pos + 1) & mask;
        }
    }

    fn grow(self: *PropIndex, items: []const V) void {
        const old = self.slots;
        const new_slots = allocator.alloc(u32, old.len * 2) catch @panic("out of memory");
        @memset(new_slots, 0);
        self.slots = new_slots;
        self.count = 0;
        for (old) |sl| {
            if (sl == 0) continue;
            const pair_idx = (sl & idx_mask) - 1;
            self.insertNoGrow(items, items[@as(usize, pair_idx) * 2].asStr().bytes, pair_idx);
        }
        allocator.free(old);
    }

    fn put(self: *PropIndex, items: []const V, key: []const u8, pair_idx: u32) void {
        if ((@as(usize, self.count) + 1) * 10 >= self.slots.len * 7) self.grow(items);
        self.insertNoGrow(items, key, pair_idx);
    }

    inline fn lookup(self: *const PropIndex, items: []V, key: []const u8) ?*V {
        const mask = self.slots.len - 1;
        const h = hashKey(key);
        const tag = hashTag(h);
        var pos = @as(usize, h) & mask;
        while (true) {
            const sl = self.slots[pos];
            if (sl == 0) return null;
            if ((sl & tag_mask) == tag) {
                const idx = @as(usize, (sl & idx_mask) - 1) * 2;
                const existing = items[idx].asStr().bytes;
                if (existing.len == key.len and (existing.ptr == key.ptr or std.mem.eql(u8, existing, key)))
                    return &items[idx + 1];
            }
            pos = (pos + 1) & mask;
        }
    }

    fn callGetter(receiver: V, g: *const V) V {
        if (!g.isCall()) return .undef;
        const guard = receiver.read();
        defer guard.drop();
        const gf = g.read();
        defer gf.drop();
        return gf.asCall().callWithReceiver(receiver, &.{});
    }

    fn callSetter(receiver: V, s: *const V, value: V) void {
        if (!s.isCall()) {
            value.drop();
            return;
        }

        const guard = receiver.read();
        defer guard.drop();
        const sf = s.read();
        defer sf.drop();
        sf.asCall().callWithReceiver(receiver, &.{value}).drop();
    }
};
