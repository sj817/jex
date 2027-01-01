// Native node:stream duplexPair() and node:readline ANSI helpers.
// @jex-rt:begin
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const feat = _zls.feat;
const Builtins = _zls.Builtins;
const Callable = _zls.Callable;
const Class = _zls.Class;
const Collection = _zls.Collection;
const Flow = _zls.Flow;
const Frame = _zls.Frame;
const Microtasks = _zls.Microtasks;
const NodeChildProcess = _zls.NodeChildProcess;
const NodeNet = _zls.NodeNet;
const NodeStream = _zls.NodeStream;
const NodeStreamObj = _zls.NodeStreamObj;
const NodeStreamOps = _zls.NodeStreamOps;
const NumberBuiltin = _zls.NumberBuiltin;
const RtHelpers = _zls.RtHelpers;
const StreamRuntime = _zls.StreamRuntime;
const V = _zls.V;
const boolean = _zls.boolean;
const fail = _zls.fail;
const num = _zls.num;
var allocator: std.mem.Allocator = undefined;
var pending: ?V = null;
// @jex-zls:end
pub const NodeStreamPair = struct {
    const PairSide = struct { col: *Collection, obj: *NodeStreamObj };

    const PairSlot = struct { id: u64, sides: [2]?PairSide };

    var next_pair_id: u64 = 1;
    var pairs: std.ArrayList(PairSlot) = .empty;

    fn findPairIdx(pair_id: u64) ?usize {
        for (pairs.items, 0..) |slot, i| {
            if (slot.id == pair_id) return i;
        }
        return null;
    }

    fn dropEmptyPair(idx: usize) void {
        if (pairs.items[idx].sides[0] != null or pairs.items[idx].sides[1] != null) return;
        _ = pairs.swapRemove(idx);
        if (pairs.items.len == 0) {
            pairs.deinit(allocator);
            pairs = .empty;
        }
    }

    fn isLivePairStream(obj: *NodeStreamObj, pair_id: u64, is_a: bool) bool {
        if (std.mem.indexOfScalar(*NodeStreamObj, StreamRuntime.all_streams.items, obj) == null) {
            return false;
        }
        if (!obj.write_hook.isCall() or obj.write_hook.asCall().code != &pairWriteHook) {
            return false;
        }
        const env = obj.write_hook.asCall().env orelse return false;
        return env.items.len >= 2 and env.items[0].isNum() and
            env.items[0].asNum() == @as(f64, @floatFromInt(pair_id)) and env.items[1].isBool() and
            env.items[1].asBool() == is_a;
    }

    fn findLivePeer(pair_id: u64, is_a: bool) ?*Collection {
        const idx = findPairIdx(pair_id) orelse return null;
        const peer_i: usize = if (is_a) 1 else 0;
        const peer = pairs.items[idx].sides[peer_i] orelse return null;
        if (!isLivePairStream(peer.obj, pair_id, !is_a)) {
            pairs.items[idx].sides[peer_i] = null;
            dropEmptyPair(idx);
            return null;
        }
        return peer.col;
    }

    fn pairWriteHook(frame: Frame) V {
        defer Builtins.release(frame.args);
        const cb = Builtins.arg(frame.args, 2);
        if (findLivePeer(@intFromFloat(frame.env[0].asNum()), frame.env[1].asBool())) |peer_col| {
            const peer = peer_col.data.node_stream.?;
            if (!peer.destroyed and !peer.push_eof and !peer.end_emitted) {
                _ = NodeStream.pushInternal(peer_col, Builtins.arg(frame.args, 0), .undef);
                if (pending != null) {
                    const err = Flow.caught();
                    if (cb.isCall()) {
                        cb.asCall().call(&.{err}).drop();
                    } else {
                        err.drop();
                    }
                    return .undef;
                }
            }
        }
        if (cb.isCall()) cb.asCall().call(&.{}).drop();
        return .undef;
    }

    fn pairFinalHook(frame: Frame) V {
        defer Builtins.release(frame.args);
        const cb = Builtins.arg(frame.args, 0);
        if (findLivePeer(@intFromFloat(frame.env[0].asNum()), frame.env[1].asBool())) |peer_col| {
            const peer = peer_col.data.node_stream.?;
            if (!peer.destroyed and !peer.push_eof and !peer.end_emitted) {
                _ = NodeStream.pushInternal(peer_col, .nil, .undef);
            }
        }
        if (cb.isCall()) cb.asCall().call(&.{}).drop();
        return .undef;
    }

    fn pairCloseHook(frame: Frame) V {
        defer Builtins.release(frame.args);
        const idx = findPairIdx(@intFromFloat(frame.env[0].asNum())) orelse return .undef;
        const side_i: usize = if (frame.env[1].asBool()) 0 else 1;
        pairs.items[idx].sides[side_i] = null;
        dropEmptyPair(idx);
        return .undef;
    }

    fn wirePairSide(col: *Collection, pair_id: u64, is_a: bool) void {
        const s = col.data.node_stream.?;
        const id_v = num(@floatFromInt(pair_id));
        s.write_hook.replace(Callable.make(pairWriteHook, 3, 0, &.{ id_v, boolean(is_a) }));
        s.final_hook.replace(Callable.make(pairFinalHook, 1, 0, &.{ id_v, boolean(is_a) }));
        const on_close = Callable.make(pairCloseHook, 0, 0, &.{ id_v, boolean(is_a) });
        defer on_close.drop();
        s.addListener("close", on_close, true);
    }

    fn duplexPair(args: []const V) V {
        if (!use_arc) fail("node:stream requires ARC");
        defer Builtins.release(args);
        const opt = Builtins.arg(args, 0);
        const v1 = NodeStream.create(.duplex, &.{opt.read()});
        if (pending != null) {
            v1.drop();
            return .undef;
        }
        const v2 = NodeStream.create(.duplex, &.{opt.read()});
        if (pending != null) {
            v1.drop();
            v2.drop();
            return .undef;
        }
        const pair_id = next_pair_id;
        next_pair_id += 1;
        const sides = [2]?PairSide{
            .{ .col = v1.asCol(), .obj = v1.asCol().data.node_stream.? },
            .{ .col = v2.asCol(), .obj = v2.asCol().data.node_stream.? },
        };
        pairs.append(allocator, .{ .id = pair_id, .sides = sides }) catch @panic("out of memory");
        wirePairSide(v1.asCol(), pair_id, true);
        wirePairSide(v2.asCol(), pair_id, false);
        return Collection.make(true, &.{ v1, v2 });
    }
};

