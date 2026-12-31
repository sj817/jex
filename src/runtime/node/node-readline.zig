// Native node:readline and node:readline/promises Interface implementation.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const feat = _zls.feat;
const BinaryViews = _zls.BinaryViews;
const BufferBuiltin = _zls.BufferBuiltin;
const Builtins = _zls.Builtins;
const Callable = _zls.Callable;
const Collection = _zls.Collection;
const Flow = _zls.Flow;
const Frame = _zls.Frame;
const Microtasks = _zls.Microtasks;
const NetEventList = _zls.NetEventList;
const NodeChildProcess = _zls.NodeChildProcess;
const NodeNet = _zls.NodeNet;
const NodeStream = _zls.NodeStream;
const NodeStreamOps = _zls.NodeStreamOps;
const PromiseBuiltin = _zls.PromiseBuiltin;
const RtHelpers = _zls.RtHelpers;
const StreamRuntime = _zls.StreamRuntime;
const V = _zls.V;
const fail = _zls.fail;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var output: *std.Io.Writer = undefined;
var pending: ?V = null;
// @jex-zls:end
pub const ReadlineObj = struct {
    const ev_names = [_][]const u8{ "line", "close", "pause", "resume" };
    const QuestionReq = struct { target: V, is_promise: bool };

    input_col: *Collection,
    output_col: ?*Collection = null,
    is_promises: bool = false,
    closed: bool = false,
    paused: bool = false,
    buf: std.ArrayList(u8) = .empty,
    pending_cr: bool = false,
    on_data_cb: V = .undef,
    on_end_cb: V = .undef,
    listeners: [4]NetEventList = @splat(.{}),
    pending_questions: std.ArrayList(QuestionReq) = .empty,

    fn removeV(list: *std.ArrayList(V), target: V) void {
        var i = list.items.len;
        while (i > 0) {
            i -= 1;
            if (V.same(list.items[i], target)) {
                list.orderedRemove(i).drop();
                return;
            }
        }
    }
    fn detachFromInput(inp: *Collection, data_cb: V, end_cb: V) void {
        if (data_cb.isUndef() and end_cb.isUndef()) return;
        switch (inp.kind) {
            .node_stream => {
                const ns = inp.data.node_stream.?;
                if (!data_cb.isUndef()) ns.removeListener("data", data_cb);
                if (!end_cb.isUndef()) ns.removeListener("end", end_cb);
            },
            .net_socket => if (comptime feat.net) {
                const sock = inp.data.net_socket.?;
                if (!data_cb.isUndef()) sock.listeners[1].remove(data_cb);
                if (!end_cb.isUndef()) sock.listeners[2].remove(end_cb);
            },
            .child_stream => if (comptime feat.child_proc) {
                const cs = inp.data.child_stream.?;
                if (!data_cb.isUndef()) removeV(&cs.data_listeners, data_cb);
                if (!end_cb.isUndef()) removeV(&cs.end_listeners, end_cb);
            },
            else => {},
        }
    }
    fn detachInput(self: *ReadlineObj) void {
        const data_cb = self.on_data_cb;
        const end_cb = self.on_end_cb;
        self.on_data_cb = .undef;
        self.on_end_cb = .undef;
        const inp_guard = self.input_col.read();
        defer inp_guard.drop();
        detachFromInput(inp_guard.asCol(), data_cb, end_cb);
        data_cb.drop();
        end_cb.drop();
    }
    fn clearListeners(self: *ReadlineObj) void {
        NetEventList.clearAll(&self.listeners);
    }
    fn clearAllRefs(self: *ReadlineObj) void {
        const data_cb = self.on_data_cb;
        const end_cb = self.on_end_cb;
        self.on_data_cb = .undef;
        self.on_end_cb = .undef;
        var saved_listeners = self.listeners;
        self.listeners = @splat(.{});
        var saved_questions = self.pending_questions;
        self.pending_questions = .empty;
        const inp_guard = self.input_col.read();
        defer inp_guard.drop();
        detachFromInput(inp_guard.asCol(), data_cb, end_cb);
        data_cb.drop();
        end_cb.drop();
        NetEventList.clearAll(&saved_listeners);
        for (saved_questions.items) |q| q.target.drop();
        saved_questions.deinit(allocator);
    }
    fn deinit(self: *ReadlineObj) void {
        if (std.mem.indexOfScalar(*ReadlineObj, ReadlineRuntime.all_rls.items, self)) |idx| _ = ReadlineRuntime.all_rls.swapRemove(idx);
        self.clearAllRefs();
        self.input_col.drop();
        if (self.output_col) |out| out.drop();
        self.buf.deinit(allocator);
        allocator.destroy(self);
    }
    fn reaches(self: *const ReadlineObj, target: *Collection) bool {
        if (self.input_col.reaches(target)) return true;
        if (self.output_col) |out| if (out.reaches(target)) return true;
        if (self.on_data_cb.storage()) |n| if (n.reaches(target)) return true;
        if (self.on_end_cb.storage()) |n| if (n.reaches(target)) return true;
        for (self.pending_questions.items) |q| if (!q.is_promise) if (q.target.storage()) |n| if (n.reaches(target)) return true;
        return NetEventList.reachesAll(&self.listeners, target);
    }
};

