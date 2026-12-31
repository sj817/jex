// Stage 11 node:util additions: isArray, inherits, convertProcessSignalToExitCode, diff, markPromiseAsHandled, debounce, throttle.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const feat = _zls.feat;
const Builtins = _zls.Builtins;
const Callable = _zls.Callable;
const CallableProps = _zls.CallableProps;
const Collection = _zls.Collection;
const EventLoop = _zls.EventLoop;
const Flow = _zls.Flow;
const Frame = _zls.Frame;
const Microtasks = _zls.Microtasks;
const Pack = _zls.Pack;
const PromiseBuiltin = _zls.PromiseBuiltin;
const RtHelpers = _zls.RtHelpers;
const V = _zls.V;
const boolean = _zls.boolean;
const fail = _zls.fail;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var pending: ?V = null;
// @jex-zls:end
pub const NodeUtil39 = struct {
    const eq = std.mem.eql;

    const SigExitRow = struct { name: []const u8, code: f64 };

    const sig_exit_table = [_]SigExitRow{
        .{ .name = "SIGHUP", .code = 129 },   .{ .name = "SIGINT", .code = 130 },
        .{ .name = "SIGQUIT", .code = 131 },  .{ .name = "SIGILL", .code = 132 },
        .{ .name = "SIGTRAP", .code = 133 },  .{ .name = "SIGABRT", .code = 134 },
        .{ .name = "SIGIOT", .code = 134 },   .{ .name = "SIGBUS", .code = 135 },
        .{ .name = "SIGFPE", .code = 136 },   .{ .name = "SIGKILL", .code = 137 },
        .{ .name = "SIGUSR1", .code = 138 },  .{ .name = "SIGSEGV", .code = 139 },
        .{ .name = "SIGUSR2", .code = 140 },  .{ .name = "SIGPIPE", .code = 141 },
        .{ .name = "SIGALRM", .code = 142 },  .{ .name = "SIGTERM", .code = 143 },
        .{ .name = "SIGCHLD", .code = 145 },  .{ .name = "SIGCONT", .code = 146 },
        .{ .name = "SIGSTOP", .code = 147 },  .{ .name = "SIGTSTP", .code = 148 },
        .{ .name = "SIGBREAK", .code = 149 }, .{ .name = "SIGWINCH", .code = 156 },
    };

    fn isArray(args: []const V) V {
        defer Builtins.release(args);
        const v = Builtins.arg(args, 0);
        return boolean(v.isCol() and v.asCol().kind == .array);
    }

    fn inherits(args: []const V) V {
        defer Builtins.release(args);
        const ctor = Builtins.arg(args, 0);
        const super_ctor = Builtins.arg(args, 1);

        const ctor_ok = ctor.isCall() or (ctor.isCol() and ctor.asCol().kind == .object);
        if (!ctor_ok) {
            return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"ctor\" argument must be of type function");
        }
        const super_ok = super_ctor.isCall() or (super_ctor.isCol() and super_ctor.asCol().kind == .object);

        if (!super_ok) {
            return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"superCtor\" argument must be of type function");
        }
        if (use_arc and ctor.isCall()) {
            const cp = CallableProps.ensureProps(ctor.asCall());
            var forms_cycle = false;

            if (super_ctor.storage()) |node| {
                Collection.epoch += 1;
                forms_cycle = node.reaches(cp) or (if (ctor.asCall().env) |ev| node.reaches(ev) else false);
            }

            if (!forms_cycle) {
                Collection.define(V.makeCol(cp), str("super_"), super_ctor.read());
            }
            const c_proto = CallableProps.ensurePrototype(ctor.asCall());
            defer c_proto.drop();
            const s_proto = if (super_ctor.isCall()) CallableProps.getProp(super_ctor, str("prototype")) else Collection.getBorrowed(super_ctor, str("prototype"));
            defer s_proto.drop();
            if (c_proto.isCol() and c_proto.asCol().kind == .object and (s_proto.isCol() or s_proto.isCall())) {
                var proto_cycle = false;
                if (s_proto.storage()) |sn| {
                    Collection.epoch += 1;
                    proto_cycle = sn.reaches(c_proto.asCol());
                }
                if (!proto_cycle) Collection.define(c_proto, str("\x00proto"), s_proto.read());
            }
        }

        if (use_arc and ctor.isCol() and ctor.asCol().kind == .object) {
            var forms_cycle = false;
            if (super_ctor.storage()) |node| {
                Collection.epoch += 1;
                forms_cycle = node.reaches(ctor.asCol());
            }

            if (!forms_cycle) Collection.define(ctor, str("super_"), super_ctor.read());
        }
        return .undef;
    }

    fn convertProcessSignalToExitCode(args: []const V) V {
        defer Builtins.release(args);
        const sig_v = Builtins.arg(args, 0);
        if (sig_v.isStr()) {
            for (sig_exit_table) |row| {
                if (eq(u8, sig_v.asStr().bytes, row.name)) return num(row.code);
            }

            return RtHelpers.throwCodeError("TypeError", "ERR_UNKNOWN_SIGNAL", "Unknown signal");
        }
        if (sig_v.isNum()) {
            if (std.math.isFinite(sig_v.asNum()) and @trunc(sig_v.asNum()) == sig_v.asNum() and sig_v.asNum() >= 1.0 and sig_v.asNum() <= 64.0) {
                return num(128.0 + sig_v.asNum());
            }

            return RtHelpers.throwCodeError("TypeError", "ERR_UNKNOWN_SIGNAL", "Unknown signal");
        }
        return RtHelpers.throwCodeError("TypeError", "ERR_UNKNOWN_SIGNAL", "Unknown signal");
    }

    fn splitUtf8Chars(s: []const u8, out: *std.ArrayList(V)) void {
        var i: usize = 0;
        while (i < s.len) {
            const n = std.unicode.utf8ByteSequenceLength(s[i]) catch 1;

            const end = @min(i + n, s.len);
            out.append(allocator, RtHelpers.makeStr(s[i..end])) catch @panic("out of memory");
            i = end;
        }
    }

    fn extractDiffSeq(v: V, owned_tmp: *std.ArrayList(V), comptime arg_name: []const u8) ?[]const V {
        if (v.isCol() and v.asCol().kind == .array) return v.asCol().items;
        if (v.isStr()) {
            splitUtf8Chars(v.asStr().bytes, owned_tmp);
            return owned_tmp.items;
        }
        _ = RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"" ++ arg_name ++ "\" argument must be of type string or an instance of Array");
        return null;
    }

    fn emitDiffPair(out: *Pack, op: f64, val: V) void {
        out.add(Collection.make(true, &.{ num(op), val.read() }));
    }

    fn emitLcsDiff(sa: []const V, sb: []const V, out: *Pack) void {
        const m = sa.len;
        const n = sb.len;
        if (m == 0) {
            for (sb) |v| emitDiffPair(out, -1.0, v);
            return;
        }
        if (n == 0) {
            for (sa) |v| emitDiffPair(out, 1.0, v);
            return;
        }
        const cols = n + 1;
        const cells = (m + 1) * cols;
        if (cells > 4_000_000) {
            for (sa) |v| emitDiffPair(out, 1.0, v);
            for (sb) |v| emitDiffPair(out, -1.0, v);
            return;
        }
        const dp = allocator.alloc(u32, cells) catch @panic("out of memory");
        defer allocator.free(dp);
        @memset(dp, 0);
        var i: usize = m;
        while (i > 0) {
            i -= 1;
            var j: usize = n;
            while (j > 0) {
                j -= 1;
                if (V.same(sa[i], sb[j])) {
                    dp[i * cols + j] = dp[(i + 1) * cols + (j + 1)] + 1;
                } else {
                    const down = dp[(i + 1) * cols + j];
                    const right = dp[i * cols + (j + 1)];
                    dp[i * cols + j] = @max(down, right);
                }
            }
        }
        var ai: usize = 0;
        var bi: usize = 0;
        while (ai < m and bi < n) {
            if (V.same(sa[ai], sb[bi])) {
                emitDiffPair(out, 0.0, sa[ai]);
                ai += 1;
                bi += 1;
            } else if (dp[(ai + 1) * cols + bi] >= dp[ai * cols + (bi + 1)]) {
                emitDiffPair(out, 1.0, sa[ai]);
                ai += 1;
            } else {
                emitDiffPair(out, -1.0, sb[bi]);
                bi += 1;
            }
        }
        while (ai < m) : (ai += 1) emitDiffPair(out, 1.0, sa[ai]);
        while (bi < n) : (bi += 1) emitDiffPair(out, -1.0, sb[bi]);
    }

    fn diff(args: []const V) V {
        defer Builtins.release(args);
        var tmp_a: std.ArrayList(V) = .empty;
        defer RtHelpers.dropList(&tmp_a);
        var tmp_b: std.ArrayList(V) = .empty;
        defer RtHelpers.dropList(&tmp_b);
        const a = extractDiffSeq(Builtins.arg(args, 0), &tmp_a, "actual") orelse return .undef;
        const b = extractDiffSeq(Builtins.arg(args, 1), &tmp_b, "expected") orelse return .undef;
        var out: Pack = .{};
        defer out.free();
        var start: usize = 0;
        while (start < a.len and start < b.len and V.same(a[start], b[start])) : (start += 1) {
            emitDiffPair(&out, 0.0, a[start]);
        }
        var a_end = a.len;
        var b_end = b.len;
        while (a_end > start and b_end > start and V.same(a[a_end - 1], b[b_end - 1])) {
            a_end -= 1;
            b_end -= 1;
        }
        emitLcsDiff(a[start..a_end], b[start..b_end], &out);
        for (a[a_end..]) |v| emitDiffPair(&out, 0.0, v);
        return Collection.make(true, out.values.items);
    }

    fn markPromiseAsHandled(args: []const V) V {
        defer Builtins.release(args);
        if (comptime !feat.async_rt) {
            return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"promise\" argument must be an instance of Promise");
        } else {
            const p = Builtins.arg(args, 0);
            if (!p.isCol() or p.asCol().kind != .promise) {
                return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"promise\" argument must be an instance of Promise");
            }
            Microtasks.markHandled(p.asCol());
            return .undef;
        }
    }

    fn appendArr(arr: *Collection, item: V) void {
        arr.pushItem(item);
    }

    fn makeArgsArray(args: []const V) V {
        const copy = allocator.alloc(V, args.len) catch @panic("out of memory");
        defer allocator.free(copy);
        for (args, 0..) |v, i| copy[i] = v.read();
        return Collection.make(true, copy);
    }

    fn callFnWithBorrowedArgs(fn_v: V, borrowed: []const V) V {
        const owned = allocator.alloc(V, borrowed.len) catch @panic("out of memory");
        defer allocator.free(owned);
        for (borrowed, 0..) |v, i| owned[i] = v.read();
        return fn_v.asCall().call(owned);
    }

    fn settlePromiseWithCall(fn_v: V, borrowed_args: []const V, p_col: *Collection) void {
        if (comptime !feat.async_rt) unreachable else {
            const res = callFnWithBorrowedArgs(fn_v, borrowed_args);
            if (pending != null) {
                res.drop();
                PromiseBuiltin.rejectPromise(p_col, Flow.caught());
            } else {
                PromiseBuiltin.resolvePromise(p_col, res);
            }
        }
    }

    fn debounceTimerFn(frame: Frame) V {
        if (comptime !feat.async_rt) unreachable else {
            defer Builtins.release(frame.args);
            const st = frame.env[0].asCol();
            st.items[3] = num(0);
            const waiters = st.items[4];
            st.items[4] = Collection.make(true, &.{});
            defer waiters.drop();
            const saved_args = st.items[5];
            st.items[5] = .undef;
            defer saved_args.drop();
            const has_trailing = st.items[6].asBool();
            st.items[6] = boolean(false);
            if (!has_trailing) return .undef;
            const call_slice: []const V = if (saved_args.isCol()) saved_args.asCol().items else &.{};
            const res = callFnWithBorrowedArgs(st.items[0], call_slice);
            if (pending != null) {
                res.drop();
                const err_v = Flow.caught();
                defer err_v.drop();
                for (waiters.asCol().items) |p_v| {
                    PromiseBuiltin.rejectPromise(p_v.asCol(), err_v.read());
                }
                return .undef;
            }
            defer res.drop();
            for (waiters.asCol().items) |p_v| {
                PromiseBuiltin.resolvePromise(p_v.asCol(), res.read());
            }
            return .undef;
        }
    }

    fn debounceCallFn(frame: Frame) V {
        if (comptime !feat.async_rt) unreachable else {
            defer Builtins.release(frame.args);
            const st = frame.env[0].asCol();
            const leading = st.items[2].asBool();
            const active_tid = st.items[3].asNum();
            const p = Collection.makePromise();
            if (leading and active_tid == 0.0) {
                st.items[6] = boolean(false);
                const cb = Callable.make(debounceTimerFn, 0, 0, &.{st.read()});
                st.items[3] = EventLoop.scheduleTimer(&.{ cb, st.items[1].read() }, false);
                settlePromiseWithCall(st.items[0], frame.args, p.asCol());
                return p;
            }
            if (active_tid != 0.0) _ = EventLoop.clearTimer(&.{num(active_tid)});
            st.items[5].replace(makeArgsArray(frame.args));
            st.items[6] = boolean(true);
            appendArr(st.items[4].asCol(), p.read());
            const cb = Callable.make(debounceTimerFn, 0, 0, &.{st.read()});
            st.items[3] = EventLoop.scheduleTimer(&.{ cb, st.items[1].read() }, false);
            return p;
        }
    }

    fn debounce(args: []const V) V {
        if (comptime !feat.async_rt) {
            Builtins.release(args);
            fail("util.debounce requires async runtime");
        } else {
            if (!use_arc) fail("util.debounce requires ARC");
            defer Builtins.release(args);
            const fn_v = Builtins.arg(args, 0);
            if (!fn_v.isCall()) {
                return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"fn\" argument must be of type function");
            }
            const delay_v = Builtins.arg(args, 1);
            if (!delay_v.isNum()) {
                return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"delay\" argument must be of type number");
            }
            if (!std.math.isFinite(delay_v.asNum()) or delay_v.asNum() < 0.0) {
                return RtHelpers.throwCodeError("RangeError", "ERR_OUT_OF_RANGE", "The value of \"delay\" is out of range");
            }
            var leading = false;
            const opts_v = Builtins.arg(args, 2);
            if (!opts_v.isUndef() and !opts_v.isNil()) {
                if (!opts_v.isCol() or opts_v.asCol().kind != .object) {
                    return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"options\" argument must be of type object");
                }
                if (opts_v.asCol().lookup("leading")) |slot| if (!slot.*.isUndef()) {
                    if (!slot.*.isBool()) {
                        return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"options.leading\" property must be of type boolean");
                    }
                    leading = slot.asBool();
                };
            }
            const st = Collection.make(true, &.{
                fn_v.read(),
                num(delay_v.asNum()),
                boolean(leading),
                num(0),
                Collection.make(true, &.{}),
                .undef,
                boolean(false),
            });
            return Callable.make(debounceCallFn, fn_v.asCall().arity, 0, &.{st});
        }
    }

    fn nowLoopMs() f64 {
        if (comptime !feat.async_rt) unreachable else {
            const diff_ns = EventLoop.monotonicNs() - EventLoop.start_ns;
            return @as(f64, @floatFromInt(if (diff_ns > 0) diff_ns else 0)) / 1_000_000.0;
        }
    }

    fn throttleTickFn(frame: Frame) V {
        if (comptime !feat.async_rt) unreachable else {
            defer Builtins.release(frame.args);
            const st = frame.env[0].asCol();
            st.items[4] = num(0);
            st.items[6] = num(nowLoopMs());
            st.items[3] = num(0);
            const limit: usize = @intFromFloat(st.items[1].asNum());
            const q = st.items[5].asCol();
            const take = @min(limit, q.items.len);
            if (take == 0) return .undef;
            const batch = allocator.alloc(V, take) catch @panic("out of memory");
            defer allocator.free(batch);
            @memcpy(batch, q.items[0..take]);
            const rem = q.items.len - take;
            if (rem > 0) std.mem.copyForwards(V, q.items[0..rem], q.items[take..]);
            q.resizeItems(rem);
            st.items[3] = num(@floatFromInt(take));
            for (batch) |entry_v| {
                defer entry_v.drop();
                const p_col = entry_v.asCol().items[0].asCol();
                const call_args = entry_v.asCol().items[1].asCol().items;
                settlePromiseWithCall(st.items[0], call_args, p_col);
            }
            if (st.items[5].asCol().items.len > 0 and st.items[4].asNum() == 0.0) {
                const cb = Callable.make(throttleTickFn, 0, 0, &.{st.read()});
                st.items[4] = EventLoop.scheduleTimer(&.{ cb, st.items[2].read() }, false);
            }
            return .undef;
        }
    }

    fn throttleCallFn(frame: Frame) V {
        if (comptime !feat.async_rt) unreachable else {
            defer Builtins.release(frame.args);
            const st = frame.env[0].asCol();
            const p = Collection.makePromise();
            const cur_ms = nowLoopMs();
            const interval_ms = st.items[2].asNum();
            if (st.items[4].asNum() == 0.0) {
                if (st.items[6].asNum() < 0.0 or (cur_ms - st.items[6].asNum()) >= interval_ms) {
                    st.items[3] = num(0);
                    st.items[6] = num(cur_ms);
                }
            }
            if (st.items[3].asNum() < st.items[1].asNum() and st.items[5].asCol().items.len == 0) {
                st.items[3] = num(st.items[3].asNum() + 1.0);
                settlePromiseWithCall(st.items[0], frame.args, p.asCol());
                return p;
            }
            const call_ent = Collection.make(true, &.{ p.read(), makeArgsArray(frame.args) });
            appendArr(st.items[5].asCol(), call_ent);
            if (st.items[4].asNum() == 0.0) {
                const elapsed = cur_ms - st.items[6].asNum();
                const rem = interval_ms - elapsed;
                const wait_ms: f64 = if (rem > 1.0) rem else 1.0;
                const cb = Callable.make(throttleTickFn, 0, 0, &.{st.read()});
                st.items[4] = EventLoop.scheduleTimer(&.{ cb, num(wait_ms) }, false);
            }
            return p;
        }
    }

    fn throttle(args: []const V) V {
        if (comptime !feat.async_rt) {
            Builtins.release(args);
            fail("util.throttle requires async runtime");
        } else {
            if (!use_arc) fail("util.throttle requires ARC");
            defer Builtins.release(args);
            const fn_v = Builtins.arg(args, 0);
            if (!fn_v.isCall()) {
                return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"fn\" argument must be of type function");
            }
            const limit_v = Builtins.arg(args, 1);
            if (!limit_v.isNum()) {
                return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"limit\" argument must be of type number");
            }
            if (!std.math.isFinite(limit_v.asNum()) or @trunc(limit_v.asNum()) != limit_v.asNum() or limit_v.asNum() < 1.0 or limit_v.asNum() > 9_007_199_254_740_991.0) {
                return RtHelpers.throwCodeError("RangeError", "ERR_OUT_OF_RANGE", "The value of \"limit\" is out of range");
            }
            const interval_v = Builtins.arg(args, 2);
            if (!interval_v.isNum()) {
                return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"interval\" argument must be of type number");
            }
            if (!std.math.isFinite(interval_v.asNum()) or interval_v.asNum() < 0.0) {
                return RtHelpers.throwCodeError("RangeError", "ERR_OUT_OF_RANGE", "The value of \"interval\" is out of range");
            }
            const opts_v = Builtins.arg(args, 3);
            if (!opts_v.isUndef() and !opts_v.isNil() and (!opts_v.isCol() or opts_v.asCol().kind != .object)) {
                return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"options\" argument must be of type object");
            }
            const st = Collection.make(true, &.{
                fn_v.read(),
                num(limit_v.asNum()),
                num(interval_v.asNum()),
                num(0),
                num(0),
                Collection.make(true, &.{}),
                num(-1.0),
            });
            return Callable.make(throttleCallFn, fn_v.asCall().arity, 0, &.{st});
        }
    }
};
