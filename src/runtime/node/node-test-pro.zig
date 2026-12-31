// Native node:test Pro runtime (t.assert, t.plan, snapshot, expectFailure, only) and node:test/reporters (tap, spec, dot).
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const feat = _zls.feat;
const AsyncIterOps = _zls.AsyncIterOps;
const Builtins = _zls.Builtins;
const CallStack = _zls.CallStack;
const Collection = _zls.Collection;
const Flow = _zls.Flow;
const Frame = _zls.Frame;
const GeneratorOps = _zls.GeneratorOps;
const Iterator = _zls.Iterator;
const JsonBuiltin = _zls.JsonBuiltin;
const NodeAssert = _zls.NodeAssert;
const NodeAssertExtra = _zls.NodeAssertExtra;
const NodeStreamObj = _zls.NodeStreamObj;
const NodeUtil = _zls.NodeUtil;
const PromiseBuiltin = _zls.PromiseBuiltin;
const RtHelpers = _zls.RtHelpers;
const StreamRuntime = _zls.StreamRuntime;
const String = _zls.String;
const SymbolRuntime = _zls.SymbolRuntime;
const TestCtxObj = _zls.TestCtxObj;
const TestNode = _zls.TestNode;
const TestRuntime = _zls.TestRuntime;
const V = _zls.V;
const boolean = _zls.boolean;
const fail = _zls.fail;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var argv: []const [:0]const u8 = &.{};
var global_io: std.Io = undefined;
var pending: ?V = null;
// @jex-zls:end
pub const NodeTestPro = struct {
    const eq = std.mem.eql;
    const pushS = NodeUtil.push;
    const pushC = NodeUtil.pushCh;
    const pushFmt = NodeUtil.pushFmt;
    const TestMeta = struct { id: u64, plan_expected: ?usize = null, plan_actual: usize = 0, snap_counter: usize = 0, expect_failure: bool = false, is_only: bool = false };
    const SnapPair = struct { key: []u8, val: []u8 };
    const SpecStreamBuf = struct { col_id: u64, fails: std.ArrayList(u8) = .empty };
    const RepKind = enum(u8) { tap = 0, spec = 1, dot = 2 };
    const AssertOp = enum(u8) { ok, equal, not_equal, strict_equal, not_strict_equal, deep_equal, not_deep_equal, deep_strict_equal, not_deep_strict_equal, partial_deep_strict_equal, throws, does_not_throw, rejects, does_not_reject, match, does_not_match, fail_op, if_error };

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
        for (snap_store.items) |it| inline for (.{ it.key, it.val }) |b| RtHelpers.freeBytes(allocator, b);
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
        for (metas.items) |*m| if (m.id == test_id) return m;
        if (!create) return null;
        metas.append(allocator, .{ .id = test_id }) catch @panic("out of memory");
        return &metas.items[metas.items.len - 1];
    }
    fn resolveTestId(receiver: V) ?u64 {
        if (receiver == .collection and receiver.collection.kind == .object) if (receiver.collection.lookup("\x00tid")) |sl| if (sl.* == .num and sl.num > 0) return @intFromFloat(sl.num);
        return if (TestRuntime.currentNode()) |n| n.id else null;
    }
    fn setPlan(test_id: u64, count_v: V) V {
        if (count_v != .num) return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"count\" argument must be of type number");
        const n = count_v.num;
        if (!std.math.isFinite(n) or @trunc(n) != n) return RtHelpers.throwCodeError("RangeError", "ERR_OUT_OF_RANGE", "The value of \"count\" is out of range. It must be an integer");
        if (n < 0 or n > 4294967295.0) return RtHelpers.throwCodeError("RangeError", "ERR_OUT_OF_RANGE", "The value of \"count\" is out of range. It must be >= 0 && <= 4294967295");
        metaOf(test_id, true).?.plan_expected = @intFromFloat(n);
        return .undef;
    }
    fn planMethod(tc: *const TestCtxObj, args: []const V) V {
        return if (tc.owner) |owner| setPlan(owner.id, Builtins.arg(args, 0)) else .undef;
    }
    fn recordAssertion(test_id: u64) void {
        metaOf(test_id, true).?.plan_actual += 1;
    }
    fn checkPlan(test_id: u64) ?[]u8 {
        const m = metaOf(test_id, false) orelse return null;
        const exp = m.plan_expected orelse return null;
        return if (m.plan_actual == exp) null else (std.fmt.allocPrint(allocator, "plan expected {d} assertions but received {d}", .{ exp, m.plan_actual }) catch @panic("out of memory"));
    }
    fn verifyPlan(test_id: u64) V {
        const msg = checkPlan(test_id) orelse return .undef;
        const err = Collection.make(false, &.{ str("name"), str("Error"), str("message"), String.adopt(msg), str("code"), str("ERR_TEST_FAILURE") });
        err.collection.is_error = true;
        CallStack.attach(err.collection);
        pending = err;
        return .undef;
    }
    fn parseOptFlag(opts: ?*Collection, key: []const u8) bool {
        return if (opts) |o| (if (o.lookup(key)) |sl| sl.truthy() else false) else false;
    }
    fn parseConcurrency(opts: ?*Collection) ?usize {
        const sl = (opts orelse return null).lookup("concurrency") orelse return null;
        if (sl.* == .undef or sl.* == .nil) return null;
        if (sl.* == .boolean) return if (sl.boolean) @max(@as(usize, 2), @min(std.Thread.getCpuCount() catch 4, 4)) else 1;
        if (sl.* != .num) {
            _ = RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"options.concurrency\" property must be one of type boolean or number");
            return null;
        }
        const n = sl.num;
        if (!std.math.isFinite(n) or @trunc(n) != n) {
            _ = RtHelpers.throwCodeError("RangeError", "ERR_OUT_OF_RANGE", "The value of \"options.concurrency\" is out of range. It must be an integer");
            return null;
        }
        if (n < 1.0 or n > 4294967295.0) {
            _ = RtHelpers.throwCodeError("RangeError", "ERR_OUT_OF_RANGE", "The value of \"options.concurrency\" is out of range. It must be >= 1 && <= 4294967295");
            return null;
        }
        return @intFromFloat(n);
    }
    fn parseTimeout(opts: ?*Collection) ?f64 {
        const sl = (opts orelse return null).lookup("timeout") orelse return null;
        if (sl.* == .undef or sl.* == .nil) return null;
        if (sl.* != .num) {
            _ = RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"options.timeout\" property must be of type number");
            return null;
        }
        const n = sl.num;
        if (n == std.math.inf(f64)) return null;
        if (!std.math.isFinite(n) or n < 0.0 or n > 2147483647.0) {
            _ = RtHelpers.throwCodeError("RangeError", "ERR_OUT_OF_RANGE", "The value of \"options.timeout\" is out of range. It must be >= 0 && <= 2147483647");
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
        if (metaOf(node.id, false)) |m| if (m.is_only) return true;
        for (node.children.items) |ch| if (hasOnlyInSubtree(ch)) return true;
        return false;
    }
    fn shouldRunNode(node: *const TestNode) bool {
        if (!has_any_only or hasOnlyInSubtree(node)) return true;
        var cur = node.parent;
        while (cur) |par| : (cur = par.parent) if (metaOf(par.id, false)) |m| if (m.is_only) {
            if (node.parent) |p| for (p.children.items) |sib| if (hasOnlyInSubtree(sib)) return false;
            return true;
        };
        return false;
    }
    fn finalizeNodeChecks(node: *TestNode) bool {
        if (!node.f.body_failed and node.skip_mode == .none) if (checkPlan(node.id)) |msg| {
            defer allocator.free(msg);
            node.markFailed(msg);
        };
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
                    .equal, .not_equal, .strict_equal, .not_strict_equal => NodeAssert.equal(frame.args, op == .strict_equal or op == .not_strict_equal, op == .not_equal or op == .not_strict_equal),
                    .deep_equal, .not_deep_equal, .deep_strict_equal, .not_deep_strict_equal => NodeAssert.deep(frame.args, op == .deep_strict_equal or op == .not_deep_strict_equal, op == .not_deep_equal or op == .not_deep_strict_equal),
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
        const specs = .{ .{ "ok", AssertOp.ok, 2 }, .{ "equal", AssertOp.equal, 3 }, .{ "notEqual", AssertOp.not_equal, 3 }, .{ "strictEqual", AssertOp.strict_equal, 3 }, .{ "notStrictEqual", AssertOp.not_strict_equal, 3 }, .{ "deepEqual", AssertOp.deep_equal, 3 }, .{ "notDeepEqual", AssertOp.not_deep_equal, 3 }, .{ "deepStrictEqual", AssertOp.deep_strict_equal, 3 }, .{ "notDeepStrictEqual", AssertOp.not_deep_strict_equal, 3 }, .{ "partialDeepStrictEqual", AssertOp.partial_deep_strict_equal, 3 }, .{ "throws", AssertOp.throws, 3 }, .{ "doesNotThrow", AssertOp.does_not_throw, 3 }, .{ "rejects", AssertOp.rejects, 3 }, .{ "doesNotReject", AssertOp.does_not_reject, 3 }, .{ "match", AssertOp.match, 3 }, .{ "doesNotMatch", AssertOp.does_not_match, 3 }, .{ "fail", AssertOp.fail_op, 1 }, .{ "ifError", AssertOp.if_error, 1 } };
        var pairs: [(specs.len + 3) * 2]V = undefined;
        const tid: f64 = if (tc.owner) |o| @floatFromInt(o.id) else if (TestRuntime.currentNode()) |n| @floatFromInt(n.id) else 0;
        pairs[0..4].* = .{ str("\x00snap_name"), RtHelpers.makeStr(tc.name), str("\x00tid"), num(tid) };
        inline for (specs, 0..) |sp, i| pairs[4 + i * 2 ..][0..2].* = .{ str(sp[0]), .{ .callable = .{ .code = assertThunk(sp[1]), .arity = sp[2], .named = 0, .env = null } } };
        pairs[4 + specs.len * 2 ..][0..2].* = .{ str("snapshot"), .{ .callable = .{ .code = snapshotThunk, .arity = 2, .named = 0, .env = null } } };
        return Collection.make(false, &pairs);
    }
    fn upsertSnap(key: []const u8, val: []const u8) void {
        for (snap_store.items) |*it| if (eq(u8, it.key, key)) return RtHelpers.replaceStr(&it.val, val);
        snap_store.append(allocator, .{ .key = RtHelpers.dupeBytes(allocator, key), .val = RtHelpers.dupeBytes(allocator, val) }) catch @panic("out of memory");
    }
    fn readTpl(src: []const u8, start: usize, out: *std.ArrayList(u8)) ?usize {
        out.clearRetainingCapacity();
        var i = start;
        while (i < src.len) : (i += 1) {
            if (src[i] == '`') return i + 1;
            if (src[i] == '\\' and i + 1 < src.len) i += 1;
            pushC(out, src[i]);
        }
        return null;
    }
    fn syncSnapFile(path: []const u8, is_write: bool) void {
        var buf: std.ArrayList(u8) = .empty;
        defer buf.deinit(allocator);
        if (is_write) {
            for (snap_store.items) |it| {
                inline for (.{ .{ "exports[`", it.key }, .{ "`] = `", it.val } }) |part| {
                    pushS(&buf, part[0]);
                    for (part[1], 0..) |c, i| {
                        if (c == '\\' or c == '`' or (c == '$' and i + 1 < part[1].len and part[1][i + 1] == '{')) pushC(&buf, '\\');
                        pushC(&buf, c);
                    }
                }
                pushS(&buf, "`;\n\n");
            }
            std.Io.Dir.cwd().writeFile(global_io, .{ .sub_path = path, .data = buf.items }) catch {};
            return;
        }
        if (eq(u8, loaded_snap_path, path)) return;
        for (snap_store.items) |it| inline for (.{ it.key, it.val }) |b| RtHelpers.freeBytes(allocator, b);
        snap_store.clearRetainingCapacity();
        RtHelpers.replaceStr(&loaded_snap_path, path);
        const bytes = std.Io.Dir.cwd().readFileAlloc(global_io, path, allocator, .limited(16 * 1024 * 1024)) catch return;
        defer allocator.free(bytes);
        var vbuf: std.ArrayList(u8) = .empty;
        defer vbuf.deinit(allocator);
        var pos: usize = 0;
        while (std.mem.indexOfPos(u8, bytes, pos, "exports[`")) |hit| {
            const ak = readTpl(bytes, hit + 9, &buf) orelse break;
            pos = readTpl(bytes, (std.mem.indexOfPos(u8, bytes, ak, "`") orelse break) + 1, &vbuf) orelse break;
            upsertSnap(buf.items, vbuf.items);
        }
    }
    fn snapArgErr(msg: []const u8) ?[]u8 {
        _ = RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", msg);
        return null;
    }
    fn serializeValue(val: V, opts: V) ?[]u8 {
        var sers: []const V = default_serializers.items;
        if (opts != .undef and opts != .nil) {
            if (opts != .collection or opts.collection.kind != .object) return snapArgErr("The \"options\" argument must be of type object");
            if (opts.collection.lookup("serializers")) |sl| if (sl.* != .undef) {
                if (sl.* != .collection or sl.collection.kind != .array) return snapArgErr("The \"options.serializers\" property must be an instance of Array");
                for (sl.collection.items) |it| if (it != .callable) return snapArgErr("The \"options.serializers\" elements must be of type function");
                sers = sl.collection.items;
            };
        }
        var cur: V = if (sers.len > 0) val.read() else if (comptime feat.json) JsonBuiltin.stringify(&.{ val.read(), .nil, num(2) }) else .undef;
        defer cur.drop();
        if (sers.len > 0) {
            for (sers) |sfn| {
                cur = sfn.callable.call(&.{cur});
                if (pending != null) return null;
            }
            if (cur != .str) cur.replace(NodeUtil.inspectToString(cur, false));
        } else {
            if (pending != null) Flow.caught().drop();
            if (cur != .str) cur.replace(NodeUtil.inspectToString(val, true));
        }
        return std.mem.concat(allocator, u8, &.{ "\n", cur.str.bytes, "\n" }) catch @panic("out of memory");
    }
    fn snapshotThunk(frame: Frame) V {
        defer Builtins.release(frame.args);
        const idx: usize = if (resolveTestId(frame.receiver)) |tid| blk: {
            const m = metaOf(tid, true).?;
            m.plan_actual += 1;
            m.snap_counter += 1;
            break :blk m.snap_counter;
        } else blk: {
            fallback_snap_count += 1;
            break :blk fallback_snap_count;
        };
        const rname = if (frame.receiver == .collection and frame.receiver.collection.kind == .object) getStr(frame.receiver.collection, "\x00snap_name") else "";
        const tname: []const u8 = if (rname.len > 0) rname else if (TestRuntime.currentNode()) |n| n.name else "<anonymous>";
        const key = std.fmt.allocPrint(allocator, "{s} {d}", .{ tname, idx }) catch @panic("out of memory");
        defer allocator.free(key);
        const ser = serializeValue(Builtins.arg(frame.args, 0), Builtins.arg(frame.args, 1)) orelse return .undef;
        defer RtHelpers.freeBytes(allocator, ser);
        const snap_path: ?[]u8 = if (resolve_snap_path == .callable) blk: {
            const res = resolve_snap_path.callable.call(&.{if (argv.len > 0) RtHelpers.makeStr(argv[0]) else str("")});
            defer res.drop();
            if (pending != null) return .undef;
            break :blk if (res == .str and res.str.bytes.len > 0) RtHelpers.dupeBytes(allocator, res.str.bytes) else null;
        } else null;
        defer if (snap_path) |p| RtHelpers.freeBytes(allocator, p);
        if (snap_path) |p| syncSnapFile(p, false);
        var updating = false;
        for (argv) |a| if (eq(u8, a, "--test-update-snapshots")) {
            updating = true;
        };
        var found: ?[]const u8 = null;
        for (snap_store.items) |it| if (eq(u8, it.key, key)) {
            found = it.val;
        };
        if (updating or (snap_path == null and found == null)) {
            upsertSnap(key, ser);
            if (snap_path) |p| syncSnapFile(p, true);
            return .undef;
        }
        if (found != null and eq(u8, found.?, ser)) return .undef;
        const act_v = RtHelpers.makeStr(ser);
        const exp_v: V = if (found) |e| RtHelpers.makeStr(e) else .undef;
        defer act_v.drop();
        defer exp_v.drop();
        return NodeAssert.throwAssertion(act_v, exp_v, "strictEqual", .undef, if (found == null) "Snapshot does not exist" else "Expected snapshot values to be strictly equal");
    }
    fn setDefaultSnapshotSerializers(args: []const V) V {
        defer Builtins.release(args);
        const arr_v = Builtins.arg(args, 0);
        if (arr_v != .collection or arr_v.collection.kind != .array) return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"serializers\" argument must be an instance of Array");
        for (arr_v.collection.items) |it| if (it != .callable) return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"serializers\" elements must be of type function");
        RtHelpers.dropList(&default_serializers);
        for (arr_v.collection.items) |it| default_serializers.append(allocator, it.read()) catch @panic("out of memory");
        return .undef;
    }
    fn setResolveSnapshotPath(args: []const V) V {
        defer Builtins.release(args);
        const fn_v = Builtins.arg(args, 0);
        if (fn_v != .callable) return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"fn\" argument must be of type function");
        resolve_snap_path.replace(fn_v.read());
        RtHelpers.adoptStr(&loaded_snap_path, &.{});
        return .undef;
    }
    // node:test/reporters (tap, spec, dot).
    fn pushSlotStr(slot: *V, s: V) void {
        if (slot.* == .undef) slot.* = Collection.make(true, &.{});
        slot.collection.pushItem(s);
    }
    fn shiftSlotStr(slot: *V) ?V {
        if (slot.* != .collection or slot.collection.items.len == 0) return null;
        const arr = slot.collection;
        const first = arr.items[0];
        std.mem.copyForwards(V, arr.items[0 .. arr.items.len - 1], arr.items[1..]);
        arr.resizeItems(arr.items.len - 1);
        return first;
    }
    fn getStr(obj: *Collection, key: []const u8) []const u8 {
        return if (obj.lookup(key)) |sl| (if (sl.* == .str) sl.str.bytes else "") else "";
    }
    fn getUsize(obj: *Collection, key: []const u8, fallback: usize) usize {
        return if (obj.lookup(key)) |sl| (if (sl.* == .num and std.math.isFinite(sl.num) and sl.num >= 0) @intFromFloat(@trunc(sl.num)) else fallback) else fallback;
    }
    fn getDirective(data: *Collection, key: []const u8) ?[]const u8 {
        const sl = data.lookup(key) orelse return null;
        return if (sl.* == .str) sl.str.bytes else if (sl.truthy()) "" else null;
    }
    fn getDetailsField(data: *Collection, key: []const u8) ?*V {
        const det = data.lookup("details") orelse return null;
        return if (det.* == .collection and det.collection.kind == .object) det.collection.lookup(key) else null;
    }
    fn getDurationMs(data: *Collection) ?f64 {
        const dm = getDetailsField(data, "duration_ms") orelse return null;
        return if (dm.* == .num and std.math.isFinite(dm.num)) dm.num else null;
    }
    fn formatErrSummary(data: *Collection) ?[]u8 {
        const ev = getDetailsField(data, "error") orelse return null;
        if (ev.* == .undef or ev.* == .nil) return null;
        if (ev.* == .str) return RtHelpers.dupeBytes(allocator, ev.str.bytes);
        if (ev.* == .collection and ev.collection.kind == .object) {
            const msg = getStr(ev.collection, "message");
            if (msg.len > 0) return if (getStr(ev.collection, "name").len > 0) std.fmt.allocPrint(allocator, "{s}: {s}", .{ getStr(ev.collection, "name"), msg }) catch @panic("out of memory") else RtHelpers.dupeBytes(allocator, msg);
        }
        const ins = NodeUtil.inspectToString(ev.*, false);
        defer ins.drop();
        return RtHelpers.dupeBytes(allocator, ins.str.bytes);
    }
    fn pushTapLine(out: *std.ArrayList(u8), nesting: usize, a: []const u8, b: []const u8, c: []const u8) void {
        for (0..@min(nesting, 32) * 4) |_| pushC(out, ' ');
        for ([_][]const u8{ a, b, c }) |p| pushS(out, p);
    }
    fn appendSkipTodo(out: *std.ArrayList(u8), data: *Collection, is_spec: bool) void {
        if (getDirective(data, "skip")) |s| {
            pushS(out, if (is_spec) " # " else " # SKIP");
            if (is_spec) pushS(out, if (s.len > 0) s else "SKIP") else if (s.len > 0) for ([_][]const u8{ " ", s }) |p| pushS(out, p);
        } else if (getDirective(data, "todo")) |t| {
            pushS(out, " # TODO");
            if (t.len > 0) for ([_][]const u8{ " ", t }) |p| pushS(out, p);
        }
    }
    fn formatTapEvent(ev_type: []const u8, data: *Collection, out_slot: *V) void {
        const nesting = getUsize(data, "nesting", 0);
        var buf: std.ArrayList(u8) = .empty;
        defer buf.deinit(allocator);
        if (eq(u8, ev_type, "test:plan")) {
            pushTapLine(&buf, nesting, "1..", "", "");
            pushFmt(&buf, "{d}\n", .{getUsize(data, "count", 0)});
            return pushSlotStr(out_slot, ownBuf(&buf));
        }
        if (eq(u8, ev_type, "test:start") or eq(u8, ev_type, "test:diagnostic")) {
            const st = eq(u8, ev_type, "test:start");
            pushTapLine(&buf, nesting, if (st) "# Subtest: " else "# ", getStr(data, if (st) "name" else "message"), "\n");
            return pushSlotStr(out_slot, ownBuf(&buf));
        }
        const passed = eq(u8, ev_type, "test:pass");
        if (!passed and !eq(u8, ev_type, "test:fail")) return;
        pushTapLine(&buf, nesting, if (passed) "ok " else "not ok ", "", "");
        pushFmt(&buf, "{d} - ", .{getUsize(data, "testNumber", 1)});
        pushS(&buf, getStr(data, "name"));
        if (passed) appendSkipTodo(&buf, data, false);
        pushC(&buf, '\n');
        pushSlotStr(out_slot, ownBuf(&buf));
        if (data.lookup("details")) |det| if (det.* == .collection and det.collection.kind == .object) {
            pushTapLine(&buf, nesting, "  ---\n", "", "");
            if (getDurationMs(data)) |dm| {
                var nb: [64]u8 = undefined;
                pushTapLine(&buf, nesting, "  duration_ms: ", num(dm).text(&nb), "\n");
            }
            if (formatErrSummary(data)) |emsg| {
                defer RtHelpers.freeBytes(allocator, emsg);
                pushTapLine(&buf, nesting, "  error: '", emsg, "'\n");
            }
            pushTapLine(&buf, nesting, "  ...\n", "", "");
            pushSlotStr(out_slot, ownBuf(&buf));
        };
    }
    fn appendFailItem(buf: *std.ArrayList(u8), data: *Collection) void {
        var nb: [64]u8 = undefined;
        for ([_][]const u8{ "\xe2\x9c\x96 ", getStr(data, "name") }) |p| pushS(buf, p);
        if (getDurationMs(data)) |dm| pushFmt(buf, " ({s}ms)", .{num(dm).text(&nb)});
        pushC(buf, '\n');
        if (formatErrSummary(data)) |emsg| {
            defer RtHelpers.freeBytes(allocator, emsg);
            for ([_][]const u8{ "  ", emsg, "\n" }) |p| pushS(buf, p);
        }
    }
    fn formatSpecLine(ev_type: []const u8, data: *Collection) ?[]u8 {
        var buf: std.ArrayList(u8) = .empty;
        defer buf.deinit(allocator);
        var nb: [64]u8 = undefined;
        for (0..@min(getUsize(data, "nesting", 0), 32) * 2) |_| pushC(&buf, ' ');
        if (eq(u8, ev_type, "test:diagnostic")) {
            for ([_][]const u8{ "\xe2\x84\xb9 ", getStr(data, "message"), "\n" }) |p| pushS(&buf, p);
            return buf.toOwnedSlice(allocator) catch @panic("out of memory");
        }
        const passed = eq(u8, ev_type, "test:pass");
        if (!passed and !eq(u8, ev_type, "test:fail")) return null;
        for ([_][]const u8{ if (!passed) "\xe2\x9c\x96 " else if (getDirective(data, "skip") != null) "\xef\xb9\xa3 " else "\xe2\x9c\x94 ", getStr(data, "name") }) |p| pushS(&buf, p);
        if (getDurationMs(data)) |dm| pushFmt(&buf, " ({s}ms)", .{num(dm).text(&nb)});
        if (passed) appendSkipTodo(&buf, data, true);
        pushC(&buf, '\n');
        return buf.toOwnedSlice(allocator) catch @panic("out of memory");
    }
    fn formatReporterEvent(kind: RepKind, ev: V, out_slot: *V, fail_slot: *V) void {
        if (ev != .collection or ev.collection.kind != .object) return;
        const dsl = ev.collection.lookup("data") orelse return;
        if (dsl.* != .collection or dsl.collection.kind != .object) return;
        const ev_type = getStr(ev.collection, "type");
        if (kind == .tap) return formatTapEvent(ev_type, dsl.collection, out_slot);
        if (kind == .spec) {
            if (formatSpecLine(ev_type, dsl.collection)) |line| pushSlotStr(out_slot, String.adopt(line));
        } else if (eq(u8, ev_type, "test:pass")) pushSlotStr(out_slot, str(".")) else if (eq(u8, ev_type, "test:fail")) pushSlotStr(out_slot, str("X"));
        if (eq(u8, ev_type, "test:fail")) {
            var fbuf: std.ArrayList(u8) = .empty;
            defer fbuf.deinit(allocator);
            appendFailItem(&fbuf, dsl.collection);
            pushSlotStr(fail_slot, ownBuf(&fbuf));
        }
    }
    fn enqueueReporterEof(kind: RepKind, out_slot: *V, fail_slot: *V) void {
        if (kind == .dot) pushSlotStr(out_slot, str("\n"));
        if (fail_slot.* != .collection or fail_slot.collection.items.len == 0) return;
        pushSlotStr(out_slot, str(if (kind == .dot) "\nFailed tests:\n\n" else "\n\xe2\x9c\x96 failing tests:\n\n"));
        while (shiftSlotStr(fail_slot)) |item| pushSlotStr(out_slot, item);
    }
    fn reporterInit(af_col: *Collection, frame: Frame) void {
        const af = af_col.data.async_frame.?;
        af.slots[0] = frame.env[0];
        af.slots[1] = Builtins.arg(frame.args, 0);
        if (frame.args.len > 1) Builtins.release(frame.args[1..]);
    }
    fn reporterStep(af_col: *Collection) void {
        const af = af_col.data.async_frame.?;
        const kind: RepKind = @enumFromInt(@as(u8, @intFromFloat(af.slots[0].num)));
        while (true) switch (af.pc) {
            0 => {
                if (kind == .tap) pushSlotStr(&af.slots[2], str("TAP version 13\n"));
                const src = af.slots[1];
                af.slots[1] = .undef;
                if (src == .undef or src == .nil) {
                    af.slots[4] = boolean(true);
                    enqueueReporterEof(kind, &af.slots[2], &af.slots[3]);
                } else {
                    const is_obj = src == .collection and src.collection.kind == .object;
                    const has_sym = if (comptime feat.symbol) (is_obj and (src.collection.lookupSymbol(SymbolRuntime.ASYNC_ITERATOR_ID) != null or src.collection.lookupSymbol(SymbolRuntime.ITERATOR_ID) != null)) else false;
                    const it = if (!has_sym and is_obj and (if (src.collection.lookup("next")) |ns| ns.* == .callable else false)) src else AsyncIterOps.init(src);
                    if (pending != null) {
                        it.drop();
                        return af.finishReject(Flow.caught());
                    }
                    af.slots[1] = it;
                }
                af.pc = 1;
            },
            1 => {
                if (af.takeResumeThrow()) |err_v| return af.finishReject(err_v);
                if (af.takeResumeReturn()) |ret_v| return af.finishResolve(ret_v);
                af.takeResumeVal().drop();
                if (shiftSlotStr(&af.slots[2])) |chunk| return GeneratorOps.onYield(af_col, chunk, 1);
                if (af.slots[4] == .boolean) return af.finishResolve(.undef);
                af.pc = 2;
                return PromiseBuiltin.awaitValue(af_col, AsyncIterOps.callMethod(af.slots[1], 0, .undef));
            },
            2 => {
                if (af.takeResumeThrow()) |err_v| return af.finishReject(err_v);
                const step_res = af.takeResumeVal();
                defer step_res.drop();
                if (if (step_res == .collection and step_res.collection.kind == .object) (if (step_res.collection.lookup("done")) |d| d.truthy() else false) else true) {
                    af.slots[1].replace(.undef);
                    af.slots[4] = boolean(true);
                    enqueueReporterEof(kind, &af.slots[2], &af.slots[3]);
                } else formatReporterEvent(kind, if (step_res.collection.lookup("value")) |v| v.* else .undef, &af.slots[2], &af.slots[3]);
                af.pc = 1;
            },
            else => return af.finishResolve(.undef),
        };
    }
    fn startReporter(kind: RepKind, args: []const V) V {
        if (!use_arc) fail("node:test/reporters requires ARC");
        return GeneratorOps.startAsync(5, reporterInit, reporterStep, .{ .args = args, .env = &.{num(@floatFromInt(@intFromEnum(kind)))} });
    }
    fn specStreamHook(comptime is_flush: bool) *const fn (Frame) V {
        return struct {
            fn call(frame: Frame) V {
                defer Builtins.release(frame.args);
                var out_v: ?V = null;
                if (comptime !is_flush) {
                    const chunk = Builtins.arg(frame.args, 0);
                    if (chunk == .collection and chunk.collection.kind == .object) if (chunk.collection.lookup("data")) |dsl| if (dsl.* == .collection and dsl.collection.kind == .object) {
                        const ev_type = getStr(chunk.collection, "type");
                        if (formatSpecLine(ev_type, dsl.collection)) |line| out_v = String.adopt(line);
                        if (eq(u8, ev_type, "test:fail") and frame.receiver == .collection) {
                            const cid = frame.receiver.collection.id;
                            const sb: *SpecStreamBuf = for (spec_streams.items) |*s| {
                                if (s.col_id == cid) break s;
                            } else blk: {
                                spec_streams.append(allocator, .{ .col_id = cid }) catch @panic("out of memory");
                                const n = &spec_streams.items[spec_streams.items.len - 1];
                                pushS(&n.fails, "\n\xe2\x9c\x96 failing tests:\n\n");
                                break :blk n;
                            };
                            appendFailItem(&sb.fails, dsl.collection);
                        }
                    };
                } else if (frame.receiver == .collection) for (spec_streams.items, 0..) |*sb, idx| if (sb.col_id == frame.receiver.collection.id) {
                    var rem = spec_streams.swapRemove(idx);
                    out_v = ownBuf(&rem.fails);
                    break;
                };
                const cb = Builtins.arg(frame.args, if (comptime is_flush) 0 else 2);
                if (cb == .callable) (if (out_v) |ov| cb.callable.call(&.{ V.nil, ov }) else cb.callable.call(&.{})).drop() else if (out_v) |ov| ov.drop();
                return .undef;
            }
        }.call;
    }
    fn tapReporter(args: []const V) V {
        return startReporter(.tap, args);
    }
    fn dotReporter(args: []const V) V {
        return startReporter(.dot, args);
    }
    fn specReporter(args: []const V) V {
        if (!use_arc) fail("node:test/reporters requires ARC");
        const a0 = Builtins.arg(args, 0);
        if (a0 != .undef and a0 != .nil and a0 != .str and (AsyncIterOps.isDirectAsyncIterable(a0) or Iterator.canIterate(a0) or (a0 == .collection and a0.collection.kind == .object and (if (a0.collection.lookup("next")) |ns| ns.* == .callable else false)))) return startReporter(.spec, args);
        if (comptime feat.streams) {
            defer Builtins.release(args);
            const s = allocator.create(NodeStreamObj) catch @panic("out of memory");
            s.* = .{ .role = .transform, .writable_object_mode = true, .readable_object_mode = false, .transform_hook = .{ .callable = .{ .code = specStreamHook(false), .arity = 3, .named = 0, .env = null } }, .flush_hook = .{ .callable = .{ .code = specStreamHook(true), .arity = 1, .named = 0, .env = null } } };
            StreamRuntime.all_streams.append(allocator, s) catch @panic("out of memory");
            return Collection.makeNodeStream(s);
        }
        return startReporter(.spec, args);
    }
};
