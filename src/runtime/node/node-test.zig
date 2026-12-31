// Native node:test runtime: TestCtxObj, bounded-concurrency test/suite/hook runner, timeout, and deterministic TAP output.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const Builtins = _zls.Builtins;
const Callable = _zls.Callable;
const Collection = _zls.Collection;
const EventLoop = _zls.EventLoop;
const Flow = _zls.Flow;
const Frame = _zls.Frame;
const NodeTestPro = _zls.NodeTestPro;
const NodeUtil = _zls.NodeUtil;
const PromiseBuiltin = _zls.PromiseBuiltin;
const RtHelpers = _zls.RtHelpers;
const TestCtxObj = _zls.TestCtxObj;
const TestNode = _zls.TestNode;
const V = _zls.V;
const num = _zls.num;
var allocator: std.mem.Allocator = undefined;
var output: *std.Io.Writer = undefined;
var pending: ?V = null;
// @jex-zls:end

// @jex-rt:begin
pub const TestRuntime = struct {
    const StateFlags = struct {
        root_before_ran: bool = false,
        root_after_ran: bool = false,
        root_hook_pending: bool = false,
        had_failure: bool = false,
        summary_printed: bool = false,
    };

    var next_id: u64 = 1;
    var top_queue: std.ArrayList(*TestNode) = .empty;
    var active_root: ?*TestNode = null;
    var active_nodes: std.ArrayList(*TestNode) = .empty;
    var current_node: ?*TestNode = null;
    var register_stack: std.ArrayList(*TestNode) = .empty;
    var root_hooks: [4]std.ArrayList(V) = @splat(.empty);
    var root_hook_idx: usize = 0;
    var stats: [5]usize = .{ 0, 0, 0, 0, 0 }; // total, pass, fail, skip, todo
    var sf: StateFlags = .{};

    fn hasFailure() bool {
        return sf.had_failure;
    }

    fn currentNode() ?*TestNode {
        return current_node orelse if (active_nodes.items.len > 0) active_nodes.items[active_nodes.items.len - 1] else null;
    }

    fn canStep(n: *const TestNode) bool {
        return switch (n.phase) {
            .init, .invoke_body, .done => true,
            .run_before, .run_before_each, .run_after, .run_after_each => !n.f.hook_pending,
            .run_children, .await_body => (n.active_children < n.concurrency and n.next_child < n.children.items.len) or (n.active_children == 0 and n.next_child >= n.children.items.len and !(n.phase == .await_body and n.f.body_pending)),
        };
    }

    fn hasActive() bool {
        if (sf.root_hook_pending) return false;
        if (active_root != null) {
            for (active_nodes.items) |n| {
                if (canStep(n)) return true;
            }
            return false;
        }
        return top_queue.items.len > 0 or (sf.root_before_ran and !sf.root_after_ran and root_hooks[1].items.len > 0);
    }

    fn writeStatus(depth: usize, ok: bool, name: []const u8, tag: []const u8, detail: []const u8) void {
        for (0..depth) |_| output.writeAll("  ") catch @panic("stdout");
        const sep: []const u8 = if (detail.len == 0) "" else if (tag.len > 0) " " else ": ";
        output.print("{s}{s}{s}{s}{s}\n", .{ if (ok) "ok - " else "not ok - ", name, tag, sep, detail }) catch @panic("stdout");
        output.flush() catch @panic("stdout");
    }

    fn flushSubtree(node: *TestNode) void {
        for (node.children.items) |ch| flushSubtree(ch);
        if (node.f.reported or node.f.filtered) return;
        node.f.reported = true;
        if (node.skip_mode == .todo) {
            return writeStatus(node.depth, true, node.name, " # TODO", node.skip_msg);
        }
        if (node.f.body_failed or node.f.child_failed) {
            return writeStatus(node.depth, false, node.name, "", node.body_err);
        }
        const is_skip = node.skip_mode == .skip;
        writeStatus(node.depth, true, node.name, if (is_skip) " # SKIP" else if (node.f.is_ef) " # EXPECTED FAILURE" else "", if (is_skip) node.skip_msg else "");
    }

    fn flushParentReady(parent: *TestNode) void {
        var cur: ?*const TestNode = parent;
        while (cur) |n| {
            const par = n.parent orelse break;
            if (par.reported_idx >= par.children.items.len or par.children.items[par.reported_idx] != n) {
                return;
            }
            cur = par;
        }
        while (parent.reported_idx < parent.children.items.len and parent.children.items[parent.reported_idx].phase == .done) : (parent.reported_idx += 1) {
            flushSubtree(parent.children.items[parent.reported_idx]);
        }
    }

    fn formatError(err_v: V) []u8 {
        defer err_v.drop();
        const s = NodeUtil.inspectToString(err_v, false);
        defer s.drop();
        return RtHelpers.dupeBytes(allocator, s.asStr().bytes);
    }

    fn findActiveNode(id: u64) ?*TestNode {
        var i = active_nodes.items.len;
        while (i > 0) : (i -= 1) {
            if (active_nodes.items[i - 1].id == id) return active_nodes.items[i - 1];
        }
        return null;
    }

    fn removeActive(node: *TestNode) void {
        var i = active_nodes.items.len;
        while (i > 0) : (i -= 1) if (active_nodes.items[i - 1] == node) {
            _ = active_nodes.orderedRemove(i - 1);
            return;
        };
    }

    fn failHookTarget(node: ?*TestNode, msg: []const u8) void {
        if (node) |n| n.markFailed(msg) else {
            sf.had_failure = true;
            writeStatus(0, false, "hook", "", msg);
        }
    }

    fn settleCb(comptime is_reject: bool) *const fn (Frame) V {
        return struct {
            fn call(frame: Frame) V {
                defer frame.releaseExtra(1);
                const val = Builtins.arg(frame.args, 0);
                const id: u64 = @intFromFloat(frame.env[0].asNum());
                const meta: u64 = @intFromFloat(frame.env[1].asNum());
                const target: ?*TestNode = if (id == 0) null else findActiveNode(id);
                if (id == 0) sf.root_hook_pending = false else if (target) |n| {
                    if ((meta & 1) != 0) {
                        if (n.hook_gen == @as(u32, @intCast(meta >> 1))) {
                            n.f.hook_pending = false;
                        }
                    } else n.f.body_pending = false;
                }
                if (!is_reject) val.drop() else {
                    const msg = formatError(val);
                    defer allocator.free(msg);
                    if (id == 0 or target != null) failHookTarget(target, msg);
                }
                return .undef;
            }
        }.call;
    }

    fn watchPromise(p_col: *Collection, node_id: u64, is_hook: bool, hook_gen: u32) void {
        const meta: u64 = (@as(u64, hook_gen) << 1) | @as(u64, @intFromBool(is_hook));
        const env = Collection.make(true, &.{ num(@floatFromInt(node_id)), num(@floatFromInt(meta)) });
        defer env.drop();
        PromiseBuiltin.attachReaction(p_col, .{
            .on_fulfilled = V.makeCall(.{ .code = settleCb(false), .arity = 1, .named = 0, .env = env.read().asCol() }),
            .on_rejected = V.makeCall(.{ .code = settleCb(true), .arity = 1, .named = 0, .env = env.read().asCol() }),
        });
    }

    fn cancelNode(node: *TestNode) void {
        node.clearTimeoutTimer();
        for (node.children.items) |ch| cancelNode(ch);
        removeActive(node);
        if (node.phase == .done) return;
        node.phase = .done;
        node.f.filtered = true;
        node.f.body_pending = false;
        node.f.hook_pending = false;
        node.releaseRefs();
        if (node.promise_col) |p| {
            node.promise_col = null;
            PromiseBuiltin.resolvePromise(p, .undef);
            p.drop();
        }
    }

    fn onTimeout(frame: Frame) V {
        defer Builtins.release(frame.args);
        const node = findActiveNode(@intFromFloat(frame.env[0].asNum())) orelse return .undef;
        node.timeout_timer_id = null;
        if (node.phase == .done or node.f.timed_out) return .undef;
        node.f.timed_out = true;
        var nb: [64]u8 = undefined;
        const msg = std.fmt.allocPrint(allocator, "test timed out after {s}ms", .{num(node.timeout_ms orelse 0).text(&nb)}) catch @panic("out of memory");
        defer allocator.free(msg);
        node.markFailed(msg);
        for (node.children.items) |ch| cancelNode(ch);
        node.active_children = 0;
        node.next_child = node.children.items.len;
        node.hook_gen += 1;
        node.f.body_pending = false;
        node.f.hook_pending = false;
        if (node.phase == .run_after or node.phase == .run_after_each) node.phase = .done else enterPhase(node, if (node.kind == .suite) .run_after else .run_after_each, true);
        return .undef;
    }

    fn armTimeout(node: *TestNode) void {
        const ms = node.timeout_ms orelse return;
        const cb = Callable.make(onTimeout, 0, 0, &.{num(@floatFromInt(node.id))});
        node.timeout_timer_id = EventLoop.scheduleTimerRaw(&.{ cb, num(ms) }, false, true, false);
    }

    fn invokeHook(cb: V, node: ?*TestNode) void {
        const prev = current_node;
        current_node = node;
        defer current_node = prev;
        const res = cb.asCall().call(&.{});
        if (pending != null) {
            res.drop();
            const msg = formatError(Flow.caught());
            defer allocator.free(msg);
            return failHookTarget(node, msg);
        }
        if (res.isCol() and res.asCol().kind == .promise) {
            defer res.drop();
            var gen: u32 = 0;
            if (node) |n| {
                n.hook_gen += 1;
                n.f.hook_pending = true;
                gen = n.hook_gen;
            } else sf.root_hook_pending = true;
            return watchPromise(res.asCol(), if (node) |n| n.id else 0, true, gen);
        }
        res.drop();
    }

    fn appendHooks(dst: *std.ArrayList(V), src: []const V) void {
        for (src) |h| dst.append(allocator, h.read()) catch @panic("out of memory");
    }

    fn collectEachHooks(node: *TestNode, is_after: bool) void {
        RtHelpers.dropList(&node.hook_stack);
        var suites: std.ArrayList(*TestNode) = .empty;
        defer suites.deinit(allocator);
        var cur = node.parent;
        while (cur) |p| : (cur = p.parent) {
            if (p.kind == .suite) suites.append(allocator, p) catch @panic("out of memory");
        }
        const slot: usize = if (is_after) 3 else 2;
        if (!is_after) appendHooks(&node.hook_stack, root_hooks[slot].items);
        var i: usize = 0;
        while (i < suites.items.len) : (i += 1) {
            appendHooks(&node.hook_stack, suites.items[if (is_after) i else suites.items.len - 1 - i].hooks[slot].items);
        }
        if (is_after) appendHooks(&node.hook_stack, root_hooks[slot].items);
    }

    fn detachNode(node: *TestNode, flush_root: bool) void {
        removeActive(node);
        if (node.parent) |par| {
            if (par.active_children > 0) par.active_children -= 1;
            flushParentReady(par);
        } else {
            if (flush_root) flushSubtree(node);
            if (active_root == node) active_root = null;
            node.deinit();
        }
    }

    fn finishNode(node: *TestNode) void {
        node.clearTimeoutTimer();
        node.phase = .done;
        node.f.is_ef = NodeTestPro.finalizeNodeChecks(node);
        const failed = node.f.body_failed or node.f.child_failed;
        const is_case = node.kind == .test_case;
        if (is_case) stats[0] += 1;
        if (node.skip_mode == .todo) {
            if (is_case) stats[4] += 1;
        } else if (failed) {
            if (is_case) stats[2] += 1;
            sf.had_failure = true;
            if (node.parent) |p| p.f.child_failed = true;
        } else if (is_case) stats[if (node.skip_mode == .skip) 3 else 1] += 1;
        const p_opt = node.promise_col;
        node.promise_col = null;
        node.releaseRefs();
        detachNode(node, true);
        if (p_opt) |p| {
            PromiseBuiltin.resolvePromise(p, .undef);
            p.drop();
        }
    }

    fn runTestBody(node: *TestNode) void {
        const tc = allocator.create(TestCtxObj) catch @panic("out of memory");
        tc.* = .{ .name = RtHelpers.dupeBytes(allocator, node.name), .owner = node };
        const ctx_v = Collection.makeTestCtx(tc);
        node.ctx_col = ctx_v.asCol();
        const fn_v = node.fn_val;
        node.fn_val = .undef;
        defer fn_v.drop();
        const prev = current_node;
        current_node = node;
        defer current_node = prev;
        if (fn_v.isCall()) {
            const res = fn_v.asCall().call(&.{ctx_v.read()});
            if (pending != null) {
                res.drop();
                const msg = formatError(Flow.caught());
                defer allocator.free(msg);
                node.markFailed(msg);
            } else if (res.isCol() and res.asCol().kind == .promise) {
                defer res.drop();
                node.f.body_pending = true;
                watchPromise(res.asCol(), node.id, false, 0);
            } else res.drop();
        }
        node.idx = 0;
        node.phase = .await_body;
    }

    fn enterPhase(node: *TestNode, next: TestNode.Phase, is_after: bool) void {
        if (node.kind == .test_case and (next == .run_before_each or next == .run_after_each)) {
            collectEachHooks(node, is_after);
        }
        node.idx = 0;
        node.phase = next;
    }

    fn skipFilteredNode(node: *TestNode) void {
        cancelNode(node);
        detachNode(node, false);
    }

    fn stepNode(node: *TestNode) void {
        const is_suite = node.kind == .suite;
        switch (node.phase) {
            .init => if (!NodeTestPro.shouldRunNode(node)) skipFilteredNode(node) else if (node.skip_mode == .skip or (is_suite and (node.skip_mode == .todo or node.f.body_failed))) finishNode(node) else {
                armTimeout(node);
                enterPhase(node, if (is_suite) .run_before else .run_before_each, false);
            },
            .run_before, .run_before_each => {
                if (node.f.hook_pending) return;
                const list = if (is_suite) node.hooks[0].items else node.hook_stack.items;
                if (node.f.body_failed) enterPhase(node, if (is_suite) .run_after else .run_after_each, true) else if (node.idx < list.len) {
                    invokeHook(list[node.idx], node);
                    node.idx += 1;
                } else {
                    if (!is_suite) RtHelpers.dropList(&node.hook_stack);
                    enterPhase(node, if (is_suite) .run_children else .invoke_body, false);
                }
            },
            .invoke_body => runTestBody(node),
            .await_body, .run_children => {
                if (node.active_children < node.concurrency and node.next_child < node.children.items.len) {
                    const ch = node.children.items[node.next_child];
                    node.next_child += 1;
                    node.active_children += 1;
                    active_nodes.append(allocator, ch) catch @panic("out of memory");
                } else if (node.active_children == 0 and node.next_child >= node.children.items.len and !(node.phase == .await_body and node.f.body_pending)) {
                    enterPhase(node, if (is_suite) .run_after else .run_after_each, true);
                }
            },
            .run_after, .run_after_each => {
                if (node.f.hook_pending) return;
                const list = if (is_suite) node.hooks[1].items else node.hook_stack.items;
                if (node.idx < list.len) {
                    invokeHook(list[node.idx], node);
                    node.idx += 1;
                } else finishNode(node);
            },
            .done => finishNode(node),
        }
    }

    fn stepRootHook(comptime slot: usize) bool {
        if (root_hook_idx < root_hooks[slot].items.len) {
            invokeHook(root_hooks[slot].items[root_hook_idx], null);
            root_hook_idx += 1;
            return true;
        }
        if (slot == 0) sf.root_before_ran = true else sf.root_after_ran = true;
        root_hook_idx = 0;
        return false;
    }

    fn poll() bool {
        if (sf.root_hook_pending or pending != null) return false;
        if (active_root == null) {
            if (top_queue.items.len > 0) {
                if (!sf.root_before_ran and stepRootHook(0)) return true;
                const root = top_queue.orderedRemove(0);
                active_root = root;
                active_nodes.append(allocator, root) catch @panic("out of memory");
            } else if (sf.root_before_ran and !sf.root_after_ran and root_hooks[1].items.len > 0) {
                _ = stepRootHook(1);
                return true;
            } else return false;
        }
        var progressed = false;
        while (pending == null and active_root != null) {
            const ready: ?*TestNode = for (active_nodes.items) |n| {
                if (canStep(n)) break n;
            } else null;
            const node = ready orelse break;
            stepNode(node);
            progressed = true;
        }
        return progressed;
    }

    fn cleanup() void {
        if (!sf.summary_printed and stats[0] > 0 and pending == null) {
            sf.summary_printed = true;
            output.print("# tests {d}\n# pass {d}\n# fail {d}\n# skipped {d}\n# todo {d}\n", .{ stats[0], stats[1], stats[2], stats[3], stats[4] }) catch @panic("stdout");
            output.flush() catch @panic("stdout");
        }
        if (active_root) |root| {
            active_root = null;
            root.deinit();
        }
        for (top_queue.items) |n| n.deinit();
        for (&root_hooks) |*h| RtHelpers.dropList(h);
        inline for (.{ &active_nodes, &top_queue, &register_stack }) |l| l.clearAndFree(allocator);
        current_node = null;
        root_hook_idx = 0;
        sf = .{ .had_failure = sf.had_failure, .summary_printed = sf.summary_printed };
    }
};
// @jex-rt:end
