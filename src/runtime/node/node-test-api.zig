// Native node:test public API, argument parsing, and context methods (NodeTest).
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const Builtins = _zls.Builtins;
const Collection = _zls.Collection;
const EventLoop = _zls.EventLoop;
const Flow = _zls.Flow;
const NodeTestMock = _zls.NodeTestMock;
const NodeTestPro = _zls.NodeTestPro;
const PromiseBuiltin = _zls.PromiseBuiltin;
const RtHelpers = _zls.RtHelpers;
const TestRuntime = _zls.TestRuntime;
const V = _zls.V;
const fail = _zls.fail;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var output: *std.Io.Writer = undefined;
var pending: ?V = null;
// @jex-zls:end

// @jex-rt:begin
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

    const Phase = enum {
        init,
        run_before,
        run_before_each,
        invoke_body,
        await_body,
        run_children,
        run_after_each,
        run_after,
        done,
    };

    const Flags = struct {
        body_pending: bool = false,
        hook_pending: bool = false,
        body_failed: bool = false,
        child_failed: bool = false,
        is_ef: bool = false,
        reported: bool = false,
        filtered: bool = false,
        timed_out: bool = false,
    };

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

pub const NodeTest = struct {
    const eq = std.mem.eql;

    const TestSpec = struct {
        name: []const u8 = "<anonymous>",
        fn_val: V = .undef,
        skip_mode: TestNode.SkipMode = .none,
        skip_msg: []const u8 = "",
        is_only: bool = false,
        expect_failure: bool = false,
        concurrency: ?usize = null,
        timeout_ms: ?f64 = null,
    };

    fn parseArgs(args: []const V, default_mode: TestNode.SkipMode) TestSpec {
        var spec = TestSpec{};
        const a0 = Builtins.arg(args, 0);
        const a1 = Builtins.arg(args, 1);
        var opts: ?*Collection = null;
        if (a0.isCall()) {
            spec.fn_val = a0;
        } else if (a0.isCol() and a0.asCol().kind == .object) {
            opts = a0.asCol();
            if (a1.isCall()) spec.fn_val = a1;
        } else if (a0.isStr()) {
            spec.name = a0.asStr().bytes;
            if (a1.isCall()) {
                spec.fn_val = a1;
            } else if (a1.isCol() and a1.asCol().kind == .object) {
                opts = a1.asCol();
                if (Builtins.arg(args, 2).isCall()) spec.fn_val = args[2];
            }
        }
        if (opts) |o| {
            const modes = .{ .{ "skip", TestNode.SkipMode.skip }, .{ "todo", TestNode.SkipMode.todo } };
            inline for (modes) |p| {
                if (spec.skip_mode == .none) {
                    if (o.lookup(p[0])) |s| {
                        if (s.isStr()) spec.skip_msg = s.asStr().bytes;
                        if (s.isStr() or (!s.isUndef() and !s.isNil() and s.truthy())) {
                            spec.skip_mode = p[1];
                        }
                    }
                }
            }
        }
        spec.is_only = NodeTestPro.parseOptFlag(opts, "only");
        spec.expect_failure = NodeTestPro.parseOptFlag(opts, "expectFailure");
        spec.concurrency = NodeTestPro.parseConcurrency(opts);
        if (pending != null) return spec;
        spec.timeout_ms = NodeTestPro.parseTimeout(opts);
        if (pending != null) return spec;
        if (spec.skip_mode == .none and default_mode != .none) spec.skip_mode = default_mode;
        return spec;
    }

    fn enqueueNode(
        kind: TestNode.Kind,
        args: []const V,
        default_mode: TestNode.SkipMode,
        explicit_parent: ?*TestNode,
        force_only: bool,
        force_ef: bool,
    ) V {
        const spec = parseArgs(args, default_mode);
        if (pending != null) return .undef;
        const p_v = Collection.makePromise();
        const node = allocator.create(TestNode) catch @panic("out of memory");
        const id = TestRuntime.next_id;
        TestRuntime.next_id += 1;
        if (force_only or spec.is_only) NodeTestPro.markOnly(id);
        if (force_ef or spec.expect_failure) NodeTestPro.markExpectFailure(id);
        const parent: ?*TestNode = explicit_parent orelse
            if (TestRuntime.register_stack.items.len > 0)
                TestRuntime.register_stack.items[TestRuntime.register_stack.items.len - 1]
            else
                null;
        const conc: usize = spec.concurrency orelse blk: {
            if (parent) |par| break :blk par.concurrency;
            break :blk 1;
        };
        node.* = .{
            .id = id,
            .kind = kind,
            .name = RtHelpers.dupeBytes(allocator, spec.name),
            .fn_val = if (spec.fn_val.isCall()) spec.fn_val.read() else .undef,
            .skip_mode = spec.skip_mode,
            .skip_msg = RtHelpers.dupeBytes(allocator, spec.skip_msg),
            .promise_col = p_v.read().asCol(),
            .parent = parent,
            .depth = if (parent) |par| par.depth + 1 else 0,
            .concurrency = conc,
            .timeout_ms = spec.timeout_ms,
        };
        if (kind == .suite and node.skip_mode == .none and node.fn_val.isCall()) {
            const suite_fn = node.fn_val;
            node.fn_val = .undef;
            defer suite_fn.drop();
            TestRuntime.register_stack.append(allocator, node) catch @panic("out of memory");
            defer _ = TestRuntime.register_stack.pop();
            suite_fn.asCall().call(&.{}).drop();
            if (pending != null) {
                const msg = TestRuntime.formatError(Flow.caught());
                defer allocator.free(msg);
                node.markFailed(msg);
            }
        }
        if (parent) |par| {
            par.children.append(allocator, node) catch @panic("out of memory");
        } else {
            TestRuntime.top_queue.append(allocator, node) catch @panic("out of memory");
        }
        return p_v;
    }

    fn registerTestEx(
        args: []const V,
        kind: TestNode.Kind,
        mode: TestNode.SkipMode,
        force_only: bool,
        force_ef: bool,
    ) V {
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
        if (!cb.isCall()) {
            return Flow.throwError("TypeError", "Hook callback must be a function");
        }
        const target =
            if (TestRuntime.register_stack.items.len > 0)
                &TestRuntime.register_stack.items[TestRuntime.register_stack.items.len - 1].hooks[slot]
            else
                &TestRuntime.root_hooks[slot];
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
        for ([_][]const u8{ "test", "skip", "todo", "diagnostic", "plan" }) |m| {
            if (eq(u8, name, m)) fail("TestContext methods require direct calls");
        }
        return .undef;
    }

    fn rejectClosedSubtest() V {
        const p = Collection.makePromise();
        PromiseBuiltin.rejectPromise(
            p.asCol(),
            Flow.makeNamedError("Error", str("Cannot create subtest after parent test has completed")),
        );
        return p;
    }

    fn ctxMethod(comptime name: []const u8, base: V, args: []const V) V {
        const tc = base.asCol().data.test_ctx.?;
        if (comptime eq(u8, name, "test")) {
            const owner = tc.owner orelse return rejectClosedSubtest();
            if (owner.f.timed_out or owner.phase == .run_after_each or owner.phase == .done) {
                return rejectClosedSubtest();
            }
            const p = enqueueNode(.test_case, args, .none, owner, false, false);
            if (pending != null) return .undef;
            NodeTestPro.recordAssertion(owner.id);
            return p;
        }
        if (comptime eq(u8, name, "plan")) return NodeTestPro.planMethod(tc, args);
        if (comptime eq(u8, name, "skip") or eq(u8, name, "todo")) {
            if (tc.owner) |owner| {
                const a0 = Builtins.arg(args, 0);
                const msg: ?[]u8 =
                    if (!a0.isUndef() and !a0.isNil())
                        RtHelpers.toWebString(a0)
                    else
                        null;
                defer if (msg) |m| allocator.free(m);
                owner.skip_mode =
                    if (comptime eq(u8, name, "skip"))
                        .skip
                    else
                        .todo;
                RtHelpers.replaceStr(&owner.skip_msg, msg orelse "");
            }
            return .undef;
        }
        if (comptime eq(u8, name, "diagnostic")) {
            const msg = RtHelpers.toWebString(Builtins.arg(args, 0));
            defer allocator.free(msg);
            for (0..if (tc.owner) |o| o.depth else 0) |_| {
                output.writeAll("  ") catch @panic("stdout");
            }
            output.print("# {s}\n", .{msg}) catch @panic("stdout");
            output.flush() catch @panic("stdout");
            return .undef;
        }
        fail("unsupported TestContext method");
    }
};
// @jex-rt:end
