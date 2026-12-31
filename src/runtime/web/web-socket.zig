// Native WHATWG WebSocket client runtime (RFC 6455 framing, background TCP worker, EventTarget bridge).
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const ArrayBufferObj = _zls.ArrayBufferObj;
const BinaryViews = _zls.BinaryViews;
const BlobObj = _zls.BlobObj;
const BufferBuiltin = _zls.BufferBuiltin;
const Builtins = _zls.Builtins;
const ByteStorage = _zls.ByteStorage;
const Collection = _zls.Collection;
const Flow = _zls.Flow;
const Iterator = _zls.Iterator;
const Microtasks = _zls.Microtasks;
const NetEventList = _zls.NetEventList;
const NodeCrypto = _zls.NodeCrypto;
const NodeEvents = _zls.NodeEvents;
const NumberBuiltin = _zls.NumberBuiltin;
const RtHelpers = _zls.RtHelpers;
const TlsStream = _zls.TlsStream;
const UrlBuiltin = _zls.UrlBuiltin;
const V = _zls.V;
const WebEventsBuiltin = _zls.WebEventsBuiltin;
const boolean = _zls.boolean;
const fail = _zls.fail;
const num = _zls.num;
const resolveHostIp = _zls.resolveHostIp;
const str = _zls.str;
const writeTcpStream = _zls.writeTcpStream;
var allocator: std.mem.Allocator = undefined;
var global_io: std.Io = undefined;
var pending: ?V = null;
// @jex-zls:end
pub const WebSocketObj = struct {
    const work_alloc = std.heap.smp_allocator;
    const max_msg_bytes: usize = 64 * 1024 * 1024;
    const max_head_bytes: usize = 16384;
    const ws_guid = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11";
    const RawFrame = struct { fin: bool, opcode: u8, payload: []u8 };
    const Event = struct {
        kind: enum { open, message_text, message_bin, err, close },
        data: []u8 = &.{},
        code: u16 = 1006,
        was_clean: bool = false,
    };
    const StreamBuf = struct {
        sr: ?std.Io.net.Stream.Reader = null,
        tls: ?*TlsStream = null,
        extra: []u8 = &.{},
        extra_pos: usize = 0,
        fn readSome(self: *StreamBuf, dst: []u8) !usize {
            if (self.extra_pos < self.extra.len) {
                const take = @min(self.extra.len - self.extra_pos, dst.len);
                @memcpy(dst[0..take], self.extra[self.extra_pos..][0..take]);
                self.extra_pos += take;
                return take;
            }
            if (self.tls) |t| return t.readSome(dst);
            const src = self.sr.?.interface.peekGreedy(1) catch |err| return if (err == error.EndOfStream) 0 else self.sr.?.err orelse error.ConnectionResetByPeer;
            const take = @min(src.len, dst.len);
            @memcpy(dst[0..take], src[0..take]);
            self.sr.?.interface.toss(take);
            return take;
        }
        fn readExact(self: *StreamBuf, dst: []u8) !void {
            var off: usize = 0;
            while (off < dst.len) {
                const n = try self.readSome(dst[off..]);
                if (n == 0) return error.EndOfStream;
                off += n;
            }
        }
    };

    const Flags = packed struct { binary_type_ab: bool = false, close_sent: bool = false, is_tls: bool = false };

    url: []u8,
    protocol: []u8 = &.{},
    f: Flags = .{},
    ready_state: u8 = 0,
    listeners: [4]NetEventList = @splat(.{}),
    on_handlers: [4]V = .{ .nil, .nil, .nil, .nil },
    stream: ?std.Io.net.Stream = null,
    tls: ?*TlsStream = null,
    io_mutex: std.Io.Mutex = .init,
    ev_mutex: std.Io.Mutex = .init,
    stopping: std.atomic.Value(bool) = .init(false),
    worker_done: std.atomic.Value(bool) = .init(false),
    worker_thread: ?std.Thread = null,
    events: std.ArrayList(Event) = .empty,
    host: []u8 = &.{},
    host_header: []u8 = &.{},
    path: []u8 = &.{},
    req_proto: []u8 = &.{},
    port: u16 = 80,

    fn clearListeners(self: *WebSocketObj) void {
        NetEventList.clearAll(&self.listeners);
        for (&self.on_handlers) |*slot| slot.replace(.nil);
    }
    fn reaches(self: *const WebSocketObj, target: *Collection) bool {
        for (self.on_handlers) |h| if (h.storage()) |n| if (n.reaches(target)) return true;
        return NetEventList.reachesAll(&self.listeners, target);
    }
    fn requestStop(self: *WebSocketObj) void {
        self.stopping.store(true, .release);
        self.io_mutex.lockUncancelable(global_io);
        defer self.io_mutex.unlock(global_io);
        if (self.tls) |t| t.shutdownSocket() else if (self.stream) |s| s.shutdown(global_io, .both) catch {};
    }
    fn stop(self: *WebSocketObj) void {
        self.requestStop();
        if (self.worker_thread) |t| t.join();
        self.worker_thread = null;
        if (self.tls) |t| t.closeAndDeinit();
        self.tls = null;
        if (self.stream) |s| s.close(global_io);
        self.stream = null;
        inline for (.{ &self.host, &self.host_header, &self.path, &self.req_proto }) |p| {
            RtHelpers.freeBytes(work_alloc, p.*);
            p.* = &.{};
        }
        self.ev_mutex.lockUncancelable(global_io);
        var leftover = self.events;
        self.events = .empty;
        self.ev_mutex.unlock(global_io);
        for (leftover.items) |ev| RtHelpers.freeBytes(work_alloc, ev.data);
        leftover.deinit(work_alloc);
    }
    fn deinit(self: *WebSocketObj) void {
        if (std.mem.indexOfScalar(*WebSocketObj, WebSocketRuntime.all_ws.items, self)) |i| _ = WebSocketRuntime.all_ws.swapRemove(i);
        self.stop();
        self.clearListeners();
        RtHelpers.freeBytes(allocator, self.url);
        RtHelpers.freeBytes(allocator, self.protocol);
        allocator.destroy(self);
    }
    fn pushEvent(self: *WebSocketObj, ev: Event) void {
        self.ev_mutex.lockUncancelable(global_io);
        defer self.ev_mutex.unlock(global_io);
        self.events.append(work_alloc, ev) catch @panic("out of memory");
    }
    fn pushCloseAbort(self: *WebSocketObj) void {
        self.pushEvent(.{ .kind = .close, .code = 1006, .was_clean = false });
    }
    fn failWorker(self: *WebSocketObj, msg: []const u8) void {
        if (!self.stopping.load(.acquire)) self.pushEvent(.{ .kind = .err, .data = RtHelpers.dupeBytes(work_alloc, msg) });
        self.pushCloseAbort();
    }
    fn writeRaw(self: *WebSocketObj, data: []const u8) !void {
        if (self.tls) |t| return t.writeAll(data);
        if (self.stream) |s| return writeTcpStream(s, data);
        return error.ConnectionResetByPeer;
    }
    fn sendFrame(self: *WebSocketObj, opcode: u8, payload: []const u8) !void {
        var hdr: [14]u8 = undefined;
        hdr[0] = 0x80 | (opcode & 0x0F);
        hdr[1] = 0x80 | if (payload.len <= 125) @as(u8, @intCast(payload.len)) else if (payload.len <= 65535) @as(u8, 126) else 127;
        const ext_len: usize = if (payload.len <= 125) 0 else if (payload.len <= 65535) 2 else 8;
        if (ext_len == 2) std.mem.writeInt(u16, hdr[2..4], @intCast(payload.len), .big) else if (ext_len == 8) std.mem.writeInt(u64, hdr[2..10], @intCast(payload.len), .big);
        const mask = hdr[2 + ext_len ..][0..4];
        NodeCrypto.fillRandom(mask);
        const frame = work_alloc.alloc(u8, 6 + ext_len + payload.len) catch @panic("out of memory");
        defer work_alloc.free(frame);
        @memcpy(frame[0 .. 6 + ext_len], hdr[0 .. 6 + ext_len]);
        for (payload, 0..) |b, i| frame[6 + ext_len + i] = b ^ mask[i & 3];
        try self.writeRaw(frame);
    }
    fn sendCloseLocked(self: *WebSocketObj, payload: []const u8, shut_send: bool) void {
        self.io_mutex.lockUncancelable(global_io);
        defer self.io_mutex.unlock(global_io);
        if (self.f.close_sent) return;
        self.f.close_sent = true;
        if (self.tls != null or self.stream != null) {
            self.sendFrame(0x8, payload) catch {};
            if (shut_send) {
                if (self.tls) |t| t.endWrite() else if (self.stream) |s| s.shutdown(global_io, .send) catch {};
            }
        }
    }
    fn hasToken(list: []const u8, target: []const u8, ignore_case: bool) bool {
        if (list.len == 0 or target.len == 0) return false;
        var it = std.mem.splitScalar(u8, list, ',');
        while (it.next()) |part| {
            const tok = std.mem.trim(u8, part, " \t");
            if (if (ignore_case) std.ascii.eqlIgnoreCase(tok, target) else std.mem.eql(u8, tok, target)) return true;
        }
        return false;
    }
    fn verifyHandshake(self: *WebSocketObj, head: []const u8, expected: []const u8) ?[]u8 {
        var lines = std.mem.splitSequence(u8, head, "\r\n");
        const status_line = lines.next() orelse return null;
        const sp = std.mem.indexOfScalar(u8, status_line, ' ') orelse return null;
        const rest = std.mem.trimStart(u8, status_line[sp + 1 ..], " ");
        if (!std.mem.startsWith(u8, status_line[0..sp], "HTTP/1.") or !std.mem.startsWith(u8, rest, "101") or (rest.len > 3 and rest[3] != ' ')) return null;
        var ok: u3 = 0;
        var chosen: []const u8 = "";
        while (lines.next()) |line| {
            const colon = std.mem.indexOfScalar(u8, line, ':') orelse continue;
            const k = std.mem.trim(u8, line[0..colon], " \t");
            const v = std.mem.trim(u8, line[colon + 1 ..], " \t");
            if (std.ascii.eqlIgnoreCase(k, "upgrade") and std.ascii.eqlIgnoreCase(v, "websocket")) ok |= 1;
            if (std.ascii.eqlIgnoreCase(k, "connection") and hasToken(v, "upgrade", true)) ok |= 2;
            if (std.ascii.eqlIgnoreCase(k, "sec-websocket-accept") and std.mem.eql(u8, v, expected)) ok |= 4;
            if (std.ascii.eqlIgnoreCase(k, "sec-websocket-protocol")) chosen = v;
        }
        if (ok != 7 or (chosen.len > 0 and !hasToken(self.req_proto, chosen, false))) return null;
        return RtHelpers.dupeBytes(work_alloc, chosen);
    }
    fn performHandshake(self: *WebSocketObj, reader: *StreamBuf) ![]u8 {
        var rand_key: [16]u8 = undefined;
        var key_guid: [24 + ws_guid.len]u8 = undefined;
        var digest: [20]u8 = undefined;
        var expected: [28]u8 = undefined;
        NodeCrypto.fillRandom(&rand_key);
        _ = std.base64.standard.Encoder.encode(key_guid[0..24], &rand_key);
        @memcpy(key_guid[24..], ws_guid);
        std.crypto.hash.Sha1.hash(&key_guid, &digest, .{});
        _ = std.base64.standard.Encoder.encode(&expected, &digest);
        var req: std.Io.Writer.Allocating = .init(work_alloc);
        defer req.deinit();
        try req.writer.print("GET {s} HTTP/1.1\r\nHost: {s}\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: {s}\r\nSec-WebSocket-Version: 13\r\n", .{ self.path, self.host_header, key_guid[0..24] });
        if (self.req_proto.len > 0) try req.writer.print("Sec-WebSocket-Protocol: {s}\r\n", .{self.req_proto});
        try req.writer.writeAll("\r\n");
        try self.writeRaw(req.written());
        var head_buf: std.ArrayList(u8) = .empty;
        defer head_buf.deinit(work_alloc);
        var chunk_buf: [2048]u8 = undefined;
        while (head_buf.items.len < max_head_bytes) {
            const want = @min(chunk_buf.len, max_head_bytes - head_buf.items.len);
            const n = reader.readSome(chunk_buf[0..want]) catch return error.HandshakeFailed;
            if (n == 0) return error.HandshakeFailed;
            head_buf.appendSlice(work_alloc, chunk_buf[0..n]) catch @panic("out of memory");
            if (std.mem.indexOf(u8, head_buf.items, "\r\n\r\n")) |end_idx| {
                const chosen = self.verifyHandshake(head_buf.items[0..end_idx], &expected) orelse return error.HandshakeFailed;
                if (end_idx + 4 < head_buf.items.len) reader.extra = RtHelpers.dupeBytes(work_alloc, head_buf.items[end_idx + 4 ..]);
                return chosen;
            }
        }
        return error.HandshakeFailed;
    }
    fn readFrame(reader: *StreamBuf) !RawFrame {
        var h2: [2]u8 = undefined;
        try reader.readExact(&h2);
        if ((h2[0] & 0x70) != 0) return error.ProtocolError;
        const fin = (h2[0] & 0x80) != 0;
        const opcode = h2[0] & 0x0F;
        const masked = (h2[1] & 0x80) != 0;
        var plen: u64 = h2[1] & 0x7F;
        var ext: [8]u8 = undefined;
        if (plen == 126) {
            try reader.readExact(ext[0..2]);
            plen = std.mem.readInt(u16, ext[0..2], .big);
        } else if (plen == 127) {
            try reader.readExact(&ext);
            if ((ext[0] & 0x80) != 0) return error.ProtocolError;
            plen = std.mem.readInt(u64, &ext, .big);
        }
        if ((opcode >= 8 and (!fin or plen > 125)) or plen > max_msg_bytes) return error.ProtocolError;
        var mask_key: [4]u8 = .{ 0, 0, 0, 0 };
        if (masked) try reader.readExact(&mask_key);
        const len: usize = @intCast(plen);
        const payload: []u8 = if (len == 0) &.{} else work_alloc.alloc(u8, len) catch @panic("out of memory");
        errdefer RtHelpers.freeBytes(work_alloc, payload);
        if (len > 0) try reader.readExact(payload);
        if (masked) for (payload, 0..) |*b, i| {
            b.* ^= mask_key[i & 3];
        };
        return .{ .fin = fin, .opcode = opcode, .payload = payload };
    }
    fn handleCloseFrame(self: *WebSocketObj, payload: []const u8) void {
        if (payload.len == 1) {
            self.sendCloseLocked(&.{ 0x03, 0xEA }, true);
            self.pushEvent(.{ .kind = .err, .data = RtHelpers.dupeBytes(work_alloc, "Invalid close frame") });
            return self.pushEvent(.{ .kind = .close, .code = 1002, .was_clean = false });
        }
        const code: u16 = if (payload.len >= 2) std.mem.readInt(u16, payload[0..2], .big) else 1005;
        const reason: []u8 = if (payload.len > 2) RtHelpers.dupeBytes(work_alloc, payload[2..]) else &.{};
        self.sendCloseLocked(if (payload.len >= 2) payload[0..2] else &.{}, true);
        self.pushEvent(.{ .kind = .close, .code = code, .data = reason, .was_clean = true });
    }
    fn protoFail(self: *WebSocketObj, payload: []u8, msg: []const u8) void {
        RtHelpers.freeBytes(work_alloc, payload);
        self.sendCloseLocked(&.{ 0x03, 0xEA }, true);
        self.failWorker(msg);
    }
    fn readLoop(self: *WebSocketObj, reader: *StreamBuf) void {
        var frag_op: u8 = 0;
        var frag_buf: std.ArrayList(u8) = .empty;
        defer frag_buf.deinit(work_alloc);
        while (!self.stopping.load(.acquire)) {
            const rf = readFrame(reader) catch |err| {
                if (err == error.ProtocolError) self.sendCloseLocked(&.{ 0x03, 0xEA }, true);
                return if (err != error.EndOfStream) self.failWorker(@errorName(err)) else self.pushCloseAbort();
            };
            if (rf.opcode == 0x8) {
                defer RtHelpers.freeBytes(work_alloc, rf.payload);
                return self.handleCloseFrame(rf.payload);
            }
            if (rf.opcode == 0x9 or rf.opcode == 0xA) {
                defer RtHelpers.freeBytes(work_alloc, rf.payload);
                if (rf.opcode == 0x9) {
                    self.io_mutex.lockUncancelable(global_io);
                    if (self.tls != null or self.stream != null) self.sendFrame(0xA, rf.payload) catch {};
                    self.io_mutex.unlock(global_io);
                }
                continue;
            }
            const is_cont = rf.opcode == 0x0;
            if ((rf.opcode != 0x1 and rf.opcode != 0x2 and !is_cont) or (is_cont and (frag_op == 0 or frag_buf.items.len + rf.payload.len > max_msg_bytes)) or (!is_cont and frag_op != 0)) {
                return self.protoFail(rf.payload, "Protocol error");
            }
            if (!is_cont and rf.fin) {
                self.pushEvent(.{ .kind = if (rf.opcode == 0x1) .message_text else .message_bin, .data = rf.payload });
                continue;
            }
            if (!is_cont) frag_op = rf.opcode;
            frag_buf.appendSlice(work_alloc, rf.payload) catch @panic("out of memory");
            RtHelpers.freeBytes(work_alloc, rf.payload);
            if (rf.fin) {
                const full: []u8 = if (frag_buf.items.len == 0) &.{} else frag_buf.toOwnedSlice(work_alloc) catch @panic("out of memory");
                self.pushEvent(.{ .kind = if (frag_op == 0x1) .message_text else .message_bin, .data = full });
                frag_op = 0;
            }
        }
        self.pushCloseAbort();
    }
    fn workerRun(ws: *WebSocketObj) void {
        defer ws.worker_done.store(true, .release);
        var rbuf: [8192]u8 = undefined;
        var reader = StreamBuf{};
        if (ws.f.is_tls) {
            const tls_conn = TlsStream.connect(ws.host, ws.port, ws.host, true, null) catch |err| return ws.failWorker(@errorName(err));
            ws.io_mutex.lockUncancelable(global_io);
            const stopped = ws.stopping.load(.acquire);
            if (!stopped) ws.tls = tls_conn;
            ws.io_mutex.unlock(global_io);
            if (stopped) {
                tls_conn.closeAndDeinit();
                return ws.pushCloseAbort();
            }
            reader.tls = tls_conn;
        } else {
            const addr = resolveHostIp(ws.host, ws.port, null) catch |err| return ws.failWorker(@errorName(err));
            if (ws.stopping.load(.acquire)) return ws.pushCloseAbort();
            const stream = addr.connect(global_io, .{ .mode = .stream, .protocol = .tcp }) catch |err| return ws.failWorker(@errorName(err));
            ws.io_mutex.lockUncancelable(global_io);
            const stopped = ws.stopping.load(.acquire);
            if (!stopped) ws.stream = stream;
            ws.io_mutex.unlock(global_io);
            if (stopped) {
                stream.close(global_io);
                return ws.pushCloseAbort();
            }
            reader.sr = stream.reader(global_io, &rbuf);
        }
        defer RtHelpers.freeBytes(work_alloc, reader.extra);
        const chosen = ws.performHandshake(&reader) catch |err| return ws.failWorker(@errorName(err));
        ws.pushEvent(.{ .kind = .open, .data = chosen });
        ws.readLoop(&reader);
    }
};

