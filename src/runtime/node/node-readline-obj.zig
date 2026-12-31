// Native node:readline interface state object and runtime cleanup.
// @jex-rt:begin
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const feat = _zls.feat;
const Collection = _zls.Collection;
const NetEventList = _zls.NetEventList;
const V = _zls.V;
var allocator: std.mem.Allocator = undefined;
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
        if (std.mem.indexOfScalar(*ReadlineObj, ReadlineRuntime.all_rls.items, self)) |idx| {
            _ = ReadlineRuntime.all_rls.swapRemove(idx);
        }
        self.clearAllRefs();
        self.input_col.drop();
        if (self.output_col) |out| out.drop();
        self.buf.deinit(allocator);
        allocator.destroy(self);
    }

    fn reaches(self: *const ReadlineObj, target: *Collection) bool {
        if (self.input_col.reaches(target)) return true;
        if (self.output_col) |out| {
            if (out.reaches(target)) return true;
        }
        if (self.on_data_cb.storage()) |n| {
            if (n.reaches(target)) return true;
        }
        if (self.on_end_cb.storage()) |n| {
            if (n.reaches(target)) return true;
        }
        for (self.pending_questions.items) |q| {
            if (!q.is_promise) {
                if (q.target.storage()) |n| {
                    if (n.reaches(target)) return true;
                }
            }
        }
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

// @jex-rt:end
