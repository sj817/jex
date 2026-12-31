// Native node:test runtime: TestCtxObj, bounded-concurrency test/suite/hook runner, timeout, and deterministic TAP output.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const Builtins = _zls.Builtins;
const Callable = _zls.Callable;
const Collection = _zls.Collection;
const EventLoop = _zls.EventLoop;
const Flow = _zls.Flow;
const Frame = _zls.Frame;
const NodeTestMock = _zls.NodeTestMock;
const NodeTestPro = _zls.NodeTestPro;
const NodeUtil = _zls.NodeUtil;
const PromiseBuiltin = _zls.PromiseBuiltin;
const RtHelpers = _zls.RtHelpers;
const V = _zls.V;
const fail = _zls.fail;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var output: *std.Io.Writer = undefined;
var pending: ?V = null;
// @jex-zls:end
pub const TestCtxObj = struct {
    name: []u8,
    owner: ?*TestNode = null,

    fn deinit(self: *TestCtxObj) void {
        RtHelpers.freeBytes(allocator, self.name);
        allocator.destroy(self);
    }
    fn reaches(self: *const TestCtxObj, target: *Collection) bool {
        _ = .{ self, target };
        return false;
    }
};

pub const TestNode = struct {
    const Kind = enum { test_case, suite };
    const SkipMode = enum { none, skip, todo };
    const Phase = enum { init, run_before, run_before_each, invoke_body, await_body, run_children, run_after_each, run_after, done };
    const Flags = struct { body_pending: bool = false, hook_pending: bool = false, body_failed: bool = false, child_failed: bool = false, is_ef: bool = false, reported: bool = false, filtered: bool = false, timed_out: bool = false };

    id: u64,
    kind: Kind,
    name: []u8,
    fn_val: V = .undef,
    skip_mode: SkipMode = .none,
    skip_msg: []u8 = &.{},
    promise_col: ?*Collection = null,
    parent: ?*TestNode = null,
    depth: usize = 0,
    concurrency: usize = 1,
    timeout_ms: ?f64 = null,
    timeout_timer_id: ?u64 = null,
    children: std.ArrayList(*TestNode) = .empty,
    hooks: [4]std.ArrayList(V) = @splat(.empty), // 0=before, 1=after, 2=beforeEach, 3=afterEach
    hook_stack: std.ArrayList(V) = .empty,
    phase: Phase = .init,
    idx: usize = 0,
    next_child: usize = 0,
    active_children: usize = 0,
    reported_idx: usize = 0,
    hook_gen: u32 = 0,
    ctx_col: ?*Collection = null,
    f: Flags = .{},
    body_err: []u8 = &.{},

    fn releaseRefs(self: *TestNode) void {
        if (self.ctx_col) |c| {
            c.data.test_ctx.?.owner = null;
            c.drop();
            self.ctx_col = null;
        }
        self.fn_val.replace(.undef);
        for (&self.hooks) |*h| RtHelpers.dropList(h);
        RtHelpers.dropList(&self.hook_stack);
    }
    fn clearTimeoutTimer(self: *TestNode) void {
        if (self.timeout_timer_id) |tid| {
            self.timeout_timer_id = null;
            EventLoop.clearTimerById(tid);
        }
    }
    fn deinit(self: *TestNode) void {
        self.clearTimeoutTimer();
        self.releaseRefs();
        if (self.promise_col) |p| p.drop();
        self.promise_col = null;
        for (self.children.items) |ch| ch.deinit();
        self.children.deinit(allocator);
        inline for (.{ self.name, self.skip_msg, self.body_err }) |s| RtHelpers.freeBytes(allocator, s);
        allocator.destroy(self);
    }
    fn markFailed(self: *TestNode, msg: []const u8) void {
        if (self.f.body_failed) return;
        self.f.body_failed = true;
        RtHelpers.replaceStr(&self.body_err, msg);
    }
};