pub const WebSocketRuntime = struct {
    var active_ws: std.ArrayList(*Collection) = .empty;
    var all_ws: std.ArrayList(*WebSocketObj) = .empty;

    fn hasActive() bool {
        return active_ws.items.len > 0;
    }
    fn emitObj(ws: *WebSocketObj, idx: usize, fields: []const V) void {
        const ev_v = Collection.make(false, fields);
        defer ev_v.drop();
        if (pending == null and ws.on_handlers[idx].isCall()) {
            const h = ws.on_handlers[idx].read();
            defer h.drop();
            NodeEvents.callBorrowed(h.asCall(), &.{ev_v}).drop();
            if (pending == null) Microtasks.drainTick();
        }
        if (pending == null) ws.listeners[idx].emit(&.{ev_v});
    }
    fn deliverEvent(ws: *WebSocketObj, ev: WebSocketObj.Event) void {
        switch (ev.kind) {
            .open => {
                if (ws.ready_state != 0) return;
                RtHelpers.freeBytes(allocator, ws.protocol);
                ws.protocol = RtHelpers.dupeBytes(allocator, ev.data);
                ws.ready_state = 1;
                emitObj(ws, 0, &.{ str("type"), str("open") });
            },
            .message_text, .message_bin => {
                if (ws.ready_state >= 3) return;
                const data_v = if (ev.kind == .message_text) BufferBuiltin.decodeBytes(ev.data, .utf8) else if (ws.f.binary_type_ab) Collection.makeArrayBuffer(ArrayBufferObj.wrap(ByteStorage.adopt(allocator.dupe(u8, ev.data) catch @panic("out of memory")))) else blk: {
                    const b = allocator.create(BlobObj) catch @panic("out of memory");
                    b.* = .{ .data = BlobObj.dupeBytes(ev.data), .mime = &.{}, .is_file = false, .name = &.{}, .last_modified = 0 };
                    break :blk Collection.makeBlob(b);
                };
                emitObj(ws, 1, &.{ str("type"), str("message"), str("data"), data_v });
            },
            .err => emitObj(ws, 2, &.{ str("type"), str("error"), str("message"), RtHelpers.makeStr(ev.data) }),
            .close => {
                ws.ready_state = 3;
                emitObj(ws, 3, &.{ str("type"), str("close"), str("code"), num(@floatFromInt(ev.code)), str("reason"), RtHelpers.makeStr(ev.data), str("wasClean"), boolean(ev.was_clean) });
            },
        }
    }
    fn pollWs(ws_col: *Collection) bool {
        const ws = ws_col.data.web_socket.?;
        const done = ws.worker_done.load(.acquire);
        ws.ev_mutex.lockUncancelable(global_io);
        var batch = ws.events;
        ws.events = .empty;
        ws.ev_mutex.unlock(global_io);
        defer batch.deinit(WebSocketObj.work_alloc);
        const did = batch.items.len > 0 or done;
        for (batch.items) |ev| {
            defer RtHelpers.freeBytes(WebSocketObj.work_alloc, ev.data);
            if (pending == null) deliverEvent(ws, ev);
        }
        if (done) {
            ws.stop();
            ws.ready_state = 3;
            ws.clearListeners();
            if (std.mem.indexOfScalar(*Collection, active_ws.items, ws_col)) |i| active_ws.orderedRemove(i).drop();
        }
        return did;
    }
    fn poll() bool {
        if (active_ws.items.len == 0) return false;
        var snap: std.ArrayList(*Collection) = .empty;
        defer snap.deinit(allocator);
        for (active_ws.items) |c| snap.append(allocator, c.read().asCol()) catch @panic("out of memory");
        var did = false;
        for (snap.items) |c| {
            defer c.drop();
            if (pending == null and pollWs(c)) did = true;
        }
        return did;
    }
    fn cleanup() void {
        var list = active_ws;
        active_ws = .empty;
        for (list.items) |col| {
            col.data.web_socket.?.stop();
            col.data.web_socket.?.clearListeners();
            col.drop();
        }
        list.deinit(allocator);
        while (all_ws.items.len > 0) all_ws.pop().?.clearListeners();
        all_ws.clearAndFree(allocator);
    }
};

