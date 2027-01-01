// Native WebSocket event-loop runtime and JS built-in methods.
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
const NodeEvents = _zls.NodeEvents;
const NumberBuiltin = _zls.NumberBuiltin;
const RtHelpers = _zls.RtHelpers;
const UrlBuiltin = _zls.UrlBuiltin;
const V = _zls.V;
const WebEventsBuiltin = _zls.WebEventsBuiltin;
const WebSocketObj = _zls.WebSocketObj;
const boolean = _zls.boolean;
const fail = _zls.fail;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var global_io: std.Io = undefined;
var pending: ?V = null;
// @jex-zls:end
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
                const data_v = if (ev.kind == .message_text)
                    BufferBuiltin.decodeBytes(ev.data, .utf8)
                else if (ws.f.binary_type_ab)
                    Collection.makeArrayBuffer(ArrayBufferObj.wrap(ByteStorage.adopt(allocator.dupe(
                        u8,
                        ev.data,
                    ) catch @panic("out of memory"))))
                else blk: {
                    const b = allocator.create(BlobObj) catch @panic("out of memory");
                    b.* =
                        .{
                            .data = BlobObj.dupeBytes(ev.data),
                            .mime = &.{},
                            .is_file = false,
                            .name = &.{},
                            .last_modified = 0,
                        };
                    break :blk Collection.makeBlob(b);
                };
                emitObj(ws, 1, &.{ str("type"), str("message"), str("data"), data_v });
            },
            .err => emitObj(ws, 2, &.{ str("type"), str("error"), str("message"), RtHelpers.makeStr(ev.data) }),
            .close => {
                ws.ready_state = 3;
                emitObj(
                    ws,
                    3,
                    &.{
                        str("type"),
                        str("close"),
                        str("code"),
                        num(@floatFromInt(ev.code)),
                        str("reason"),
                        RtHelpers.makeStr(ev.data),
                        str("wasClean"),
                        boolean(ev.was_clean),
                    },
                );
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
            if (std.mem.indexOfScalar(*Collection, active_ws.items, ws_col)) |i| {
                active_ws.orderedRemove(i).drop();
            }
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
        for (p) |c| if (c <= 0x20 or c >= 0x7F or std.mem.indexOfScalar(
            u8,
            "()<>@,;:\\\"/[]?={}",
            c,
        ) != null) {
            valid = false;
        };
        if (!valid or WebSocketObj.hasToken(out.items, p, false)) {
            _ = throwDom("SyntaxError", "Invalid or duplicate WebSocket subprotocol", 12);
            return false;
        }

        if (out.items.len > 0) {
            out.appendSlice(WebSocketObj.work_alloc, ", ") catch @panic("out of memory");
        }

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

        const res: []u8 = if (out.items.len == 0)
            &.{}
        else
            out.toOwnedSlice(WebSocketObj.work_alloc) catch @panic("out of memory");
        return res;
    }

    fn create(args: []const V) V {
        if (!use_arc) fail("WebSocket requires ARC");
        defer Builtins.release(args);
        if (args.len < 1) {
            return Flow.throwError("TypeError", "WebSocket constructor requires at least 1 argument");
        }

        const raw = RtHelpers.toWebString(args[0]);
        defer allocator.free(raw);
        const u = UrlBuiltin.parseUrl(raw, null) orelse return throwDom(
            "SyntaxError",
            "Invalid WebSocket URL",
            12,
        );
        defer u.deinit();
        const is_wss = eq(u8, u.protocol, "wss:");
        if ((!eq(u8, u.protocol, "ws:") and !is_wss) or u.hash.len > 0 or u.has_empty_hash or
            u.hostname.len == 0)
        {
            return throwDom("SyntaxError", "WebSocket URL must use ws: or wss: without a fragment", 12);
        }

        const req_proto = parseProtocols(Builtins.arg(args, 1)) orelse return .undef;
        const port: u16 = if (u.port.len > 0)
            std.fmt.parseInt(u16, u.port, 10) catch 0
        else if (is_wss)
            443
        else
            80;
        const raw_host =
            if (u.hostname.len >= 2 and u.hostname[0] == '[' and u.hostname[u.hostname.len - 1] == ']')
                u.hostname[1 .. u.hostname.len - 1]
            else
                u.hostname;
        const host_hdr = u.formatHost();
        defer allocator.free(host_hdr);
        const path_parts = [_][]const u8{ if (u.pathname.len > 0)
            u.pathname
        else
            "/", if (u.search.len > 0)
            u.search
        else if (u.has_empty_query)
            "?"
        else
            "" };
        const ws = allocator.create(WebSocketObj) catch @panic("out of memory");
        ws.* = .{ .url = u.formatHref(), .f = .{ .is_tls = is_wss }, .host = RtHelpers.dupeBytes(
            WebSocketObj.work_alloc,
            raw_host,
        ), .host_header = RtHelpers.dupeBytes(WebSocketObj.work_alloc, host_hdr), .path = std.mem.concat(
            WebSocketObj.work_alloc,
            u8,
            &path_parts,
        ) catch @panic("out of memory"), .req_proto = req_proto, .port = port };
        WebSocketRuntime.all_ws.append(allocator, ws) catch @panic("out of memory");
        const ws_v = Collection.makeWebSocket(ws);
        WebSocketRuntime.active_ws.append(allocator, ws_v.read().asCol()) catch @panic("out of memory");
        ws.worker_thread = std.Thread.spawn(
            .{},
            WebSocketObj.workerRun,
            .{ws},
        ) catch @panic("thread spawn failed");
        return ws_v;
    }

    fn evIndex(name: []const u8) ?usize {
        for (ev_names, 0..) |nm, i| if (eq(u8, name, nm)) return i;
        return null;
    }

    fn onIndex(name: []const u8) ?usize {
        return if (std.mem.startsWith(u8, name, "on"))
            evIndex(name[2..])
        else
            null;
    }

    fn getProperty(ws: *const WebSocketObj, name: []const u8) V {
        if (eq(u8, name, "url")) return RtHelpers.makeStr(ws.url);
        if (eq(u8, name, "readyState")) return num(@floatFromInt(ws.ready_state));
        if (eq(u8, name, "protocol")) return RtHelpers.makeStr(ws.protocol);
        if (eq(u8, name, "extensions")) return str("");
        if (eq(u8, name, "bufferedAmount")) return num(0);
        if (eq(u8, name, "binaryType")) {
            return str(if (ws.f.binary_type_ab) "arraybuffer" else "blob");
        }

        inline for (.{ "CONNECTING", "OPEN", "CLOSING", "CLOSED" }, 0..) |c_name, i| if (eq(
            u8,
            name,
            c_name,
        )) return num(@floatFromInt(i));
        if (onIndex(name)) |idx| return ws.on_handlers[idx].read();
        for (
            [_][]const u8{ "send", "close", "addEventListener", "removeEventListener" },
        ) |m| if (eq(u8, name, m)) fail("WebSocket methods require direct calls");
        return .undef;
    }

    fn setProperty(col: *Collection, name: []const u8, val: V) void {
        const ws = col.data.web_socket.?;
        if (eq(u8, name, "binaryType")) {
            if (val.isStr() and (eq(u8, val.asStr().bytes, "blob") or eq(
                u8,
                val.asStr().bytes,
                "arraybuffer",
            ))) {
                ws.f.binary_type_ab = eq(u8, val.asStr().bytes, "arraybuffer");
            }

            return;
        }

        if (onIndex(name)) |idx| {
            ws.on_handlers[idx].replace(if (val.isCall()) val.read() else .nil);
        }
    }

    fn sendOp(ws: *WebSocketObj, args: []const V) V {
        if (ws.ready_state == 0) {
            return throwDom("InvalidStateError", "WebSocket is still in CONNECTING state", 11);
        }

        if (ws.ready_state >= 2) return .undef;
        if (args.len < 1) return Flow.throwError("TypeError", "WebSocket.send requires 1 argument");
        var owned_txt: ?[]u8 = null;
        defer if (owned_txt) |t| allocator.free(t);
        const bin: ?[]const u8 = if (BinaryViews.extractBytes(args[0])) |b|
            b
        else if (args[0].isCol() and args[0].asCol().kind == .blob)
            args[0].asCol().data.blob.?.data
        else
            null;
        const payload: []const u8 = bin orelse if (args[0].isStr())
            args[0].asStr().bytes
        else blk: {
            owned_txt = RtHelpers.toWebString(args[0]);
            break :blk owned_txt.?;
        };
        ws.io_mutex.lockUncancelable(global_io);
        defer ws.io_mutex.unlock(global_io);
        if ((ws.tls != null or ws.stream != null) and !ws.stopping.load(.acquire))
            ws.sendFrame(if (bin != null)
                0x2
            else
                0x1, payload) catch {
                if (ws.tls) |t| {
                    t.shutdownSocket();
                } else if (ws.stream) |s| s.shutdown(global_io, .both) catch {};
            };
        return .undef;
    }

    fn closeOp(ws: *WebSocketObj, args: []const V) V {
        var code: ?u16 = null;
        if (args.len > 0 and !args[0].isUndef()) {
            const tr = @trunc(NumberBuiltin.toNumber(args[0]));
            if (!std.math.isFinite(tr) or (tr != 1000.0 and (tr < 3000.0 or tr > 4999.0))) {
                return throwDom("InvalidAccessError", "Invalid WebSocket close code", 15);
            }

            code = @intFromFloat(tr);
        }

        const reason_owned: ?[]u8 = if (args.len > 1 and !args[1].isUndef())
            RtHelpers.toWebString(args[1])
        else
            null;
        defer if (reason_owned) |r| allocator.free(r);
        const reason: []const u8 = reason_owned orelse "";
        if (reason.len > 123) {
            return throwDom("SyntaxError", "WebSocket close reason must be <= 123 UTF-8 bytes", 12);
        }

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

        ws.sendCloseLocked(if (code != null)
            buf[0 .. 2 + reason.len]
        else
            &.{}, false);
        return .undef;
    }

    fn listenerOp(comptime is_add: bool, base: V, args: []const V) V {
        if (args.len < 2) {
            return Flow.throwError("TypeError", "WebSocket listener method requires at least 2 arguments");
        }

        if (args[1].isNil() or args[1].isUndef()) return .undef;
        if (!args[1].isCall()) {
            return Flow.throwError("TypeError", "WebSocket listener must be a function");
        }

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
