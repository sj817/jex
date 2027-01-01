// Singleton native process.stdin readable stream and zero-alloc stdio EventEmitter helpers.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const feat = _zls.feat;
const BufferBuiltin = _zls.BufferBuiltin;
const Builtins = _zls.Builtins;
const Callable = _zls.Callable;
const Collection = _zls.Collection;
const CollectionOps = _zls.CollectionOps;
const Frame = _zls.Frame;
const Microtasks = _zls.Microtasks;
const ProcessExtra = _zls.ProcessExtra;
const RtHelpers = _zls.RtHelpers;
const V = _zls.V;
const boolean = _zls.boolean;
const fail = _zls.fail;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var global_io: std.Io = undefined;
var pending: ?V = null;
// @jex-zls:end
pub const ProcessStdin = struct {
    const eq = std.mem.eql;
    const Listener = struct { cb: V, once: bool };
    var enc: ?u8 = null;
    var listeners: [4]std.ArrayListUnmanaged(Listener) = .{ .empty, .empty, .empty, .empty };
    var paused: bool = true;
    var ended: bool = false;
    var destroyed: bool = false;
    var pump_scheduled: bool = false;

    fn clearList(idx: usize) void {
        var saved = listeners[idx];
        listeners[idx] = .empty;
        for (saved.items) |item| item.cb.drop();
        saved.deinit(allocator);
    }

    fn clearAllListeners() void {
        inline for (0..4) |idx| clearList(idx);
    }

    fn cleanup() void {
        clearAllListeners();
        enc = null;
        paused = true;
        ended = false;
        destroyed = false;
        pump_scheduled = false;
    }

    fn eventIndex(name: []const u8) ?usize {
        if (eq(u8, name, "data")) return 0;
        if (eq(u8, name, "end")) return 1;
        if (eq(u8, name, "close")) return 2;
        if (eq(u8, name, "error")) return 3;
        return null;
    }

    fn setEncodingImpl(arg0: V) bool {
        if (arg0.isNil() or arg0.isUndef()) {
            enc = null;
            return true;
        }

        if (comptime feat.binary) {
            const parsed = BufferBuiltin.parseEncoding(arg0) orelse {
                _ = RtHelpers.throwCodeError("TypeError", "ERR_UNKNOWN_ENCODING", "Unknown encoding");
                return false;
            };
            enc = @intFromEnum(parsed);
            return true;
        }

        if (arg0.isStr() and
            (std.ascii.eqlIgnoreCase(arg0.asStr().bytes, "utf8") or
                std.ascii.eqlIgnoreCase(arg0.asStr().bytes, "utf-8")))
        {
            enc = 0;
            return true;
        }

        _ = RtHelpers.throwCodeError("TypeError", "ERR_UNKNOWN_ENCODING", "Unknown encoding");
        return false;
    }

    fn makeChunk(slice: []const u8) V {
        if (comptime feat.binary) {
            if (enc) |e| return BufferBuiltin.decodeBytes(slice, @enumFromInt(e));
            return BufferBuiltin.makeFromRaw(allocator.dupe(u8, slice) catch @panic("out of memory"), true);
        }

        return RtHelpers.makeStr(slice);
    }

    fn emitEvent(idx: usize, payload: ?V) void {
        var snap: std.ArrayListUnmanaged(V) = .empty;
        defer snap.deinit(allocator);

        var i: usize = 0;
        while (i < listeners[idx].items.len) {
            const item = listeners[idx].items[i];
            snap.append(allocator, item.cb.read()) catch @panic("out of memory");
            if (item.once) listeners[idx].orderedRemove(i).cb.drop() else i += 1;
        }

        for (snap.items) |cb| {
            if (pending == null) {
                const ret = if (payload) |p|
                    cb.asCall().call(&.{p.read()})
                else
                    cb.asCall().call(&.{});
                ret.drop();
            }

            cb.drop();
        }
    }

    fn makeIoError(msg: []const u8) V {
        const err_obj = Collection.make(false, &.{
            str("name"),    str("Error"),
            str("code"),    str("EIO"),
            str("message"), RtHelpers.makeStr(msg),
        });
        err_obj.asCol().is_error = true;
        return err_obj;
    }

    fn pumpThunk(frame: Frame) V {
        defer Builtins.release(frame.args);

        pump_scheduled = false;
        var buf: [16384]u8 = undefined;
        const file = std.Io.File.stdin();
        while (!paused and !destroyed and !ended) {
            const n = file.readStreaming(global_io, &.{&buf}) catch |err| {
                if (err == error.EndOfStream) {
                    ended = true;
                    emitEvent(1, null);
                    emitEvent(2, null);
                    clearAllListeners();
                    break;
                }

                const err_obj = makeIoError(@errorName(err));
                ended = true;
                emitEvent(3, err_obj);
                err_obj.drop();
                clearAllListeners();
                break;
            };
            if (n == 0) {
                ended = true;
                emitEvent(1, null);
                emitEvent(2, null);
                clearAllListeners();
                break;
            }

            const chunk = makeChunk(buf[0..n]);
            emitEvent(0, chunk);
            chunk.drop();
            if (pending != null) break;
        }

        return .undef;
    }

    fn resumeFlow() void {
        paused = false;
        if (ended or destroyed or pump_scheduled) return;
        if (comptime use_arc and feat.async_rt) {
            pump_scheduled = true;
            Microtasks.enqueueNextTick(Callable.make(pumpThunk, 0, 0x5354_4449, &.{}));
        }
    }

    fn addListenerImpl(ev_v: V, cb_v: V, once: bool) void {
        if (!use_arc) fail("process.stdin stream requires ARC");
        if (!ev_v.isStr() or !cb_v.isCall()) return;
        const idx = eventIndex(ev_v.asStr().bytes) orelse return;
        listeners[idx].append(allocator, .{ .cb = cb_v.read(), .once = once }) catch @panic("out of memory");
        if (idx == 0) resumeFlow();
    }

    fn removeListenerImpl(ev_v: V, cb_v: V) void {
        if (!ev_v.isStr() or !cb_v.isCall()) return;
        const idx = eventIndex(ev_v.asStr().bytes) orelse return;
        var i = listeners[idx].items.len;
        while (i > 0) {
            i -= 1;
            if (V.same(listeners[idx].items[i].cb, cb_v)) {
                const removed = listeners[idx].orderedRemove(i);
                removed.cb.drop();
                return;
            }
        }
    }

    fn removeAllImpl(ev_v: V) void {
        if (ev_v.isUndef() or ev_v.isNil()) {
            clearAllListeners();
            return;
        }

        if (!ev_v.isStr()) return;
        if (eventIndex(ev_v.asStr().bytes)) |idx| clearList(idx);
    }

    fn destroyImpl(err_v: V) void {
        if (destroyed) return;
        destroyed = true;
        ended = true;
        if (!err_v.isUndef() and !err_v.isNil()) emitEvent(3, err_v);
        emitEvent(2, null);
        clearAllListeners();
    }

    fn dispatchOp(comptime kind: u8, args: []const V) void {
        switch (kind) {
            0 => _ = setEncodingImpl(Builtins.arg(args, 0)),
            1 => addListenerImpl(Builtins.arg(args, 0), Builtins.arg(args, 1), false),
            2 => addListenerImpl(Builtins.arg(args, 0), Builtins.arg(args, 1), true),
            3 => removeListenerImpl(Builtins.arg(args, 0), Builtins.arg(args, 1)),
            4 => removeAllImpl(Builtins.arg(args, 0)),
            5 => resumeFlow(),
            6 => paused = true,
            7 => destroyImpl(Builtins.arg(args, 0)),
            else => unreachable,
        }
    }

    fn objThunk(comptime kind: u8) *const fn (Frame) V {
        return struct {
            fn run(frame: Frame) V {
                defer Builtins.release(frame.args);

                dispatchOp(kind, frame.args);
                if (kind == 7 and frame.receiver.isCol()) {
                    CollectionOps.define(frame.receiver, str("readable"), boolean(false));
                    CollectionOps.define(frame.receiver, str("destroyed"), boolean(true));
                }

                return frame.receiver.read();
            }
        }.run;
    }

    fn noopChainThunk(frame: Frame) V {
        defer Builtins.release(frame.args);

        return frame.receiver.read();
    }

    fn noopEmitThunk(frame: Frame) V {
        defer Builtins.release(frame.args);

        return boolean(false);
    }

    fn attachStdioEvents(col: *Collection) void {
        const self_v: V = V.makeCol(col);
        const chain_fn: V = V.makeCall(.{ .code = noopChainThunk, .arity = 2, .named = 0, .env = null });
        const chain_1: V = V.makeCall(.{ .code = noopChainThunk, .arity = 1, .named = 0, .env = null });
        const emit_fn: V = V.makeCall(.{ .code = noopEmitThunk, .arity = 2, .named = 0, .env = null });
        defer chain_fn.drop();
        inline for (.{ "on", "addListener", "once", "off", "removeListener" }) |k| {
            CollectionOps.define(self_v, str(k), chain_fn.read());
        }
        CollectionOps.define(self_v, str("removeAllListeners"), chain_1);
        CollectionOps.define(self_v, str("emit"), emit_fn);
    }

    fn makeObject() V {
        return Collection.make(false, &.{
            str("isTTY"),              ProcessExtra.stdIsTty(0),
            str("readable"),           boolean(!ended and !destroyed),
            str("destroyed"),          boolean(destroyed),
            str("setEncoding"),        Callable.make(objThunk(0), 1, 0x5354_4400, &.{}),
            str("on"),                 Callable.make(objThunk(1), 2, 0x5354_4401, &.{}),
            str("addListener"),        Callable.make(objThunk(1), 2, 0x5354_4401, &.{}),
            str("once"),               Callable.make(objThunk(2), 2, 0x5354_4402, &.{}),
            str("off"),                Callable.make(objThunk(3), 2, 0x5354_4403, &.{}),
            str("removeListener"),     Callable.make(objThunk(3), 2, 0x5354_4403, &.{}),
            str("removeAllListeners"), Callable.make(objThunk(4), 1, 0x5354_4404, &.{}),
            str("resume"),             Callable.make(objThunk(5), 0, 0x5354_4405, &.{}),
            str("pause"),              Callable.make(objThunk(6), 0, 0x5354_4406, &.{}),
            str("destroy"),            Callable.make(objThunk(7), 1, 0x5354_4407, &.{}),
        });
    }

    fn call(comptime name: []const u8, args: []const V) V {
        defer Builtins.release(args);

        if (comptime eq(u8, name, "process_stdin_setEncoding")) dispatchOp(0, args);
        if (comptime eq(u8, name, "process_stdin_on") or eq(u8, name, "process_stdin_addListener")) {
            dispatchOp(1, args);
        }

        if (comptime eq(u8, name, "process_stdin_once")) dispatchOp(2, args);
        if (comptime eq(u8, name, "process_stdin_off") or eq(u8, name, "process_stdin_removeListener")) {
            dispatchOp(3, args);
        }

        if (comptime eq(u8, name, "process_stdin_removeAllListeners")) dispatchOp(4, args);
        if (comptime eq(u8, name, "process_stdin_resume")) dispatchOp(5, args);
        if (comptime eq(u8, name, "process_stdin_pause")) dispatchOp(6, args);
        if (comptime eq(u8, name, "process_stdin_destroy")) dispatchOp(7, args);
        return .undef;
    }
};
