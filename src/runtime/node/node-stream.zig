// Native node:stream core object model, constructors, EventEmitter ops, and readable/pipe helpers.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const BinaryViews = _zls.BinaryViews;
const BufferBuiltin = _zls.BufferBuiltin;
const BufferEncoding = _zls.BufferEncoding;
const Builtins = _zls.Builtins;
const Callable = _zls.Callable;
const Collection = _zls.Collection;
const Flow = _zls.Flow;
const Iterator = _zls.Iterator;
const NodeStreamIo = _zls.NodeStreamIo;
const NodeStreamOps = _zls.NodeStreamOps;
const NumberBuiltin = _zls.NumberBuiltin;
const RtHelpers = _zls.RtHelpers;
const StreamBp = _zls.StreamBp;
const StreamRuntime = _zls.StreamRuntime;
const StreamWebInterop = _zls.StreamWebInterop;
const V = _zls.V;
const boolean = _zls.boolean;
const fail = _zls.fail;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var pending: ?V = null;
// @jex-zls:end
pub const NodeStreamObj = struct {
    const Role = enum { readable, writable, duplex, transform, passthrough };
    const Listener = struct { ev: []u8, cb: V, once: bool };
    const WriteReq = struct { chunk: V, enc: BufferEncoding, cb: ?V, size: usize = 0 };

    role: Role,
    object_mode: bool = false,
    readable_object_mode: bool = false,
    writable_object_mode: bool = false,
    encoding: ?BufferEncoding = null,
    emit_close: bool = true,
    read_queue: std.ArrayList(V) = .empty,
    write_queue: std.ArrayList(WriteReq) = .empty,
    cork_queue: std.ArrayList(WriteReq) = .empty,
    corked: u32 = 0,
    readable_hwm: usize = 16384,
    writable_hwm: usize = 16384,
    in_flight_size: usize = 0,
    need_drain: bool = false,
    drain_scheduled: bool = false,
    pipe_paused: bool = false,
    pipe_drain_wait: usize = 0,
    read_hook: V = .undef,
    write_hook: V = .undef,
    writev_hook: V = .undef,
    final_hook: V = .undef,
    transform_hook: V = .undef,
    flush_hook: V = .undef,
    flowing: bool = false,
    paused: bool = false,
    push_eof: bool = false,
    readable_ended: bool = false,
    end_emitted: bool = false,
    in_read: bool = false,
    read_scheduled: bool = false,
    writable_ended: bool = false,
    writable_finished: bool = false,
    finish_emitted: bool = false,
    finalizing: bool = false,
    in_write_pump: bool = false,
    pending_writes: usize = 0,
    destroyed: bool = false,
    closed: bool = false,
    close_scheduled: bool = false,
    errored: V = .undef,
    pipe_dests: std.ArrayList(*Collection) = .empty,
    pipe_end_flags: std.ArrayList(bool) = .empty,
    listeners: std.ArrayList(Listener) = .empty,

    fn isReadable(self: *const NodeStreamObj) bool {
        return self.role != .writable;
    }
    fn isWritable(self: *const NodeStreamObj) bool {
        return self.role != .readable;
    }
    fn matchesRole(self: *const NodeStreamObj, target: Role) bool {
        return switch (target) {
            .readable => self.role != .writable,
            .writable => self.role != .readable,
            .duplex => self.role == .duplex or self.role == .transform or self.role == .passthrough,
            .transform => self.role == .transform or self.role == .passthrough,
            .passthrough => self.role == .passthrough,
        };
    }
    fn dropWriteReqs(list: *std.ArrayList(WriteReq)) void {
        var saved = list.*;
        list.* = .empty;
        for (saved.items) |req| {
            req.chunk.drop();
            if (req.cb) |cb| cb.drop();
        }
        saved.deinit(allocator);
    }
    fn reachesWriteReqs(reqs: []const WriteReq, target: *Collection) bool {
        for (reqs) |req| {
            if (req.chunk.storage()) |n| if (n.reaches(target)) return true;
            if (req.cb) |cb| if (cb.storage()) |n| if (n.reaches(target)) return true;
        }
        return false;
    }
    fn dropPendingData(self: *NodeStreamObj) void {
        var saved_read = self.read_queue;
        var saved_pipes = self.pipe_dests;
        self.read_queue = .empty;
        self.pipe_dests = .empty;
        self.pipe_end_flags.deinit(allocator);
        self.pipe_end_flags = .empty;
        RtHelpers.dropList(&saved_read);
        dropWriteReqs(&self.write_queue);
        dropWriteReqs(&self.cork_queue);
        for (saved_pipes.items) |dest| dest.drop();
        saved_pipes.deinit(allocator);
    }
    fn dropListeners(list: *std.ArrayList(Listener)) void {
        var saved = list.*;
        list.* = .empty;
        for (saved.items) |item| {
            allocator.free(item.ev);
            item.cb.drop();
        }
        saved.deinit(allocator);
    }
    fn clearListenersAndHooks(self: *NodeStreamObj) void {
        const hooks = [_]V{ self.read_hook, self.write_hook, self.writev_hook, self.final_hook, self.transform_hook, self.flush_hook };
        inline for (.{ &self.read_hook, &self.write_hook, &self.writev_hook, &self.final_hook, &self.transform_hook, &self.flush_hook }) |p| p.* = .undef;
        self.dropPendingData();
        dropListeners(&self.listeners);
        for (hooks) |h| h.drop();
    }
    fn clearCallbacks(self: *NodeStreamObj) void {
        const err_v = self.errored;
        self.errored = .undef;
        self.clearListenersAndHooks();
        err_v.drop();
    }
    fn deinit(self: *NodeStreamObj) void {
        if (std.mem.indexOfScalar(*NodeStreamObj, StreamRuntime.all_streams.items, self)) |idx| _ = StreamRuntime.all_streams.swapRemove(idx);
        StreamBp.onStreamClosed(self);
        self.clearCallbacks();
        allocator.destroy(self);
    }
    fn reaches(self: *const NodeStreamObj, target: *Collection) bool {
        const singles = [_]V{ self.errored, self.read_hook, self.write_hook, self.writev_hook, self.final_hook, self.transform_hook, self.flush_hook };
        if (RtHelpers.reachesLists(.{ singles[0..], self.read_queue.items }, target)) return true;
        if (reachesWriteReqs(self.write_queue.items, target) or reachesWriteReqs(self.cork_queue.items, target)) return true;
        for (self.pipe_dests.items) |dest| if (dest.kind != .http_server_res and dest.reaches(target)) return true;
        for (self.listeners.items) |item| if (item.cb.storage()) |n| if (n.reaches(target)) return true;
        return false;
    }
    fn insertListener(self: *NodeStreamObj, ev_name: []const u8, cb: V, once: bool, prepend: bool) void {
        const item = Listener{ .ev = allocator.dupe(u8, ev_name) catch @panic("out of memory"), .cb = cb.read(), .once = once };
        if (prepend) self.listeners.insert(allocator, 0, item) catch @panic("out of memory") else self.listeners.append(allocator, item) catch @panic("out of memory");
    }
    fn addListener(self: *NodeStreamObj, ev_name: []const u8, cb: V, once: bool) void {
        self.insertListener(ev_name, cb, once, false);
    }
    fn dropListenerAt(self: *NodeStreamObj, idx: usize) void {
        const rem = self.listeners.orderedRemove(idx);
        allocator.free(rem.ev);
        rem.cb.drop();
    }
    fn removeListener(self: *NodeStreamObj, ev_name: []const u8, cb: V) void {
        var i = self.listeners.items.len;
        while (i > 0) {
            i -= 1;
            const item = self.listeners.items[i];
            if (std.mem.eql(u8, item.ev, ev_name) and V.same(item.cb, cb)) return self.dropListenerAt(i);
        }
    }
    fn removeAll(self: *NodeStreamObj, ev_opt: ?[]const u8) void {
        if (ev_opt) |ev_name| {
            var i: usize = 0;
            while (i < self.listeners.items.len) {
                if (std.mem.eql(u8, self.listeners.items[i].ev, ev_name)) {
                    self.dropListenerAt(i);
                } else {
                    i += 1;
                }
            }
            return;
        }
        dropListeners(&self.listeners);
    }
    fn hasListener(self: *const NodeStreamObj, ev_name: []const u8) bool {
        for (self.listeners.items) |item| if (std.mem.eql(u8, item.ev, ev_name)) return true;
        return false;
    }
};

