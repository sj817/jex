// Native node:test Pro runtime and node:test/reporters (tap, spec, dot).
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const Builtins = _zls.Builtins;
const CallStack = _zls.CallStack;
const Collection = _zls.Collection;
const Frame = _zls.Frame;
const NodeAssert = _zls.NodeAssert;
const NodeAssertExtra = _zls.NodeAssertExtra;
const NodeTestProSnap = _zls.NodeTestProSnap;
const NodeUtil = _zls.NodeUtil;
const RtHelpers = _zls.RtHelpers;
const String = _zls.String;
const TestCtxObj = _zls.TestCtxObj;
const TestNode = _zls.TestNode;
const TestRuntime = _zls.TestRuntime;
const V = _zls.V;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var pending: ?V = null;
// @jex-zls:end

// @jex-rt:begin
pub const NodeTestPro = struct {
    const eq = std.mem.eql;
    const pushS = NodeUtil.push;
    const pushC = NodeUtil.pushCh;
    const pushFmt = NodeUtil.pushFmt;

    const TestMeta = struct {
        id: u64,
        plan_expected: ?usize = null,
        plan_actual: usize = 0,
        snap_counter: usize = 0,
        expect_failure: bool = false,
        is_only: bool = false,
    };

    const SnapPair = struct { key: []u8, val: []u8 };

    const SpecStreamBuf = struct { col_id: u64, fails: std.ArrayList(u8) = .empty };

    const RepKind = enum(u8) { tap = 0, spec = 1, dot = 2 };

    const AssertOp = enum(u8) {
        ok,
        equal,
        not_equal,
        strict_equal,
        not_strict_equal,
        deep_equal,
        not_deep_equal,
        deep_strict_equal,
        not_deep_strict_equal,
        partial_deep_strict_equal,
        throws,
        does_not_throw,
        rejects,
        does_not_reject,
        match,
        does_not_match,
        fail_op,
        if_error,
    };

    var metas: std.ArrayList(TestMeta) = .empty;
    var has_any_only: bool = false;
    var snap_store: std.ArrayList(SnapPair) = .empty;
    var fallback_snap_count: usize = 0;
    var default_serializers: std.ArrayList(V) = .empty;
    var resolve_snap_path: V = .undef;
    var loaded_snap_path: []u8 = &.{};
    var spec_streams: std.ArrayList(SpecStreamBuf) = .empty;

    fn cleanup() void {
        metas.clearAndFree(allocator);
        has_any_only = false;
        fallback_snap_count = 0;
        for (snap_store.items) |it| {
            inline for (.{ it.key, it.val }) |b| RtHelpers.freeBytes(allocator, b);
        }
        snap_store.clearAndFree(allocator);
        RtHelpers.dropList(&default_serializers);
        resolve_snap_path.replace(.undef);
        RtHelpers.adoptStr(&loaded_snap_path, &.{});
        for (spec_streams.items) |*sb| sb.fails.deinit(allocator);
        spec_streams.clearAndFree(allocator);
    }

    fn ownBuf(out: *std.ArrayList(u8)) V {
        return String.adopt(out.toOwnedSlice(allocator) catch @panic("out of memory"));
    }

    // Plan, expectFailure, and only mode helpers.
    fn metaOf(test_id: u64, create: bool) ?*TestMeta {
        for (metas.items) |*m| {
            if (m.id == test_id) return m;
        }
        if (!create) return null;
        metas.append(allocator, .{ .id = test_id }) catch @panic("out of memory");
        return &metas.items[metas.items.len - 1];
    }

    fn resolveTestId(receiver: V) ?u64 {
        if (receiver.isCol() and receiver.asCol().kind == .object) {
            if (receiver.asCol().lookup("\x00tid")) |sl| {
                if (sl.isNum() and sl.asNum() > 0) return @intFromFloat(sl.asNum());
            }
        }
        if (TestRuntime.currentNode()) |n| {
            return n.id;
        } else {
            return null;
        }
    }

    fn setPlan(test_id: u64, count_v: V) V {
        if (!count_v.isNum()) {
            return RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"count\" argument must be of type number",
            );
        }
        const n = count_v.asNum();
        if (!std.math.isFinite(n) or @trunc(n) != n) {
            return RtHelpers.throwCodeError(
                "RangeError",
                "ERR_OUT_OF_RANGE",
                "The value of \"count\" is out of range. It must be an integer",
            );
        }
        if (n < 0 or n > 4294967295.0) {
            return RtHelpers.throwCodeError(
                "RangeError",
                "ERR_OUT_OF_RANGE",
                "The value of \"count\" is out of range. It must be >= 0 && <= 4294967295",
            );
        }
        metaOf(test_id, true).?.plan_expected = @intFromFloat(n);
        return .undef;
    }

    fn planMethod(tc: *const TestCtxObj, args: []const V) V {
        if (tc.owner) |owner| {
            return setPlan(owner.id, Builtins.arg(args, 0));
        } else {
            return .undef;
        }
    }

    fn recordAssertion(test_id: u64) void {
        metaOf(test_id, true).?.plan_actual += 1;
    }

    fn checkPlan(test_id: u64) ?[]u8 {
        const m = metaOf(test_id, false) orelse return null;
        const exp = m.plan_expected orelse return null;
        if (m.plan_actual == exp) {
            return null;
        } else {
            const msg = std.fmt.allocPrint(
                allocator,
                "plan expected {d} assertions but received {d}",
                .{ exp, m.plan_actual },
            ) catch @panic("out of memory");
            return msg;
        }
    }

    fn verifyPlan(test_id: u64) V {
        const msg = checkPlan(test_id) orelse return .undef;
        const err = Collection.make(false, &.{
            str("name"),
            str("Error"),
            str("message"),
            String.adopt(msg),
            str("code"),
            str("ERR_TEST_FAILURE"),
        });
        err.asCol().is_error = true;
        CallStack.attach(err.asCol());
        pending = err;
        return .undef;
    }

    fn parseOptFlag(opts: ?*Collection, key: []const u8) bool {
        if (opts) |o| {
            return (if (o.lookup(key)) |sl| sl.truthy() else false);
        } else {
            return false;
        }
    }

    fn parseConcurrency(opts: ?*Collection) ?usize {
        const sl = (opts orelse return null).lookup("concurrency") orelse return null;
        if (sl.isUndef() or sl.isNil()) return null;
        if (sl.isBool()) {
            if (sl.asBool()) return @max(@as(usize, 2), @min(std.Thread.getCpuCount() catch 4, 4));
            return 1;
        }
        if (!sl.isNum()) {
            _ = RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"options.concurrency\" property must be one of type boolean or number",
            );
            return null;
        }
        const n = sl.asNum();
        if (!std.math.isFinite(n) or @trunc(n) != n) {
            _ = RtHelpers.throwCodeError(
                "RangeError",
                "ERR_OUT_OF_RANGE",
                "The value of \"options.concurrency\" is out of range. It must be an integer",
            );
            return null;
        }
        if (n < 1.0 or n > 4294967295.0) {
            _ = RtHelpers.throwCodeError(
                "RangeError",
                "ERR_OUT_OF_RANGE",
                "The value of \"options.concurrency\" is out of range. It must be >= 1 && <= 4294967295",
            );
            return null;
        }
        return @intFromFloat(n);
    }

    fn parseTimeout(opts: ?*Collection) ?f64 {
        const sl = (opts orelse return null).lookup("timeout") orelse return null;
        if (sl.isUndef() or sl.isNil()) return null;
        if (!sl.isNum()) {
            _ = RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"options.timeout\" property must be of type number",
            );
            return null;
        }
        const n = sl.asNum();
        if (n == std.math.inf(f64)) return null;
        if (!std.math.isFinite(n) or n < 0.0 or n > 2147483647.0) {
            _ = RtHelpers.throwCodeError(
                "RangeError",
                "ERR_OUT_OF_RANGE",
                "The value of \"options.timeout\" is out of range. It must be >= 0 && <= 2147483647",
            );
            return null;
        }
        return n;
    }

    fn markExpectFailure(test_id: u64) void {
        metaOf(test_id, true).?.expect_failure = true;
    }

    fn applyExpectFailure(node: *TestNode) bool {
        const m = metaOf(node.id, false) orelse return false;
        if (!m.expect_failure) return false;
        if (node.skip_mode != .none) return true;
        if (node.f.body_failed or node.f.child_failed) {
            node.f.body_failed = false;
            node.f.child_failed = false;
            RtHelpers.replaceStr(&node.body_err, "");
        } else node.markFailed("test was expected to fail but passed");
        return true;
    }

    fn markOnly(test_id: u64) void {
        metaOf(test_id, true).?.is_only = true;
        has_any_only = true;
    }

    fn isOnlyMode() bool {
        return has_any_only;
    }

    fn hasOnlyInSubtree(node: *const TestNode) bool {
        if (metaOf(node.id, false)) |m| {
            if (m.is_only) return true;
        }
        for (node.children.items) |ch| {
            if (hasOnlyInSubtree(ch)) return true;
        }
        return false;
    }

    fn shouldRunNode(node: *const TestNode) bool {
        if (!has_any_only or hasOnlyInSubtree(node)) return true;
        var cur = node.parent;
        while (cur) |par| : (cur = par.parent) {
            if (metaOf(par.id, false)) |m| {
                if (m.is_only) {
                    if (node.parent) |p| {
                        for (p.children.items) |sib| {
                            if (hasOnlyInSubtree(sib)) return false;
                        }
                    }
                    return true;
                }
            }
        }
        return false;
    }

    fn finalizeNodeChecks(node: *TestNode) bool {
        if (!node.f.body_failed and node.skip_mode == .none) {
            if (checkPlan(node.id)) |msg| {
                defer allocator.free(msg);
                node.markFailed(msg);
            }
        }
        const is_ef = applyExpectFailure(node);
        for (metas.items, 0..) |m, idx| if (m.id == node.id) {
            if (!m.is_only) {
                _ = metas.swapRemove(idx);
            }
            break;
        };
        return is_ef;
    }

    // t.assert object & snapshot store.
    fn assertThunk(comptime op: AssertOp) *const fn (Frame) V {
        return struct {
            fn call(frame: Frame) V {
                if (resolveTestId(frame.receiver)) |tid| recordAssertion(tid);
                return switch (op) {
                    .ok => NodeAssert.ok(frame.args),
                    .equal, .not_equal, .strict_equal, .not_strict_equal => NodeAssert.equal(
                        frame.args,
                        op == .strict_equal or op == .not_strict_equal,
                        op == .not_equal or op == .not_strict_equal,
                    ),
                    .deep_equal,
                    .not_deep_equal,
                    .deep_strict_equal,
                    .not_deep_strict_equal,
                    => NodeAssert.deep(
                        frame.args,
                        op == .deep_strict_equal or op == .not_deep_strict_equal,
                        op == .not_deep_equal or op == .not_deep_strict_equal,
                    ),
                    .partial_deep_strict_equal => NodeAssertExtra.partialDeepStrictEqual(frame.args),
                    .throws, .does_not_throw => NodeAssert.throwsCheck(frame.args, op == .throws),
                    .rejects, .does_not_reject => NodeAssert.rejectsCheck(frame.args, op == .rejects),
                    .match, .does_not_match => NodeAssert.matchCheck(frame.args, op == .match),
                    .fail_op => NodeAssert.failCall(frame.args),
                    .if_error => NodeAssert.ifError(frame.args),
                };
            }
        }.call;
    }

    fn makeAssertObj(tc: *const TestCtxObj) V {
        const specs = .{
            .{ "ok", AssertOp.ok, 2 },
            .{ "equal", AssertOp.equal, 3 },
            .{ "notEqual", AssertOp.not_equal, 3 },
            .{ "strictEqual", AssertOp.strict_equal, 3 },
            .{ "notStrictEqual", AssertOp.not_strict_equal, 3 },
            .{ "deepEqual", AssertOp.deep_equal, 3 },
            .{ "notDeepEqual", AssertOp.not_deep_equal, 3 },
            .{ "deepStrictEqual", AssertOp.deep_strict_equal, 3 },
            .{ "notDeepStrictEqual", AssertOp.not_deep_strict_equal, 3 },
            .{ "partialDeepStrictEqual", AssertOp.partial_deep_strict_equal, 3 },
            .{ "throws", AssertOp.throws, 3 },
            .{ "doesNotThrow", AssertOp.does_not_throw, 3 },
            .{ "rejects", AssertOp.rejects, 3 },
            .{ "doesNotReject", AssertOp.does_not_reject, 3 },
            .{ "match", AssertOp.match, 3 },
            .{ "doesNotMatch", AssertOp.does_not_match, 3 },
            .{ "fail", AssertOp.fail_op, 1 },
            .{ "ifError", AssertOp.if_error, 1 },
        };
        var pairs: [(specs.len + 3) * 2]V = undefined;
        const tid: f64 =
            if (tc.owner) |o|
                @floatFromInt(o.id)
            else if (TestRuntime.currentNode()) |n|
                @floatFromInt(n.id)
            else
                0;
        pairs[0..4].* = .{ str("\x00snap_name"), RtHelpers.makeStr(tc.name), str("\x00tid"), num(tid) };
        inline for (specs, 0..) |sp, i| pairs[4 + i * 2 ..][0..2].* = .{
            str(sp[0]),
            V.makeCall(.{ .code = assertThunk(sp[1]), .arity = sp[2], .named = 0, .env = null }),
        };
        pairs[4 + specs.len * 2 ..][0..2].* = .{
            str("snapshot"),
            V.makeCall(.{ .code = snapshotThunk, .arity = 2, .named = 0, .env = null }),
        };
        return Collection.make(false, &pairs);
    }

    const upsertSnap = NodeTestProSnap.upsertSnap;
    const readTpl = NodeTestProSnap.readTpl;
    const syncSnapFile = NodeTestProSnap.syncSnapFile;
    const snapArgErr = NodeTestProSnap.snapArgErr;
    const serializeValue = NodeTestProSnap.serializeValue;
    const snapshotThunk = NodeTestProSnap.snapshotThunk;
};
// @jex-rt:end
