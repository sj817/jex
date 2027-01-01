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
const NodeStreamObj = _zls.NodeStreamObj;
const NodeStreamRead = _zls.NodeStreamRead;
const RtHelpers = _zls.RtHelpers;
const StreamBp = _zls.StreamBp;
const StreamRuntime = _zls.StreamRuntime;
const StreamWebInterop = _zls.StreamWebInterop;
const V = _zls.V;
const boolean = _zls.boolean;
const fail = _zls.fail;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var pending: ?V = null;
// @jex-zls:end
pub const NodeStream = struct {
    const eq = std.mem.eql;

    const ChunkBuf = struct { val: V, enc: BufferEncoding };

    fn makeCodeError(name: []const u8, code: []const u8, msg: []const u8) V {
        const value =
            Collection.make(false, &.{ str("name"), str(name), str("message"), str(msg), str("code"), str(code) });
        value.asCol().is_error = true;

        return value;
    }

    fn optBool(opt: V, key: []const u8, fallback: bool) bool {
        if (!opt.isCol() or opt.asCol().kind != .object) return fallback;
        if (opt.asCol().lookup(key)) |sl| {
            if (!sl.*.isUndef()) return sl.truthy();
        }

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
        return cb.code(.{
            .receiver = V.makeCol(receiver_col),
            .args = owned_args,
            .env = if (cb.env) |e| e.items else &.{},
        });
    }

    fn formatOutChunk(s: *const NodeStreamObj, chunk: V) V {
        if (s.encoding) |enc| {
            if (chunk.isCol() and chunk.asCol().kind == .bytes) {
                const decoded = BufferBuiltin.decodeBytes(chunk.asCol().data.bytes.?.slice(), enc);
                chunk.drop();

                return decoded;
            }
        }

        return chunk;
    }

    fn toBufferChunk(chunk: V, enc_arg: V) ?ChunkBuf {
        if (chunk.isStr()) {
            const enc = BufferBuiltin.parseEncoding(enc_arg) orelse {
                _ = RtHelpers.throwCodeError("TypeError", "ERR_UNKNOWN_ENCODING", "Unknown encoding");

                return null;
            };

            return .{
                .val = BufferBuiltin.makeFromRaw(BufferBuiltin.encodeString(chunk.asStr().bytes, enc), true),
                .enc = enc,
            };
        }
        if (BinaryViews.extractBytes(chunk)) |raw| {
            const enc: BufferEncoding = enc_blk: {
                if (enc_arg.isUndef() or enc_arg.isNil()) break :enc_blk .utf8;
                break :enc_blk BufferBuiltin.parseEncoding(enc_arg) orelse {
                    _ = RtHelpers.throwCodeError("TypeError", "ERR_UNKNOWN_ENCODING", "Unknown encoding");

                    return null;
                };
            };
            return .{
                .val = BufferBuiltin.makeFromRaw(allocator.dupe(u8, raw) catch @panic("out of memory"), true),
                .enc = enc,
            };
        }
        _ = RtHelpers.throwCodeError(
            "TypeError",
            "ERR_INVALID_ARG_TYPE",
            "The \"chunk\" argument must be of type string or an instance of Buffer or Uint8Array",
        );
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
        if (obj.lookup("encoding")) |sl| {
            if (!sl.*.isUndef() and !sl.*.isNil()) {
                s.encoding = BufferBuiltin.parseEncoding(sl.*) orelse {
                    _ = RtHelpers.throwCodeError("TypeError", "ERR_UNKNOWN_ENCODING", "Unknown encoding");
                    return false;
                };
            }
        }
        inline for (.{
            .{ "read", &s.read_hook },
            .{ "write", &s.write_hook },
            .{ "writev", &s.writev_hook },
            .{ "final", &s.final_hook },
            .{ "transform", &s.transform_hook },
            .{ "flush", &s.flush_hook },
        }) |pair| {
            if (obj.lookup(pair[0])) |sl| {
                if (sl.*.isCall()) {
                    pair[1].* = sl.read();
                }
            }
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
        if (StreamWebInterop.isAsyncIterable(src)) {
            return StreamWebInterop.readableFromAsyncOpts(src, Builtins.arg(args, 1), true);
        }
        if (!Iterator.canIterate(src)) {
            return RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"iterable\" argument must be an instance of Iterable",
            );
        }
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
                if (conv.val.asCol().data.bytes.?.len == 0) {
                    conv.val.drop();
                } else {
                    s.read_queue.append(
                        allocator,
                        conv.val,
                    ) catch @panic("out of memory");
                }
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
                pending =
                    if (borrowed_args.len > 0 and
                    !borrowed_args[0].isUndef()) borrowed_args[0].read() else Flow.makeNamedError(
                        "Error",
                        str("Unhandled error"),
                    );
            }
            return false;
        }
        const recv = V.makeCol(col);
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
            return boolean(emitInternal(
                base.asCol(),
                ev_name,
                if (args.len > 1) args[1..] else &.{},
            ));
        }
        const s = base.asCol().data.node_stream.?;
        const is_add = comptime eq(u8, name, "on") or eq(u8, name, "addListener") or eq(u8, name, "once") or
            eq(u8, name, "prependListener") or eq(u8, name, "prependOnceListener");
        const is_rm = comptime eq(u8, name, "off") or eq(u8, name, "removeListener");
        if (comptime is_add or is_rm) {
            const cb = Builtins.arg(args, 1);
            if (!cb.isCall()) {
                return RtHelpers.throwCodeError(
                    "TypeError",
                    "ERR_INVALID_ARG_TYPE",
                    "The \"listener\" argument must be of type function",
                );
            }
            const ev_name = RtHelpers.toWebString(Builtins.arg(args, 0));
            defer allocator.free(ev_name);
            if (comptime is_add) {
                const is_once = comptime eq(u8, name, "once") or eq(u8, name, "prependOnceListener");
                const is_prep = comptime eq(u8, name, "prependListener") or
                    eq(u8, name, "prependOnceListener");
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
                if (!seen) {
                    out.append(allocator, RtHelpers.makeStr(item.ev)) catch @panic("out of memory");
                }
            }
            return Collection.make(true, out.items);
        }
        const ev_name = RtHelpers.toWebString(Builtins.arg(args, 0));
        defer allocator.free(ev_name);
        if (comptime eq(u8, name, "listeners") or eq(u8, name, "rawListeners")) {
            var out: std.ArrayList(V) = .empty;
            defer out.deinit(allocator);
            for (s.listeners.items) |item| {
                if (eq(u8, item.ev, ev_name)) {
                    out.append(allocator, item.cb.read()) catch @panic("out of memory");
                }
            }
            return Collection.make(true, out.items);
        }
        const filter_cb = if (args.len > 1 and args[1].isCall()) args[1] else null;
        var count: usize = 0;
        for (s.listeners.items) |item| if (eq(
            u8,
            item.ev,
            ev_name,
        ) and (filter_cb == null or V.same(item.cb, filter_cb.?))) {
            count += 1;
        };
        return Builtins.size(count);
    }

    const pushInternal = NodeStreamRead.pushInternal;
    const readSizedBytes = NodeStreamRead.readSizedBytes;
    const readOp = NodeStreamRead.readOp;
    const pipeOp = NodeStreamRead.pipeOp;
    const unpipeOp = NodeStreamRead.unpipeOp;
    const getProperty = NodeStreamRead.getProperty;
    const scheduleDrain = NodeStreamRead.scheduleDrain;
    const scheduleClose = NodeStreamRead.scheduleClose;
    const destroyInternal = NodeStreamRead.destroyInternal;
    const catchToDestroy = NodeStreamRead.catchToDestroy;
    const method = NodeStreamRead.method;
};