pub const NodeStream = struct {
    const eq = std.mem.eql;
    const ChunkBuf = struct { val: V, enc: BufferEncoding };

    fn makeCodeError(name: []const u8, code: []const u8, msg: []const u8) V {
        const value = Collection.make(false, &.{ str("name"), str(name), str("message"), str(msg), str("code"), str(code) });
        value.asCol().is_error = true;
        return value;
    }
    fn optBool(opt: V, key: []const u8, fallback: bool) bool {
        if (!opt.isCol() or opt.asCol().kind != .object) return fallback;
        if (opt.asCol().lookup(key)) |sl| if (!sl.*.isUndef()) return sl.truthy();
        return fallback;
    }
    fn encName(enc: BufferEncoding) []const u8 {
        return switch (enc) {
            .utf8 => "utf8",
            .ascii => "ascii",
            .latin1 => "latin1",
            .hex => "hex",
            .base64 => "base64",
            .base64url => "base64url",
            .utf16le => "utf16le",
        };
    }
    fn callHook(cb: Callable, receiver_col: *Collection, owned_args: []const V) V {
        return cb.code(.{ .receiver = .{ .collection = receiver_col }, .args = owned_args, .env = if (cb.env) |e| e.items else &.{} });
    }
    fn formatOutChunk(s: *const NodeStreamObj, chunk: V) V {
        if (s.encoding) |enc| if (chunk.isCol() and chunk.asCol().kind == .bytes) {
            const decoded = BufferBuiltin.decodeBytes(chunk.asCol().data.bytes.?.slice(), enc);
            chunk.drop();
            return decoded;
        };
        return chunk;
    }
    fn toBufferChunk(chunk: V, enc_arg: V) ?ChunkBuf {
        if (chunk.isStr()) {
            const enc = BufferBuiltin.parseEncoding(enc_arg) orelse {
                _ = RtHelpers.throwCodeError("TypeError", "ERR_UNKNOWN_ENCODING", "Unknown encoding");
                return null;
            };
            return .{ .val = BufferBuiltin.makeFromRaw(BufferBuiltin.encodeString(chunk.asStr().bytes, enc), true), .enc = enc };
        }
        if (BinaryViews.extractBytes(chunk)) |raw| {
            const enc: BufferEncoding = if (enc_arg.isUndef() or enc_arg.isNil()) .utf8 else (BufferBuiltin.parseEncoding(enc_arg) orelse {
                _ = RtHelpers.throwCodeError("TypeError", "ERR_UNKNOWN_ENCODING", "Unknown encoding");
                return null;
            });
            return .{ .val = BufferBuiltin.makeFromRaw(allocator.dupe(u8, raw) catch @panic("out of memory"), true), .enc = enc };
        }
        _ = RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"chunk\" argument must be of type string or an instance of Buffer or Uint8Array");
        return null;
    }
    fn applyOptions(s: *NodeStreamObj, opt: V, default_om: bool) bool {
        const om = optBool(opt, "objectMode", default_om);
        s.object_mode = om;
        s.readable_object_mode = optBool(opt, "readableObjectMode", om);
        s.writable_object_mode = optBool(opt, "writableObjectMode", om);
        if (s.role == .readable) s.object_mode = s.readable_object_mode;
        if (s.role == .writable) s.object_mode = s.writable_object_mode;
        s.emit_close = optBool(opt, "emitClose", true);
        if (!StreamBp.applyNodeHwmOptions(s, opt)) return false;
        if (!opt.isCol() or opt.asCol().kind != .object) return true;
        const obj = opt.asCol();
        if (obj.lookup("encoding")) |sl| if (!sl.*.isUndef() and !sl.*.isNil()) {
            s.encoding = BufferBuiltin.parseEncoding(sl.*) orelse {
                _ = RtHelpers.throwCodeError("TypeError", "ERR_UNKNOWN_ENCODING", "Unknown encoding");
                return false;
            };
        };
        inline for (.{ .{ "read", &s.read_hook }, .{ "write", &s.write_hook }, .{ "writev", &s.writev_hook }, .{ "final", &s.final_hook }, .{ "transform", &s.transform_hook }, .{ "flush", &s.flush_hook } }) |pair| {
            if (obj.lookup(pair[0])) |sl| if (sl.*.isCall()) {
                pair[1].* = sl.read();
            };
        }
        return true;
    }
    fn create(comptime role: NodeStreamObj.Role, args: []const V) V {
        if (!use_arc) fail("node:stream requires ARC");
        defer Builtins.release(args);
        const s = allocator.create(NodeStreamObj) catch @panic("out of memory");
        s.* = .{ .role = role };
        if (!applyOptions(s, Builtins.arg(args, 0), false)) {
            s.clearCallbacks();
            allocator.destroy(s);
            return .undef;
        }
        StreamRuntime.all_streams.append(allocator, s) catch @panic("out of memory");
        return Collection.makeNodeStream(s);
    }
    fn readableFrom(args: []const V) V {
        if (!use_arc) fail("node:stream requires ARC");
        defer Builtins.release(args);
        const src = Builtins.arg(args, 0);
        if (StreamWebInterop.isAsyncIterable(src)) return StreamWebInterop.readableFromAsyncOpts(src, Builtins.arg(args, 1), true);
        if (!Iterator.canIterate(src)) return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"iterable\" argument must be an instance of Iterable");
        const s = allocator.create(NodeStreamObj) catch @panic("out of memory");
        s.* = .{ .role = .readable };
        if (!applyOptions(s, Builtins.arg(args, 1), true)) {
            s.clearCallbacks();
            allocator.destroy(s);
            return .undef;
        }
        var iter = Iterator.initBorrowed(src);
        defer iter.deinit();
        while (iter.next()) |item| {
            if (item.isNil()) {
                item.drop();
                break;
            }
            if (s.readable_object_mode) {
                s.read_queue.append(allocator, item) catch @panic("out of memory");
            } else {
                const conv = toBufferChunk(item, .undef) orelse {
                    item.drop();
                    s.clearCallbacks();
                    allocator.destroy(s);
                    return .undef;
                };
                item.drop();
                if (conv.val.asCol().data.bytes.?.len == 0) conv.val.drop() else s.read_queue.append(allocator, conv.val) catch @panic("out of memory");
            }
        }
        s.push_eof = true;
        StreamRuntime.all_streams.append(allocator, s) catch @panic("out of memory");
        return Collection.makeNodeStream(s);
    }
    fn callListener(cb: Callable, receiver: V, borrowed: []const V) V {
        if (borrowed.len <= 16) {
            var call_args: [16]V = undefined;
            for (borrowed, 0..) |v, i| call_args[i] = v.read();
            return cb.callWithReceiver(receiver, call_args[0..borrowed.len]);
        }
        const call_args = allocator.alloc(V, borrowed.len) catch @panic("out of memory");
        defer allocator.free(call_args);
        for (borrowed, 0..) |v, i| call_args[i] = v.read();
        return cb.callWithReceiver(receiver, call_args);
    }
    fn emitInternal(col: *Collection, ev_name: []const u8, borrowed_args: []const V) bool {
        const guard = col.read();
        defer guard.drop();
        const s = col.data.node_stream.?;
        var snap: std.ArrayList(V) = .empty;
        defer snap.deinit(allocator);
        var i: usize = 0;
        while (i < s.listeners.items.len) {
            const item = s.listeners.items[i];
            if (eq(u8, item.ev, ev_name)) {
                snap.append(allocator, item.cb.read()) catch @panic("out of memory");
                if (item.once) s.dropListenerAt(i) else {
                    i += 1;
                }
            } else {
                i += 1;
            }
        }
        if (snap.items.len == 0) {
            if (eq(u8, ev_name, "error")) {
                pending = if (borrowed_args.len > 0 and !borrowed_args[0].isUndef()) borrowed_args[0].read() else Flow.makeNamedError("Error", str("Unhandled error"));
            }
            return false;
        }
        const recv = V{ .collection = col };
        for (snap.items) |cb| {
            if (pending == null) callListener(cb.asCall(), recv, borrowed_args).drop();
            cb.drop();
        }
        return true;
    }
    fn listenerOp(comptime name: []const u8, base: V, args: []const V) V {
        if (comptime eq(u8, name, "emit")) {
            const ev_name = RtHelpers.toWebString(Builtins.arg(args, 0));
            defer allocator.free(ev_name);
            return boolean(emitInternal(base.asCol(), ev_name, if (args.len > 1) args[1..] else &.{}));
        }
        const s = base.asCol().data.node_stream.?;
        const is_add = comptime eq(u8, name, "on") or eq(u8, name, "addListener") or eq(u8, name, "once") or eq(u8, name, "prependListener") or eq(u8, name, "prependOnceListener");
        const is_rm = comptime eq(u8, name, "off") or eq(u8, name, "removeListener");
        if (comptime is_add or is_rm) {
            const cb = Builtins.arg(args, 1);
            if (!cb.isCall()) return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"listener\" argument must be of type function");
            const ev_name = RtHelpers.toWebString(Builtins.arg(args, 0));
            defer allocator.free(ev_name);
            if (comptime is_add) {
                const is_once = comptime eq(u8, name, "once") or eq(u8, name, "prependOnceListener");
                const is_prep = comptime eq(u8, name, "prependListener") or eq(u8, name, "prependOnceListener");
                s.insertListener(ev_name, cb, is_once, is_prep);
                if (eq(u8, ev_name, "data") and s.isReadable() and !s.destroyed) {
                    s.flowing = true;
                    s.paused = false;
                    scheduleDrain(base.asCol());
                }
            } else s.removeListener(ev_name, cb);
            return base.read();
        }
        if (comptime eq(u8, name, "removeAllListeners")) {
            if (args.len == 0 or args[0].isUndef()) s.removeAll(null) else {
                const ev_name = RtHelpers.toWebString(args[0]);
                defer allocator.free(ev_name);
                s.removeAll(ev_name);
            }
            return base.read();
        }
        if (comptime eq(u8, name, "eventNames")) {
            var out: std.ArrayList(V) = .empty;
            defer out.deinit(allocator);
            for (s.listeners.items) |item| {
                var seen = false;
                for (out.items) |ex| if (eq(u8, ex.asStr().bytes, item.ev)) {
                    seen = true;
                    break;
                };
                if (!seen) out.append(allocator, RtHelpers.makeStr(item.ev)) catch @panic("out of memory");
            }
            return Collection.make(true, out.items);
        }
        const ev_name = RtHelpers.toWebString(Builtins.arg(args, 0));
        defer allocator.free(ev_name);
        if (comptime eq(u8, name, "listeners") or eq(u8, name, "rawListeners")) {
            var out: std.ArrayList(V) = .empty;
            defer out.deinit(allocator);
            for (s.listeners.items) |item| if (eq(u8, item.ev, ev_name)) out.append(allocator, item.cb.read()) catch @panic("out of memory");
            return Collection.make(true, out.items);
        }
        const filter_cb = if (args.len > 1 and args[1].isCall()) args[1] else null;
        var count: usize = 0;
        for (s.listeners.items) |item| if (eq(u8, item.ev, ev_name) and (filter_cb == null or V.same(item.cb, filter_cb.?))) {
            count += 1;
        };
        return Builtins.size(count);
    }
    fn pushInternal(col: *Collection, chunk: V, enc_arg: V) V {
        const s = col.data.node_stream.?;
        if (!s.isReadable()) return Flow.throwError("TypeError", "Stream is not readable");
        if (s.destroyed) return boolean(false);
        if (chunk.isNil() or chunk.isUndef()) {
            s.push_eof = true;
            if (s.flowing and !s.paused and !s.pipe_paused and !s.end_emitted) scheduleDrain(col);
            return boolean(false);
        }
        if (s.push_eof) return RtHelpers.throwCodeError("Error", "ERR_STREAM_PUSH_AFTER_EOF", "stream.push() after EOF");
        if (s.readable_object_mode) {
            s.read_queue.append(allocator, chunk.read()) catch @panic("out of memory");
        } else {
            const conv = toBufferChunk(chunk, enc_arg) orelse return .undef;
            if (conv.val.asCol().data.bytes.?.len == 0) {
                conv.val.drop();
                return boolean(StreamBp.readableBufferedLen(s) < s.readable_hwm);
            }
            s.read_queue.append(allocator, conv.val) catch @panic("out of memory");
        }
        if (s.flowing and !s.paused and !s.pipe_paused) scheduleDrain(col);
        return boolean(StreamBp.readableBufferedLen(s) < s.readable_hwm);
    }
    fn readSizedBytes(s: *NodeStreamObj, want: usize) ?V {
        var total: usize = 0;
        for (s.read_queue.items) |item| if (item.isCol() and item.asCol().kind == .bytes) {
            total += item.asCol().data.bytes.?.len;
        };
        if (total == 0 or (total < want and !s.push_eof)) return null;
        const take = @min(want, total);
        const out = allocator.alloc(u8, take) catch @panic("out of memory");
        var copied: usize = 0;
        while (copied < take and s.read_queue.items.len > 0) {
            const slice = s.read_queue.items[0].asCol().data.bytes.?.slice();
            const need = take - copied;
            if (slice.len <= need) {
                @memcpy(out[copied..][0..slice.len], slice);
                copied += slice.len;
                s.read_queue.orderedRemove(0).drop();
            } else {
                @memcpy(out[copied..][0..need], slice[0..need]);
                copied += need;
                s.read_queue.items[0].replace(BufferBuiltin.makeFromRaw(allocator.dupe(u8, slice[need..]) catch @panic("out of memory"), true));
            }
        }
        return formatOutChunk(s, BufferBuiltin.makeFromRaw(out, true));
    }
    fn readOp(col: *Collection, args: []const V) V {
        const s = col.data.node_stream.?;
        if (!s.isReadable()) return Flow.throwError("TypeError", "Stream is not readable");
        if (s.destroyed) return .nil;
        if (s.read_queue.items.len == 0 and !s.push_eof and s.read_hook.isCall() and !s.in_read) {
            s.in_read = true;
            defer s.in_read = false;
            callHook(s.read_hook.asCall(), col, &.{Builtins.size(s.readable_hwm)}).drop();
            if (pending != null) return .undef;
        }
        const sz_arg = Builtins.arg(args, 0);
        if (!s.readable_object_mode) {
            if (!sz_arg.isUndef() and !sz_arg.isNil()) {
                const raw = NumberBuiltin.toNumber(sz_arg);
                if (!std.math.isFinite(raw) or raw < 0) return RtHelpers.throwCodeError("RangeError", "ERR_OUT_OF_RANGE", "Invalid read size");
                const want: usize = @intFromFloat(@trunc(raw));
                if (want == 0) return .nil;
                if (readSizedBytes(s, want)) |res| return res;
            } else if (s.read_queue.items.len > 0) {
                var total: usize = 0;
                for (s.read_queue.items) |item| if (item.isCol() and item.asCol().kind == .bytes) {
                    total += item.asCol().data.bytes.?.len;
                };
                if (total > 0) if (readSizedBytes(s, total)) |res| return res;
            }
        } else if (s.read_queue.items.len > 0) return formatOutChunk(s, s.read_queue.orderedRemove(0));
        if (s.read_queue.items.len == 0 and s.push_eof and !s.end_emitted) StreamRuntime.scheduleCol(.end_readable, col);
        return .nil;
    }
    fn pipeOp(base: V, args: []const V) V {
        const s = base.asCol().data.node_stream.?;
        if (!s.isReadable()) return Flow.throwError("TypeError", "Stream is not readable");
        const dest = Builtins.arg(args, 0);
        if (!NodeStreamIo.isPipeDest(dest)) {
            return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"dest\" argument must be a writable stream");
        }
        NodeStreamOps.pipeInternal(base.asCol(), dest.asCol(), optBool(Builtins.arg(args, 1), "end", true));
        return if (pending != null) .undef else dest.read();
    }
    fn unpipeOp(base: V, args: []const V) V {
        const s = base.asCol().data.node_stream.?;
        const target = Builtins.arg(args, 0);
        if (target.isUndef()) {
            var saved = s.pipe_dests;
            s.pipe_dests = .empty;
            s.pipe_end_flags.deinit(allocator);
            s.pipe_end_flags = .empty;
            for (saved.items) |dest| {
                NodeStreamIo.pipeEmitDest(dest, "unpipe", base.asCol());
                dest.drop();
            }
            saved.deinit(allocator);
            StreamBp.cancelPipeWaiters(s, null);
        } else if (target.isCol()) {
            var i: usize = 0;
            while (i < s.pipe_dests.items.len) {
                if (s.pipe_dests.items[i].id == target.asCol().id) {
                    const dest = s.pipe_dests.orderedRemove(i);
                    if (i < s.pipe_end_flags.items.len) _ = s.pipe_end_flags.orderedRemove(i);
                    NodeStreamIo.pipeEmitDest(dest, "unpipe", base.asCol());
                    if (dest.kind == .node_stream) StreamBp.cancelPipeWaiters(s, dest.data.node_stream.?);
                    dest.drop();
                } else {
                    i += 1;
                }
            }
        }
        if (s.pipe_dests.items.len == 0 and !s.hasListener("data")) s.flowing = false;
        return base.read();
    }
    fn getProperty(s: *const NodeStreamObj, name: []const u8) V {
        if (eq(u8, name, "readable")) return boolean(s.isReadable() and !s.destroyed and !s.readable_ended);
        if (eq(u8, name, "readableEnded")) return boolean(s.readable_ended);
        if (eq(u8, name, "readableFlowing")) return if (s.flowing) boolean(true) else if (s.paused) boolean(false) else .nil;
        if (eq(u8, name, "readableObjectMode")) return boolean(s.readable_object_mode);
        if (eq(u8, name, "readableLength")) return Builtins.size(StreamBp.readableBufferedLen(s));
        if (eq(u8, name, "readableHighWaterMark")) return Builtins.size(s.readable_hwm);
        if (eq(u8, name, "writable")) return boolean(s.isWritable() and !s.destroyed and !s.writable_ended);
        if (eq(u8, name, "writableEnded")) return boolean(s.writable_ended);
        if (eq(u8, name, "writableFinished")) return boolean(s.writable_finished);
        if (eq(u8, name, "writableObjectMode")) return boolean(s.writable_object_mode);
        if (eq(u8, name, "writableCorked")) return num(@floatFromInt(s.corked));
        if (eq(u8, name, "writableLength")) return Builtins.size(StreamBp.writableBufferedLen(s));
        if (eq(u8, name, "writableHighWaterMark")) return Builtins.size(s.writable_hwm);
        if (eq(u8, name, "writableNeedDrain")) return boolean(s.need_drain);
        if (eq(u8, name, "destroyed")) return boolean(s.destroyed);
        if (eq(u8, name, "closed")) return boolean(s.closed);
        if (eq(u8, name, "errored")) return if (s.errored.isUndef()) .nil else s.errored.read();
        if (NodeStreamIo.lookupMethodThunk(name)) |m| return m;
        return .undef;
    }
    fn scheduleDrain(col: *Collection) void {
        const s = col.data.node_stream.?;
        if (s.read_scheduled or s.destroyed) return;
        s.read_scheduled = true;
        StreamRuntime.scheduleCol(.drain, col);
    }
    fn scheduleClose(col: *Collection) void {
        const s = col.data.node_stream.?;
        if (s.closed or s.close_scheduled) return;
        s.close_scheduled = true;
        StreamRuntime.scheduleCol(.emit_close, col);
    }
    fn destroyInternal(col: *Collection, err: V) void {
        const s = col.data.node_stream.?;
        if (s.destroyed) return;
        s.destroyed = true;
        s.flowing = false;
        s.in_flight_size = 0;
        s.need_drain = false;
        s.drain_scheduled = false;
        s.pipe_paused = false;
        s.pipe_drain_wait = 0;
        StreamBp.onStreamClosed(s);
        s.dropPendingData();
        if (!err.isUndef() and !err.isNil()) {
            s.errored.replace(err.read());
            StreamRuntime.schedule(.{ .kind = .emit_error, .target = col.read(), .arg = err.read() });
        }
        scheduleClose(col);
    }
    fn catchToDestroy(col: *Collection) bool {
        if (pending == null) return false;
        const err = Flow.caught();
        defer err.drop();
        destroyInternal(col, err);
        return true;
    }
    fn method(comptime name: []const u8, base: V, args: []const V) V {
        return NodeStreamOps.method(name, base, args);
    }
};