pub const TestRuntime = struct {
    const StateFlags = struct { root_before_ran: bool = false, root_after_ran: bool = false, root_hook_pending: bool = false, had_failure: bool = false, summary_printed: bool = false };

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
            for (active_nodes.items) |n| if (canStep(n)) return true;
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
        if (node.skip_mode == .todo) return writeStatus(node.depth, true, node.name, " # TODO", node.skip_msg);
        if (node.f.body_failed or node.f.child_failed) return writeStatus(node.depth, false, node.name, "", node.body_err);
        const is_skip = node.skip_mode == .skip;
        writeStatus(node.depth, true, node.name, if (is_skip) " # SKIP" else if (node.f.is_ef) " # EXPECTED FAILURE" else "", if (is_skip) node.skip_msg else "");
    }
    fn flushParentReady(parent: *TestNode) void {
        var cur: ?*const TestNode = parent;
        while (cur) |n| {
            const par = n.parent orelse break;
            if (par.reported_idx >= par.children.items.len or par.children.items[par.reported_idx] != n) return;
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
        return RtHelpers.dupeBytes(allocator, s.str.bytes);
    }
    fn findActiveNode(id: u64) ?*TestNode {
        var i = active_nodes.items.len;
        while (i > 0) : (i -= 1) if (active_nodes.items[i - 1].id == id) return active_nodes.items[i - 1];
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
                const id: u64 = @intFromFloat(frame.env[0].num);
                const meta: u64 = @intFromFloat(frame.env[1].num);
                const target: ?*TestNode = if (id == 0) null else findActiveNode(id);
                if (id == 0) sf.root_hook_pending = false else if (target) |n| {
                    if ((meta & 1) != 0) {
                        if (n.hook_gen == @as(u32, @intCast(meta >> 1))) n.f.hook_pending = false;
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
            .on_fulfilled = .{ .callable = .{ .code = settleCb(false), .arity = 1, .named = 0, .env = env.read().collection } },
            .on_rejected = .{ .callable = .{ .code = settleCb(true), .arity = 1, .named = 0, .env = env.read().collection } },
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
        const node = findActiveNode(@intFromFloat(frame.env[0].num)) orelse return .undef;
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
        const res = cb.callable.call(&.{});
        if (pending != null) {
            res.drop();
            const msg = formatError(Flow.caught());
            defer allocator.free(msg);
            return failHookTarget(node, msg);
        }
        if (res == .collection and res.collection.kind == .promise) {
            defer res.drop();
            var gen: u32 = 0;
            if (node) |n| {
                n.hook_gen += 1;
                n.f.hook_pending = true;
                gen = n.hook_gen;
            } else sf.root_hook_pending = true;
            return watchPromise(res.collection, if (node) |n| n.id else 0, true, gen);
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
        while (cur) |p| : (cur = p.parent) if (p.kind == .suite) suites.append(allocator, p) catch @panic("out of memory");
        const slot: usize = if (is_after) 3 else 2;
        if (!is_after) appendHooks(&node.hook_stack, root_hooks[slot].items);
        var i: usize = 0;
        while (i < suites.items.len) : (i += 1) appendHooks(&node.hook_stack, suites.items[if (is_after) i else suites.items.len - 1 - i].hooks[slot].items);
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
        node.ctx_col = ctx_v.collection;
        const fn_v = node.fn_val;
        node.fn_val = .undef;
        defer fn_v.drop();
        const prev = current_node;
        current_node = node;
        defer current_node = prev;
        if (fn_v == .callable) {
            const res = fn_v.callable.call(&.{ctx_v.read()});
            if (pending != null) {
                res.drop();
                const msg = formatError(Flow.caught());
                defer allocator.free(msg);
                node.markFailed(msg);
            } else if (res == .collection and res.collection.kind == .promise) {
                defer res.drop();
                node.f.body_pending = true;
                watchPromise(res.collection, node.id, false, 0);
            } else res.drop();
        }
        node.idx = 0;
        node.phase = .await_body;
    }
    fn enterPhase(node: *TestNode, next: TestNode.Phase, is_after: bool) void {
        if (node.kind == .test_case and (next == .run_before_each or next == .run_after_each)) collectEachHooks(node, is_after);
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

pub const NodeTest = struct {
    const eq = std.mem.eql;
    const TestSpec = struct { name: []const u8 = "<anonymous>", fn_val: V = .undef, skip_mode: TestNode.SkipMode = .none, skip_msg: []const u8 = "", is_only: bool = false, expect_failure: bool = false, concurrency: ?usize = null, timeout_ms: ?f64 = null };

    fn parseArgs(args: []const V, default_mode: TestNode.SkipMode) TestSpec {
        var spec = TestSpec{};
        const a0 = Builtins.arg(args, 0);
        const a1 = Builtins.arg(args, 1);
        var opts: ?*Collection = null;
        if (a0 == .callable) spec.fn_val = a0 else if (a0 == .collection and a0.collection.kind == .object) {
            opts = a0.collection;
            if (a1 == .callable) spec.fn_val = a1;
        } else if (a0 == .str) {
            spec.name = a0.str.bytes;
            if (a1 == .callable) spec.fn_val = a1 else if (a1 == .collection and a1.collection.kind == .object) {
                opts = a1.collection;
                if (Builtins.arg(args, 2) == .callable) spec.fn_val = args[2];
            }
        }
        if (opts) |o| inline for (.{ .{ "skip", TestNode.SkipMode.skip }, .{ "todo", TestNode.SkipMode.todo } }) |p| {
            if (spec.skip_mode == .none) if (o.lookup(p[0])) |s| {
                if (s.* == .str) spec.skip_msg = s.str.bytes;
                if (s.* == .str or (s.* != .undef and s.* != .nil and s.truthy())) spec.skip_mode = p[1];
            };
        };
        spec.is_only = NodeTestPro.parseOptFlag(opts, "only");
        spec.expect_failure = NodeTestPro.parseOptFlag(opts, "expectFailure");
        spec.concurrency = NodeTestPro.parseConcurrency(opts);
        if (pending != null) return spec;
        spec.timeout_ms = NodeTestPro.parseTimeout(opts);
        if (pending != null) return spec;
        if (spec.skip_mode == .none and default_mode != .none) spec.skip_mode = default_mode;
        return spec;
    }
    fn enqueueNode(kind: TestNode.Kind, args: []const V, default_mode: TestNode.SkipMode, explicit_parent: ?*TestNode, force_only: bool, force_ef: bool) V {
        const spec = parseArgs(args, default_mode);
        if (pending != null) return .undef;
        const p_v = Collection.makePromise();
        const node = allocator.create(TestNode) catch @panic("out of memory");
        const id = TestRuntime.next_id;
        TestRuntime.next_id += 1;
        if (force_only or spec.is_only) NodeTestPro.markOnly(id);
        if (force_ef or spec.expect_failure) NodeTestPro.markExpectFailure(id);
        const parent: ?*TestNode = explicit_parent orelse if (TestRuntime.register_stack.items.len > 0) TestRuntime.register_stack.items[TestRuntime.register_stack.items.len - 1] else null;
        const conc: usize = spec.concurrency orelse if (parent) |par| par.concurrency else 1;
        node.* = .{ .id = id, .kind = kind, .name = RtHelpers.dupeBytes(allocator, spec.name), .fn_val = if (spec.fn_val == .callable) spec.fn_val.read() else .undef, .skip_mode = spec.skip_mode, .skip_msg = RtHelpers.dupeBytes(allocator, spec.skip_msg), .promise_col = p_v.read().collection, .parent = parent, .depth = if (parent) |par| par.depth + 1 else 0, .concurrency = conc, .timeout_ms = spec.timeout_ms };
        if (kind == .suite and node.skip_mode == .none and node.fn_val == .callable) {
            const suite_fn = node.fn_val;
            node.fn_val = .undef;
            defer suite_fn.drop();
            TestRuntime.register_stack.append(allocator, node) catch @panic("out of memory");
            defer _ = TestRuntime.register_stack.pop();
            suite_fn.callable.call(&.{}).drop();
            if (pending != null) {
                const msg = TestRuntime.formatError(Flow.caught());
                defer allocator.free(msg);
                node.markFailed(msg);
            }
        }
        if (parent) |par| par.children.append(allocator, node) catch @panic("out of memory") else TestRuntime.top_queue.append(allocator, node) catch @panic("out of memory");
        return p_v;
    }
    fn registerTestEx(args: []const V, kind: TestNode.Kind, mode: TestNode.SkipMode, force_only: bool, force_ef: bool) V {
        if (!use_arc) fail("node:test requires ARC");
        defer Builtins.release(args);
        return enqueueNode(kind, args, mode, null, force_only, force_ef);
    }
    fn registerTest(args: []const V, kind: TestNode.Kind, mode: TestNode.SkipMode) V {
        return registerTestEx(args, kind, mode, false, false);
    }
    fn testFn(args: []const V) V {
        return registerTest(args, .test_case, .none);
    }
    fn testOnly(args: []const V) V {
        return registerTestEx(args, .test_case, .none, true, false);
    }
    fn testExpectFailure(args: []const V) V {
        return registerTestEx(args, .test_case, .none, false, true);
    }
    fn describeFn(args: []const V) V {
        return registerTest(args, .suite, .none);
    }
    fn describeOnly(args: []const V) V {
        return registerTestEx(args, .suite, .none, true, false);
    }
    fn describeExpectFailure(args: []const V) V {
        return registerTestEx(args, .suite, .none, false, true);
    }
    fn registerHook(args: []const V, slot: usize) V {
        if (!use_arc) fail("node:test requires ARC");
        defer Builtins.release(args);
        const cb = Builtins.arg(args, 0);
        if (cb != .callable) return Flow.throwError("TypeError", "Hook callback must be a function");
        const target = if (TestRuntime.register_stack.items.len > 0) &TestRuntime.register_stack.items[TestRuntime.register_stack.items.len - 1].hooks[slot] else &TestRuntime.root_hooks[slot];
        target.append(allocator, cb.read()) catch @panic("out of memory");
        return .undef;
    }
    fn beforeFn(args: []const V) V {
        return registerHook(args, 0);
    }
    fn afterFn(args: []const V) V {
        return registerHook(args, 1);
    }
    fn beforeEachFn(args: []const V) V {
        return registerHook(args, 2);
    }
    fn afterEachFn(args: []const V) V {
        return registerHook(args, 3);
    }
    fn ctxGetProperty(tc: *const TestCtxObj, name: []const u8) V {
        if (eq(u8, name, "name")) return RtHelpers.makeStr(tc.name);
        if (eq(u8, name, "mock")) return NodeTestMock.makeTrackerObj();
        if (eq(u8, name, "assert")) return NodeTestPro.makeAssertObj(tc);
        for ([_][]const u8{ "test", "skip", "todo", "diagnostic", "plan" }) |m| if (eq(u8, name, m)) fail("TestContext methods require direct calls");
        return .undef;
    }
    fn rejectClosedSubtest() V {
        const p = Collection.makePromise();
        PromiseBuiltin.rejectPromise(p.collection, Flow.makeNamedError("Error", str("Cannot create subtest after parent test has completed")));
        return p;
    }
    fn ctxMethod(comptime name: []const u8, base: V, args: []const V) V {
        const tc = base.collection.data.test_ctx.?;
        if (comptime eq(u8, name, "test")) {
            const owner = tc.owner orelse return rejectClosedSubtest();
            if (owner.f.timed_out or owner.phase == .run_after_each or owner.phase == .done) return rejectClosedSubtest();
            const p = enqueueNode(.test_case, args, .none, owner, false, false);
            if (pending != null) return .undef;
            NodeTestPro.recordAssertion(owner.id);
            return p;
        }
        if (comptime eq(u8, name, "plan")) return NodeTestPro.planMethod(tc, args);
        if (comptime eq(u8, name, "skip") or eq(u8, name, "todo")) {
            if (tc.owner) |owner| {
                const a0 = Builtins.arg(args, 0);
                const msg: ?[]u8 = if (a0 != .undef and a0 != .nil) RtHelpers.toWebString(a0) else null;
                defer if (msg) |m| allocator.free(m);
                owner.skip_mode = if (comptime eq(u8, name, "skip")) .skip else .todo;
                RtHelpers.replaceStr(&owner.skip_msg, msg orelse "");
            }
            return .undef;
        }
        if (comptime eq(u8, name, "diagnostic")) {
            const msg = RtHelpers.toWebString(Builtins.arg(args, 0));
            defer allocator.free(msg);
            for (0..if (tc.owner) |o| o.depth else 0) |_| output.writeAll("  ") catch @panic("stdout");
            output.print("# {s}\n", .{msg}) catch @panic("stdout");
            output.flush() catch @panic("stdout");
            return .undef;
        }
        fail("unsupported TestContext method");
    }
};