pub const NodeReadlineExtra = struct {
    fn scheduleCb(cb_v: V) void {
        if (!cb_v.isCall()) return;
        if (use_arc) {
            Microtasks.enqueue(.{ .callback = cb_v.read() });
        } else {
            cb_v.asCall().call(&.{}).drop();
        }
    }

    fn writeToObject(col: *Collection, text_v: V) void {
        if (col.lookup("write")) |sl| {
            if (sl.*.isCall()) {
                const fn_v = sl.read();
                defer fn_v.drop();
                NodeStream.callHook(fn_v.asCall(), col, &.{text_v.read()}).drop();
                return;
            }
        }
        var cursor = col.class_id;
        while (cursor) |slot| : (cursor = Class.table[slot].parent) {
            if (Class.find(slot, .method, "write")) |m| {
                m.code(.{ .receiver = V.makeCol(col), .args = &.{text_v.read()} }).drop();
                return;
            }
        }
    }

    fn writeAnsi(stream_v: V, bytes: []const u8, cb_v: V) V {
        if (stream_v.isNil() or stream_v.isUndef()) {
            scheduleCb(cb_v);
            return boolean(false);
        }
        if (bytes.len > 0 and stream_v.isCol()) {
            const text_v = RtHelpers.makeStr(bytes);
            defer text_v.drop();
            switch (stream_v.asCol().kind) {
                .node_stream => _ = NodeStreamOps.writeChunk(stream_v.asCol(), text_v, .undef, null),
                .net_socket => if (comptime feat.net) NodeNet.socketMethod(
                    "write",
                    stream_v,
                    &.{text_v},
                ).drop(),
                .child_stream => if (comptime feat.child_proc) NodeChildProcess.streamMethod(
                    "write",
                    stream_v,
                    &.{text_v},
                ).drop(),
                .object => writeToObject(stream_v.asCol(), text_v),
                else => {},
            }
            if (pending != null) return .undef;
        }
        scheduleCb(cb_v);
        return boolean(true);
    }

    fn clearLine(args: []const V) V {
        defer Builtins.release(args);
        const stream_v = Builtins.arg(args, 0);
        const dir_v = Builtins.arg(args, 1);
        const cb_v = Builtins.arg(args, 2);
        const dir = b215: {
            if (dir_v.isUndef() or dir_v.isNil()) break :b215 @as(f64, 0.0);
            break :b215 NumberBuiltin.toNumber(dir_v);
        };
        const seq: []const u8 = b219: {
            if (dir < 0.0) {
                break :b219;
            } else if (dir > 0.0) {
                break :b219;
            } else {
                break :b219;
            }
        };
        return writeAnsi(stream_v, seq, cb_v);
    }

    fn clearScreenDown(args: []const V) V {
        defer Builtins.release(args);
        return writeAnsi(Builtins.arg(args, 0), "\x1b[0J", Builtins.arg(args, 1));
    }

    fn cursorTo(args: []const V) V {
        defer Builtins.release(args);
        const stream_v = Builtins.arg(args, 0);
        const x_v = Builtins.arg(args, 1);
        const a2 = Builtins.arg(args, 2);
        const a3 = Builtins.arg(args, 3);
        const cb_early: V = if (a2.isCall()) a2 else a3;
        if (stream_v.isNil() or stream_v.isUndef()) {
            scheduleCb(cb_early);
            return boolean(false);
        }
        if (!x_v.isNum()) {
            return RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"x\" argument must be of type number",
            );
        }
        if (!std.math.isFinite(x_v.asNum())) {
            return RtHelpers.throwCodeError(
                "RangeError",
                "ERR_INVALID_ARG_VALUE",
                "The argument 'x' must be a finite number",
            );
        }
        const x_pos: i64 = @intFromFloat(@max(@min(@trunc(x_v.asNum()), 2147483647.0), 0.0));
        var y_opt: ?i64 = null;
        var cb_v: V = a3;
        if (a2.isCall()) {
            cb_v = a2;
        } else if (!a2.isUndef() and !a2.isNil()) {
            if (!a2.isNum()) {
                return RtHelpers.throwCodeError(
                    "TypeError",
                    "ERR_INVALID_ARG_TYPE",
                    "The \"y\" argument must be of type number",
                );
            }
            if (!std.math.isFinite(a2.asNum())) {
                return RtHelpers.throwCodeError(
                    "RangeError",
                    "ERR_INVALID_ARG_VALUE",
                    "The argument 'y' must be a finite number",
                );
            }
            y_opt = @intFromFloat(@max(@min(@trunc(a2.asNum()), 2147483647.0), 0.0));
        }
        var buf: [64]u8 = undefined;
        const seq = if (y_opt) |y_pos|
            std.fmt.bufPrint(&buf, "\x1b[{d};{d}H", .{ y_pos + 1, x_pos + 1 }) catch unreachable
        else
            std.fmt.bufPrint(&buf, "\x1b[{d}G", .{x_pos + 1}) catch unreachable;
        return writeAnsi(stream_v, seq, cb_v);
    }

    fn toDelta(v: V) i64 {
        if (v.isUndef() or v.isNil()) return 0;
        const n = NumberBuiltin.toNumber(v);
        if (!std.math.isFinite(n)) return 0;
        const clamped = @max(@min(@trunc(n), 2147483647.0), -2147483647.0);
        return @intFromFloat(clamped);
    }

    fn moveCursor(args: []const V) V {
        defer Builtins.release(args);
        const stream_v = Builtins.arg(args, 0);
        const dx = toDelta(Builtins.arg(args, 1));
        const dy = toDelta(Builtins.arg(args, 2));
        const cb_v = Builtins.arg(args, 3);
        if (stream_v.isNil() or stream_v.isUndef()) {
            scheduleCb(cb_v);
            return boolean(false);
        }
        var buf: [64]u8 = undefined;
        var pos: usize = 0;
        if (dx > 0) {
            const p = std.fmt.bufPrint(buf[pos..], "\x1b[{d}C", .{dx}) catch unreachable;
            pos += p.len;
        } else if (dx < 0) {
            const p = std.fmt.bufPrint(buf[pos..], "\x1b[{d}D", .{-dx}) catch unreachable;
            pos += p.len;
        }
        if (dy > 0) {
            const p = std.fmt.bufPrint(buf[pos..], "\x1b[{d}B", .{dy}) catch unreachable;
            pos += p.len;
        } else if (dy < 0) {
            const p = std.fmt.bufPrint(buf[pos..], "\x1b[{d}A", .{-dy}) catch unreachable;
            pos += p.len;
        }
        return writeAnsi(stream_v, buf[0..pos], cb_v);
    }

    fn emitKeypressEvents(args: []const V) V {
        defer Builtins.release(args);
        return .undef;
    }
};
// @jex-rt:end
