// Native node:test runtime: TestCtxObj, sequential test/suite/hook runner, and deterministic TAP output.
const TestCtxObj = struct {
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

const TestNode = struct {
    const Kind = enum { test_case, suite };
    const SkipMode = enum { none, skip, todo };
    const Phase = enum { init, run_before, run_before_each, invoke_body, await_body, run_children, run_after_each, run_after, done };
    const Flags = struct { body_pending: bool = false, hook_pending: bool = false, body_failed: bool = false, child_failed: bool = false };

    id: u64,
    kind: Kind,
    name: []u8,
    fn_val: V = .undef,
    skip_mode: SkipMode = .none,
    skip_msg: []u8 = &.{},
    promise_col: ?*Collection = null,
    parent: ?*TestNode = null,
    depth: usize = 0,
    children: std.ArrayList(*TestNode) = .empty,
    hooks: [4]std.ArrayList(V) = @splat(.empty), // 0=before, 1=after, 2=beforeEach, 3=afterEach
    hook_stack: std.ArrayList(V) = .empty,
    phase: Phase = .init,
    idx: usize = 0,
    ctx_col: ?*Collection = null,
    f: Flags = .{},
    body_err: []u8 = &.{},

    fn releaseRefs(self: *TestNode) void {
        if (self.ctx_col) |c| {
            c.test_ctx.?.owner = null;
            c.drop();
            self.ctx_col = null;
        }
        self.fn_val.replace(.undef);
        for (&self.hooks) |*h| RtHelpers.dropList(h);
        RtHelpers.dropList(&self.hook_stack);
    }
    fn deinit(self: *TestNode) void {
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

const TestRuntime = struct {
    const StateFlags = struct { root_before_ran: bool = false, root_after_ran: bool = false, root_hook_pending: bool = false, had_failure: bool = false, summary_printed: bool = false };

    var next_id: u64 = 1;
    var top_queue: std.ArrayList(*TestNode) = .empty;
    var exec_stack: std.ArrayList(*TestNode) = .empty;
    var register_stack: std.ArrayList(*TestNode) = .empty;
    var root_hooks: [4]std.ArrayList(V) = @splat(.empty);
    var root_hook_idx: usize = 0;
    var stats: [5]usize = .{ 0, 0, 0, 0, 0 }; // total, pass, fail, skip, todo
    var sf: StateFlags = .{};

    fn hasFailure() bool {
        return sf.had_failure;
    }
    fn hasActive() bool {
        if (sf.root_hook_pending) return false;
        if (exec_stack.items.len > 0) {
            const top = exec_stack.items[exec_stack.items.len - 1];
            if (top.f.hook_pending) return false;
            return if (top.phase == .await_body) top.idx < top.children.items.len or !top.f.body_pending else true;
        }
        return top_queue.items.len > 0 or (sf.root_before_ran and !sf.root_after_ran and root_hooks[1].items.len > 0);
    }
    fn writeStatus(depth: usize, ok: bool, name: []const u8, tag: []const u8, detail: []const u8) void {
        for (0..depth) |_| output.writeAll("  ") catch @panic("stdout");
        const sep: []const u8 = if (detail.len == 0) "" else if (tag.len > 0) " " else ": ";
        output.print("{s}{s}{s}{s}{s}\n", .{ if (ok) "ok - " else "not ok - ", name, tag, sep, detail }) catch @panic("stdout");
        output.flush() catch @panic("stdout");
    }
    fn formatError(err_v: V) []u8 {
        defer err_v.drop();
        const s = NodeUtil.inspectToString(err_v, false);
        defer s.drop();
        return RtHelpers.dupeBytes(allocator, s.str.bytes);
    }
    fn findActiveNode(id: u64) ?*TestNode {
        var i = exec_stack.items.len;
        while (i > 0) : (i -= 1) if (exec_stack.items[i - 1].id == id) return exec_stack.items[i - 1];
        return null;
    }
    fn failHookTarget(node: ?*TestNode, msg: []const u8) void {
        if (node) |n| n.markFailed(msg) else {
            sf.had_failure = true;
            writeStatus(0, false, "hook", "", msg);
        }
    }
    fn onSettle(frame: Frame) V {
        defer frame.releaseExtra(1);
        const val = Builtins.arg(frame.args, 0);
        const id: u64 = @intFromFloat(frame.env[0].num);
        const tag: u8 = @intFromFloat(frame.env[1].num); // bit0=is_reject, bit1=is_hook
        const target: ?*TestNode = if (id == 0) null else findActiveNode(id);
        if (id == 0) sf.root_hook_pending = false else if (target) |n| {
            if ((tag & 2) != 0) n.f.hook_pending = false else n.f.body_pending = false;
        }
        if ((tag & 1) == 0) {
            val.drop();
        } else {
            const msg = formatError(val);
            defer allocator.free(msg);
            if (id == 0 or target != null) failHookTarget(target, msg);
        }
        return .undef;
    }
    fn watchPromise(p_col: *Collection, node_id: u64, is_hook: bool) void {
        const base: f64 = if (is_hook) 2 else 0;
        const id_v = num(@floatFromInt(node_id));
        PromiseBuiltin.attachReaction(p_col, .{ .on_fulfilled = Callable.make(onSettle, 1, 0, &.{ id_v, num(base) }), .on_rejected = Callable.make(onSettle, 1, 0, &.{ id_v, num(base + 1) }) });
    }
    fn invokeHook(cb: V, node: ?*TestNode) void {
        const res = cb.callable.call(&.{});
        if (pending != null) {
            res.drop();
            const msg = formatError(Flow.caught());
            defer allocator.free(msg);
            return failHookTarget(node, msg);
        }
        if (res == .collection and res.collection.kind == .promise) {
            defer res.drop();
            if (node) |n| n.f.hook_pending = true else sf.root_hook_pending = true;
            return watchPromise(res.collection, if (node) |n| n.id else 0, true);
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
    fn finishNode(node: *TestNode) void {
        node.phase = .done;
        const is_ef = NodeTestPro.finalizeNodeChecks(node);
        const failed = node.f.body_failed or node.f.child_failed;
        const is_case = node.kind == .test_case;
        if (is_case) stats[0] += 1;
        if (node.skip_mode == .todo) {
            if (is_case) stats[4] += 1;
            writeStatus(node.depth, true, node.name, " # TODO", node.skip_msg);
        } else if (failed) {
            if (is_case) stats[2] += 1;
            sf.had_failure = true;
            if (node.parent) |p| p.f.child_failed = true;
            writeStatus(node.depth, false, node.name, "", node.body_err);
        } else {
            const is_skip = node.skip_mode == .skip;
            if (is_case) stats[if (is_skip) 3 else 1] += 1;
            const tag: []const u8 = if (is_skip) " # SKIP" else if (is_ef) " # EXPECTED FAILURE" else "";
            writeStatus(node.depth, true, node.name, tag, if (is_skip) node.skip_msg else "");
        }
        const p_opt = node.promise_col;
        node.promise_col = null;
        node.releaseRefs();
        _ = exec_stack.pop();
        if (node.parent == null) node.deinit();
        if (p_opt) |p| {
            PromiseBuiltin.resolvePromise(p, .undef);
            p.drop();
        }
        if (pending == null) Microtasks.drainTick();
    }
    fn runTestBody(node: *TestNode) void {
        const tc = allocator.create(TestCtxObj) catch @panic("out of memory");
        tc.* = .{ .name = RtHelpers.dupeBytes(allocator, node.name), .owner = node };
        const ctx_v = Collection.makeTestCtx(tc);
        node.ctx_col = ctx_v.collection;
        const fn_v = node.fn_val;
        node.fn_val = .undef;
        defer fn_v.drop();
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
                watchPromise(res.collection, node.id, false);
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
    fn resolveFiltered(node: *TestNode) void {
        node.phase = .done;
        for (node.children.items) |ch| resolveFiltered(ch);
        node.releaseRefs();
        if (node.promise_col) |p| {
            node.promise_col = null;
            PromiseBuiltin.resolvePromise(p, .undef);
            p.drop();
        }
    }
    fn skipFilteredNode(node: *TestNode) void {
        _ = exec_stack.pop();
        resolveFiltered(node);
        if (node.parent == null) node.deinit();
        if (pending == null) Microtasks.drainTick();
    }
    fn stepNode(node: *TestNode) bool {
        const is_suite = node.kind == .suite;
        switch (node.phase) {
            .init => if (!NodeTestPro.shouldRunNode(node)) skipFilteredNode(node) else if (node.skip_mode == .skip or (is_suite and (node.skip_mode == .todo or node.f.body_failed))) finishNode(node) else enterPhase(node, if (is_suite) .run_before else .run_before_each, false),
            .run_before, .run_before_each => {
                if (node.f.hook_pending) return false;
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
                if (node.idx < node.children.items.len) {
                    exec_stack.append(allocator, node.children.items[node.idx]) catch @panic("out of memory");
                    node.idx += 1;
                } else if (node.phase == .await_body and node.f.body_pending) return false else enterPhase(node, if (is_suite) .run_after else .run_after_each, true);
            },
            .run_after, .run_after_each => {
                if (node.f.hook_pending) return false;
                const list = if (is_suite) node.hooks[1].items else node.hook_stack.items;
                if (node.idx < list.len) {
                    invokeHook(list[node.idx], node);
                    node.idx += 1;
                } else finishNode(node);
            },
            .done => finishNode(node),
        }
        return true;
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
        if (exec_stack.items.len > 0) return stepNode(exec_stack.items[exec_stack.items.len - 1]);
        if (top_queue.items.len > 0) {
            if (!sf.root_before_ran and stepRootHook(0)) return true;
            exec_stack.append(allocator, top_queue.orderedRemove(0)) catch @panic("out of memory");
            return true;
        }
        if (sf.root_before_ran and !sf.root_after_ran and root_hooks[1].items.len > 0) {
            _ = stepRootHook(1);
            return true;
        }
        return false;
    }
    fn cleanup() void {
        if (!sf.summary_printed and stats[0] > 0 and pending == null) {
            sf.summary_printed = true;
            output.print("# tests {d}\n# pass {d}\n# fail {d}\n# skipped {d}\n# todo {d}\n", .{ stats[0], stats[1], stats[2], stats[3], stats[4] }) catch @panic("stdout");
            output.flush() catch @panic("stdout");
        }
        while (exec_stack.pop()) |n| if (n.parent == null) n.deinit();
        for (top_queue.items) |n| n.deinit();
        for (&root_hooks) |*h| RtHelpers.dropList(h);
        inline for (.{ &exec_stack, &top_queue, &register_stack }) |l| l.clearAndFree(allocator);
        root_hook_idx = 0;
        sf = .{ .had_failure = sf.had_failure, .summary_printed = sf.summary_printed };
    }
};

const NodeTest = struct {
    const eq = std.mem.eql;
    const TestSpec = struct { name: []const u8 = "<anonymous>", fn_val: V = .undef, skip_mode: TestNode.SkipMode = .none, skip_msg: []const u8 = "", is_only: bool = false, expect_failure: bool = false };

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
        if (spec.skip_mode == .none and default_mode != .none) spec.skip_mode = default_mode;
        return spec;
    }
    fn enqueueNode(kind: TestNode.Kind, args: []const V, default_mode: TestNode.SkipMode, explicit_parent: ?*TestNode, force_only: bool, force_ef: bool) V {
        const spec = parseArgs(args, default_mode);
        const p_v = Collection.makePromise();
        const node = allocator.create(TestNode) catch @panic("out of memory");
        const id = TestRuntime.next_id;
        TestRuntime.next_id += 1;
        if (force_only or spec.is_only) NodeTestPro.markOnly(id);
        if (force_ef or spec.expect_failure) NodeTestPro.markExpectFailure(id);
        const parent: ?*TestNode = explicit_parent orelse if (TestRuntime.register_stack.items.len > 0) TestRuntime.register_stack.items[TestRuntime.register_stack.items.len - 1] else null;
        node.* = .{ .id = id, .kind = kind, .name = RtHelpers.dupeBytes(allocator, spec.name), .fn_val = if (spec.fn_val == .callable) spec.fn_val.read() else .undef, .skip_mode = spec.skip_mode, .skip_msg = RtHelpers.dupeBytes(allocator, spec.skip_msg), .promise_col = p_v.read().collection, .parent = parent, .depth = if (parent) |par| par.depth + 1 else 0 };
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
        if (eq(u8, name, "assert")) return NodeTestPro.makeAssertObj(tc.name);
        for ([_][]const u8{ "test", "skip", "todo", "diagnostic", "plan" }) |m| if (eq(u8, name, m)) fail("TestContext methods require direct calls");
        return .undef;
    }
    fn ctxMethod(comptime name: []const u8, base: V, args: []const V) V {
        const tc = base.collection.test_ctx.?;
        if (comptime eq(u8, name, "test")) {
            const owner = tc.owner orelse {
                const p = Collection.makePromise();
                PromiseBuiltin.rejectPromise(p.collection, Flow.makeNamedError("Error", str("Cannot create subtest after parent test has completed")));
                return p;
            };
            const p = enqueueNode(.test_case, args, .none, owner, false, false);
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