pub const WebSocketBuiltin = struct {
    const eq = std.mem.eql;
    const ev_names = [_][]const u8{ "open", "message", "error", "close" };

    fn throwDom(name: []const u8, msg: []const u8, code: f64) V {
        pending = RtHelpers.makeDomError(name, msg, code);
        return .undef;
    }
    fn appendProto(out: *std.ArrayList(u8), p: []const u8) bool {
        var valid = p.len > 0;
        for (p) |c| if (c <= 0x20 or c >= 0x7F or std.mem.indexOfScalar(u8, "()<>@,;:\\\"/[]?={}", c) != null) {
            valid = false;
        };
        if (!valid or WebSocketObj.hasToken(out.items, p, false)) {
            _ = throwDom("SyntaxError", "Invalid or duplicate WebSocket subprotocol", 12);
            return false;
        }
        if (out.items.len > 0) out.appendSlice(WebSocketObj.work_alloc, ", ") catch @panic("out of memory");
        out.appendSlice(WebSocketObj.work_alloc, p) catch @panic("out of memory");
        return true;
    }
    fn parseProtocols(arg: V) ?[]u8 {
        if (arg.isUndef()) return @as([]u8, &.{});
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(WebSocketObj.work_alloc);
        if (arg.isStr()) {
            if (!appendProto(&out, arg.asStr().bytes)) return null;
        } else if (Iterator.canIterate(arg)) {
            var iter = Iterator.initBorrowed(arg);
            defer iter.deinit();
            while (iter.next()) |it| {
                defer it.drop();
                const s = RtHelpers.toWebString(it);
                defer allocator.free(s);
                if (!appendProto(&out, s)) return null;
            }
        } else {
            _ = Flow.throwError("TypeError", "WebSocket protocols must be a string or iterable");
            return null;
        }
        const res: []u8 = if (out.items.len == 0) &.{} else out.toOwnedSlice(WebSocketObj.work_alloc) catch @panic("out of memory");
        return res;
    }
    fn create(args: []const V) V {
        if (!use_arc) fail("WebSocket requires ARC");
        defer Builtins.release(args);
        if (args.len < 1) return Flow.throwError("TypeError", "WebSocket constructor requires at least 1 argument");
        const raw = RtHelpers.toWebString(args[0]);
        defer allocator.free(raw);
        const u = UrlBuiltin.parseUrl(raw, null) orelse return throwDom("SyntaxError", "Invalid WebSocket URL", 12);
        defer u.deinit();
        const is_wss = eq(u8, u.protocol, "wss:");
        if ((!eq(u8, u.protocol, "ws:") and !is_wss) or u.hash.len > 0 or u.has_empty_hash or u.hostname.len == 0) return throwDom("SyntaxError", "WebSocket URL must use ws: or wss: without a fragment", 12);
        const req_proto = parseProtocols(Builtins.arg(args, 1)) orelse return .undef;
        const port: u16 = if (u.port.len > 0) std.fmt.parseInt(u16, u.port, 10) catch 0 else if (is_wss) 443 else 80;
        const raw_host = if (u.hostname.len >= 2 and u.hostname[0] == '[' and u.hostname[u.hostname.len - 1] == ']') u.hostname[1 .. u.hostname.len - 1] else u.hostname;
        const host_hdr = u.formatHost();
        defer allocator.free(host_hdr);
        const path_parts = [_][]const u8{ if (u.pathname.len > 0) u.pathname else "/", if (u.search.len > 0) u.search else if (u.has_empty_query) "?" else "" };
        const ws = allocator.create(WebSocketObj) catch @panic("out of memory");
        ws.* = .{ .url = u.formatHref(), .f = .{ .is_tls = is_wss }, .host = RtHelpers.dupeBytes(WebSocketObj.work_alloc, raw_host), .host_header = RtHelpers.dupeBytes(WebSocketObj.work_alloc, host_hdr), .path = std.mem.concat(WebSocketObj.work_alloc, u8, &path_parts) catch @panic("out of memory"), .req_proto = req_proto, .port = port };
        WebSocketRuntime.all_ws.append(allocator, ws) catch @panic("out of memory");
        const ws_v = Collection.makeWebSocket(ws);
        WebSocketRuntime.active_ws.append(allocator, ws_v.read().asCol()) catch @panic("out of memory");
        ws.worker_thread = std.Thread.spawn(.{}, WebSocketObj.workerRun, .{ws}) catch @panic("thread spawn failed");
        return ws_v;
    }
    fn evIndex(name: []const u8) ?usize {
        for (ev_names, 0..) |nm, i| if (eq(u8, name, nm)) return i;
        return null;
    }
    fn onIndex(name: []const u8) ?usize {
        return if (std.mem.startsWith(u8, name, "on")) evIndex(name[2..]) else null;
    }
    fn getProperty(ws: *const WebSocketObj, name: []const u8) V {
        if (eq(u8, name, "url")) return RtHelpers.makeStr(ws.url);
        if (eq(u8, name, "readyState")) return num(@floatFromInt(ws.ready_state));
        if (eq(u8, name, "protocol")) return RtHelpers.makeStr(ws.protocol);
        if (eq(u8, name, "extensions")) return str("");
        if (eq(u8, name, "bufferedAmount")) return num(0);
        if (eq(u8, name, "binaryType")) return str(if (ws.f.binary_type_ab) "arraybuffer" else "blob");
        inline for (.{ "CONNECTING", "OPEN", "CLOSING", "CLOSED" }, 0..) |c_name, i| if (eq(u8, name, c_name)) return num(@floatFromInt(i));
        if (onIndex(name)) |idx| return ws.on_handlers[idx].read();
        for ([_][]const u8{ "send", "close", "addEventListener", "removeEventListener" }) |m| if (eq(u8, name, m)) fail("WebSocket methods require direct calls");
        return .undef;
    }
    fn setProperty(col: *Collection, name: []const u8, val: V) void {
        const ws = col.data.web_socket.?;
        if (eq(u8, name, "binaryType")) {
            if (val.isStr() and (eq(u8, val.asStr().bytes, "blob") or eq(u8, val.asStr().bytes, "arraybuffer"))) ws.f.binary_type_ab = eq(u8, val.asStr().bytes, "arraybuffer");
            return;
        }
        if (onIndex(name)) |idx| {
            ws.on_handlers[idx].replace(if (val.isCall()) val.read() else .nil);
        }
    }
    fn sendOp(ws: *WebSocketObj, args: []const V) V {
        if (ws.ready_state == 0) return throwDom("InvalidStateError", "WebSocket is still in CONNECTING state", 11);
        if (ws.ready_state >= 2) return .undef;
        if (args.len < 1) return Flow.throwError("TypeError", "WebSocket.send requires 1 argument");
        var owned_txt: ?[]u8 = null;
        defer if (owned_txt) |t| allocator.free(t);
        const bin: ?[]const u8 = if (BinaryViews.extractBytes(args[0])) |b| b else if (args[0].isCol() and args[0].asCol().kind == .blob) args[0].asCol().data.blob.?.data else null;
        const payload: []const u8 = bin orelse if (args[0].isStr()) args[0].asStr().bytes else blk: {
            owned_txt = RtHelpers.toWebString(args[0]);
            break :blk owned_txt.?;
        };
        ws.io_mutex.lockUncancelable(global_io);
        defer ws.io_mutex.unlock(global_io);
        if ((ws.tls != null or ws.stream != null) and !ws.stopping.load(.acquire)) ws.sendFrame(if (bin != null) 0x2 else 0x1, payload) catch {
            if (ws.tls) |t| t.shutdownSocket() else if (ws.stream) |s| s.shutdown(global_io, .both) catch {};
        };
        return .undef;
    }
    fn closeOp(ws: *WebSocketObj, args: []const V) V {
        var code: ?u16 = null;
        if (args.len > 0 and !args[0].isUndef()) {
            const tr = @trunc(NumberBuiltin.toNumber(args[0]));
            if (!std.math.isFinite(tr) or (tr != 1000.0 and (tr < 3000.0 or tr > 4999.0))) return throwDom("InvalidAccessError", "Invalid WebSocket close code", 15);
            code = @intFromFloat(tr);
        }
        const reason_owned: ?[]u8 = if (args.len > 1 and !args[1].isUndef()) RtHelpers.toWebString(args[1]) else null;
        defer if (reason_owned) |r| allocator.free(r);
        const reason: []const u8 = reason_owned orelse "";
        if (reason.len > 123) return throwDom("SyntaxError", "WebSocket close reason must be <= 123 UTF-8 bytes", 12);
        if (reason_owned != null and code == null) code = 1000;
        if (ws.ready_state >= 2) return .undef;
        const was_conn = ws.ready_state == 0;
        ws.ready_state = 2;
        if (was_conn) {
            ws.requestStop();
            return .undef;
        }
        var buf: [125]u8 = undefined;
        if (code) |c| {
            std.mem.writeInt(u16, buf[0..2], c, .big);
            @memcpy(buf[2..][0..reason.len], reason);
        }
        ws.sendCloseLocked(if (code != null) buf[0 .. 2 + reason.len] else &.{}, false);
        return .undef;
    }
    fn listenerOp(comptime is_add: bool, base: V, args: []const V) V {
        if (args.len < 2) return Flow.throwError("TypeError", "WebSocket listener method requires at least 2 arguments");
        if (args[1].isNil() or args[1].isUndef()) return .undef;
        if (!args[1].isCall()) return Flow.throwError("TypeError", "WebSocket listener must be a function");
        const ev_type = RtHelpers.toWebString(args[0]);
        defer allocator.free(ev_type);
        const idx = evIndex(ev_type) orelse return .undef;
        const ws = base.asCol().data.web_socket.?;
        if (comptime is_add) {
            const opt = Builtins.arg(args, 2);
            if (WebEventsBuiltin.isOptionSignalAborted(opt)) return .undef;
            for (ws.listeners[idx].items.items) |it| if (V.same(it.cb, args[1])) return .undef;
            ws.listeners[idx].add(args[1], WebEventsBuiltin.parseOnceOption(opt));
        } else ws.listeners[idx].remove(args[1]);
        return .undef;
    }
    fn method(comptime name: []const u8, base: V, args: []const V) V {
        const ws = base.asCol().data.web_socket.?;
        if (comptime eq(u8, name, "send")) return sendOp(ws, args);
        if (comptime eq(u8, name, "close")) return closeOp(ws, args);
        if (comptime eq(u8, name, "addEventListener")) return listenerOp(true, base, args);
        if (comptime eq(u8, name, "removeEventListener")) return listenerOp(false, base, args);
        fail("unsupported WebSocket method");
    }
};