pub const ReadlineRuntime = struct {
    var all_rls: std.ArrayList(*ReadlineObj) = .empty;

    fn cleanup() void {
        while (all_rls.items.len > 0) all_rls.pop().?.clearAllRefs();
        all_rls.deinit(allocator);
        all_rls = .empty;
    }
};

pub const NodeReadline = struct {
    const eq = std.mem.eql;

    fn isReadableInput(v: V) bool {
        if (!v.isCol()) return false;
        return switch (v.asCol().kind) {
            .node_stream => v.asCol().data.node_stream.?.isReadable(),
            .child_stream => if (comptime feat.child_proc) v.asCol().data.child_stream.?.kind != .stdin else false,
            .net_socket => feat.net,
            else => false,
        };
    }
    fn isWritableOutput(v: V) bool {
        if (!v.isCol()) return false;
        return switch (v.asCol().kind) {
            .node_stream => v.asCol().data.node_stream.?.isWritable(),
            .child_stream => if (comptime feat.child_proc) v.asCol().data.child_stream.?.kind == .stdin else false,
            .net_socket => feat.net,
            else => false,
        };
    }
    fn parseInterfaceArgs(args: []const V) ?struct { input: *Collection, output: ?*Collection } {
        const a0 = Builtins.arg(args, 0);
        var input_v: V = .undef;
        var output_v: V = .undef;
        if (a0.isCol() and a0.asCol().kind == .object) {
            if (a0.asCol().lookup("input")) |sl| input_v = sl.*;
            if (a0.asCol().lookup("output")) |sl| output_v = sl.*;
        } else {
            input_v = a0;
            output_v = Builtins.arg(args, 1);
        }
        if (!isReadableInput(input_v)) {
            _ = RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"input\" argument must be a readable stream");
            return null;
        }
        var out_col: ?*Collection = null;
        if (!output_v.isUndef() and !output_v.isNil()) {
            if (!isWritableOutput(output_v)) {
                _ = RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"output\" argument must be a writable stream");
                return null;
            }
            out_col = output_v.asCol();
        }
        return .{ .input = input_v.asCol(), .output = out_col };
    }
    fn deliverLine(rl_col: *Collection, line_bytes: []const u8) void {
        const rl = rl_col.data.readline.?;
        const line_v = BufferBuiltin.decodeBytes(line_bytes, .utf8);
        if (rl.pending_questions.items.len > 0) {
            const q = rl.pending_questions.orderedRemove(0);
            defer q.target.drop();
            if (q.is_promise) PromiseBuiltin.resolvePromise(q.target.asCol(), line_v) else q.target.asCall().call(&.{line_v}).drop();
            if (pending == null) Microtasks.drainTick();
            return;
        }
        defer line_v.drop();
        rl.listeners[0].emit(&.{line_v});
    }
    fn feedBytes(rl_col: *Collection, bytes: []const u8) void {
        const guard = rl_col.read();
        defer guard.drop();
        const rl = rl_col.data.readline.?;
        if (rl.closed or pending != null or bytes.len == 0) return;
        var i: usize = 0;
        while (i < bytes.len and !rl.closed and pending == null) {
            const b = bytes[i];
            if (rl.pending_cr) {
                rl.pending_cr = false;
                if (b == '\n') {
                    i += 1;
                    continue;
                }
            }
            if (b == '\r' or b == '\n') {
                if (b == '\r') rl.pending_cr = true;
                const line_bytes: []const u8 = if (rl.buf.items.len == 0) "" else rl.buf.toOwnedSlice(allocator) catch @panic("out of memory");
                defer if (line_bytes.len > 0) allocator.free(line_bytes);
                deliverLine(rl_col, line_bytes);
                i += 1;
                continue;
            }
            var end = i + 1;
            while (end < bytes.len and bytes[end] != '\r' and bytes[end] != '\n') : (end += 1) {}
            rl.buf.appendSlice(allocator, bytes[i..end]) catch @panic("out of memory");
            i = end;
        }
    }
    fn closeInterface(rl_col: *Collection) void {
        const guard = rl_col.read();
        defer guard.drop();
        const rl = rl_col.data.readline.?;
        if (rl.closed) return;
        rl.closed = true;
        rl.detachInput();
        if (rl.input_col.kind == .node_stream) {
            const ns = rl.input_col.data.node_stream.?;
            if (!ns.hasListener("data") and ns.pipe_dests.items.len == 0) {
                ns.flowing = false;
                ns.paused = true;
            }
        }
        var pending_q = rl.pending_questions;
        rl.pending_questions = .empty;
        defer pending_q.deinit(allocator);
        for (pending_q.items) |q| {
            if (q.is_promise) PromiseBuiltin.rejectPromise(q.target.asCol(), NodeStream.makeCodeError("Error", "ERR_USE_AFTER_CLOSE", "readline was closed"));
            q.target.drop();
        }
        rl.buf.clearRetainingCapacity();
        var close_list = rl.listeners[1];
        rl.listeners[1] = .{};
        rl.clearListeners();
        defer close_list.clear();
        if (pending == null) close_list.emit(&.{});
    }
    fn finishInput(rl_col: *Collection) void {
        const guard = rl_col.read();
        defer guard.drop();
        const rl = rl_col.data.readline.?;
        if (rl.closed) return;
        rl.pending_cr = false;
        if (rl.buf.items.len > 0) {
            const line_bytes = rl.buf.toOwnedSlice(allocator) catch @panic("out of memory");
            defer allocator.free(line_bytes);
            deliverLine(rl_col, line_bytes);
        }
        if (pending == null and !rl.closed) closeInterface(rl_col);
    }
    fn onInputData(frame: Frame) V {
        defer Builtins.release(frame.args);
        const rl_col = frame.env[0].asCol();
        if (rl_col.data.readline.?.closed) return .undef;
        const chunk = Builtins.arg(frame.args, 0);
        if (chunk.isStr()) {
            feedBytes(rl_col, chunk.asStr().bytes);
        } else if (BinaryViews.extractBytes(chunk)) |raw| {
            feedBytes(rl_col, raw);
        }
        return .undef;
    }
    fn onInputEnd(frame: Frame) V {
        defer Builtins.release(frame.args);
        finishInput(frame.env[0].asCol());
        return .undef;
    }
    fn flushBufferedAsync(frame: Frame) V {
        defer Builtins.release(frame.args);
        const rl_col = frame.env[0].asCol();
        const rl = rl_col.data.readline.?;
        if (rl.closed) return .undef;
        switch (rl.input_col.kind) {
            .child_stream => if (comptime feat.child_proc) {
                const cs = rl.input_col.data.child_stream.?;
                cs.flushBuffered();
                if (cs.ended and !rl.closed and pending == null) finishInput(rl_col);
            },
            .net_socket => if (comptime feat.net) {
                const sock = rl.input_col.data.net_socket.?;
                sock.flushBuffered();
                if (sock.f.end_emitted and !rl.closed and pending == null) finishInput(rl_col);
            },
            else => {},
        }
        return .undef;
    }
    fn scheduleFlush(rl_col: *Collection) void {
        const fl = Callable.make(flushBufferedAsync, 0, 0, &.{rl_col.read()});
        defer fl.drop();
        StreamRuntime.scheduleCb(fl, null);
    }
    fn attachInput(rl_col: *Collection) void {
        const rl = rl_col.data.readline.?;
        rl.on_data_cb = Callable.make(onInputData, 1, 0, &.{rl_col.read()});
        rl.on_end_cb = Callable.make(onInputEnd, 0, 0, &.{rl_col.read()});
        const inp = rl.input_col;
        switch (inp.kind) {
            .node_stream => {
                NodeStream.listenerOp("on", .{ .collection = inp }, &.{ str("data"), rl.on_data_cb }).drop();
                NodeStream.listenerOp("on", .{ .collection = inp }, &.{ str("end"), rl.on_end_cb }).drop();
                if (inp.data.node_stream.?.readable_ended) StreamRuntime.scheduleCb(rl.on_end_cb, null);
            },
            .child_stream => if (comptime feat.child_proc) {
                const cs = inp.data.child_stream.?;
                cs.data_listeners.append(allocator, rl.on_data_cb.read()) catch @panic("out of memory");
                if (!cs.ended) cs.end_listeners.append(allocator, rl.on_end_cb.read()) catch @panic("out of memory");
                if (cs.buffered_chunks.items.len > 0 or cs.ended) scheduleFlush(rl_col);
            },
            .net_socket => if (comptime feat.net) {
                const sock = inp.data.net_socket.?;
                sock.listeners[1].add(rl.on_data_cb, false);
                if (!sock.f.end_emitted) sock.listeners[2].add(rl.on_end_cb, false);
                if (sock.buffered_in.items.len > 0 or sock.f.end_emitted) scheduleFlush(rl_col);
            },
            else => {},
        }
    }
    fn createInterface(args: []const V, is_promises: bool) V {
        if (!use_arc) fail("node:readline requires ARC");
        defer Builtins.release(args);
        const spec = parseInterfaceArgs(args) orelse return .undef;
        const rl = allocator.create(ReadlineObj) catch @panic("out of memory");
        rl.* = .{ .input_col = spec.input.read().asCol(), .output_col = if (spec.output) |o| o.read().asCol() else null, .is_promises = is_promises };
        ReadlineRuntime.all_rls.append(allocator, rl) catch @panic("out of memory");
        const rl_v = Collection.makeReadline(rl);
        attachInput(rl_v.asCol());
        return rl_v;
    }
    fn writeToOutput(out_col: *Collection, bytes: []const u8) void {
        if (bytes.len == 0) return;
        const text_v = RtHelpers.makeStr(bytes);
        defer text_v.drop();
        switch (out_col.kind) {
            .node_stream => _ = NodeStreamOps.writeChunk(out_col, text_v, .undef, null),
            .net_socket => if (comptime feat.net) NodeNet.socketMethod("write", .{ .collection = out_col }, &.{text_v}).drop(),
            .child_stream => if (comptime feat.child_proc) NodeChildProcess.streamMethod("write", .{ .collection = out_col }, &.{text_v}).drop(),
            else => {},
        }
    }
    fn setPaused(rl_col: *Collection, pause_state: bool) void {
        const rl = rl_col.data.readline.?;
        if (rl.closed or rl.paused == pause_state) return;
        rl.paused = pause_state;
        if (rl.input_col.kind == .node_stream) {
            const ns = rl.input_col.data.node_stream.?;
            if (!ns.destroyed) {
                ns.paused = pause_state;
                ns.flowing = !pause_state;
                if (!pause_state) NodeStream.scheduleDrain(rl.input_col);
            }
        }
        rl.listeners[if (pause_state) 2 else 3].emit(&.{});
    }
    fn writeOp(base: V, args: []const V) V {
        const rl = base.asCol().data.readline.?;
        if (rl.closed) return RtHelpers.throwCodeError("Error", "ERR_USE_AFTER_CLOSE", "readline was closed");
        const data = Builtins.arg(args, 0);
        if (data.isUndef() or data.isNil()) return .undef;
        if (rl.paused) setPaused(base.asCol(), false);
        if (data.isStr()) {
            feedBytes(base.asCol(), data.asStr().bytes);
        } else if (BinaryViews.extractBytes(data)) |raw| {
            feedBytes(base.asCol(), raw);
        } else {
            return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"data\" argument must be of type string or an instance of Buffer or Uint8Array");
        }
        return .undef;
    }
    fn writeQuery(out_col: ?*Collection, query_v: V) void {
        const out = out_col orelse return;
        const owned_q: ?[]u8 = if (query_v.isUndef() or query_v.isStr()) null else RtHelpers.toWebString(query_v);
        defer if (owned_q) |q| allocator.free(q);
        const q_bytes: []const u8 = if (owned_q) |q| q else if (query_v.isStr()) query_v.asStr().bytes else "";
        writeToOutput(out, q_bytes);
    }
    fn questionOp(base: V, args: []const V) V {
        const rl = base.asCol().data.readline.?;
        const query_v = Builtins.arg(args, 0);
        const a1 = Builtins.arg(args, 1);
        const a2 = Builtins.arg(args, 2);
        if (rl.is_promises) {
            const p = Collection.makePromise();
            if (rl.closed) {
                PromiseBuiltin.rejectPromise(p.asCol(), NodeStream.makeCodeError("Error", "ERR_USE_AFTER_CLOSE", "readline was closed"));
                return p;
            }
            if (a1.isCol() and a1.asCol().kind == .object) {
                if (a1.asCol().lookup("signal")) |sl| if (sl.*.isCol() and sl.asCol().kind == .abort_signal and sl.asCol().data.abort_signal.?.aborted) {
                    PromiseBuiltin.rejectPromise(p.asCol(), sl.asCol().data.abort_signal.?.reason.read());
                    return p;
                };
            }
            writeQuery(rl.output_col, query_v);
            if (pending != null) {
                PromiseBuiltin.rejectPromise(p.asCol(), Flow.caught());
                return p;
            }
            if (rl.paused) setPaused(base.asCol(), false);
            rl.pending_questions.append(allocator, .{ .target = p.read(), .is_promise = true }) catch @panic("out of memory");
            return p;
        }
        const cb = if (a1.isCall()) a1 else if (a2.isCall()) a2 else return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"callback\" argument must be of type function");
        if (rl.closed) return RtHelpers.throwCodeError("Error", "ERR_USE_AFTER_CLOSE", "readline was closed");
        writeQuery(rl.output_col, query_v);
        if (pending != null) return .undef;
        if (rl.paused) setPaused(base.asCol(), false);
        rl.pending_questions.append(allocator, .{ .target = cb.read(), .is_promise = false }) catch @panic("out of memory");
        return .undef;
    }
    fn listenerOp(comptime name: []const u8, base: V, args: []const V) V {
        const rl = base.asCol().data.readline.?;
        if (comptime eq(u8, name, "removeAllListeners")) {
            const ev = Builtins.arg(args, 0);
            if (ev.isUndef()) rl.clearListeners() else if (ev.isStr()) {
                for (ReadlineObj.ev_names, 0..) |nm, i| if (eq(u8, ev.asStr().bytes, nm)) rl.listeners[i].clear();
            }
            return base.read();
        }
        const ev = Builtins.arg(args, 0);
        const cb = Builtins.arg(args, 1);
        if (!ev.isStr() or !cb.isCall()) return Flow.throwError("TypeError", "Event listener requires event name and callback");
        for (ReadlineObj.ev_names, 0..) |nm, i| if (eq(u8, ev.asStr().bytes, nm)) {
            if (comptime eq(u8, name, "on") or eq(u8, name, "addListener")) rl.listeners[i].add(cb, false) else if (comptime eq(u8, name, "once")) rl.listeners[i].add(cb, true) else rl.listeners[i].remove(cb);
        };
        return base.read();
    }
    fn getProperty(rl: *const ReadlineObj, name: []const u8) V {
        if (eq(u8, name, "line")) return RtHelpers.makeStr(rl.buf.items);
        const members = [_][]const u8{ "on", "addListener", "once", "off", "removeListener", "removeAllListeners", "close", "pause", "resume", "write", "question" };
        for (members) |m| if (eq(u8, name, m)) fail("readline.Interface methods require direct calls");
        return .undef;
    }
    fn method(comptime name: []const u8, base: V, args: []const V) V {
        if (comptime eq(u8, name, "on") or eq(u8, name, "addListener") or eq(u8, name, "once") or eq(u8, name, "off") or eq(u8, name, "removeListener") or eq(u8, name, "removeAllListeners")) return listenerOp(name, base, args);
        if (comptime eq(u8, name, "close")) {
            closeInterface(base.asCol());
            return .undef;
        }
        if (comptime eq(u8, name, "pause") or eq(u8, name, "resume")) {
            setPaused(base.asCol(), comptime eq(u8, name, "pause"));
            return base.read();
        }
        if (comptime eq(u8, name, "write")) return writeOp(base, args);
        if (comptime eq(u8, name, "question")) return questionOp(base, args);
        fail("unsupported readline.Interface method");
    }
};
