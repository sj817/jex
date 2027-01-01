// Stage 11 node:util additions: isArray, inherits, signal exit code, diff, debounce, throttle.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const feat = _zls.feat;
const Builtins = _zls.Builtins;
const CallableProps = _zls.CallableProps;
const Collection = _zls.Collection;
const Microtasks = _zls.Microtasks;
const NodeUtil39Rate = _zls.NodeUtil39Rate;
const Pack = _zls.Pack;
const RtHelpers = _zls.RtHelpers;
const V = _zls.V;
const boolean = _zls.boolean;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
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
            return RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"ctor\" argument must be of type function",
            );
        }
        const super_ok = super_ctor.isCall() or (super_ctor.isCol() and super_ctor.asCol().kind == .object);

        if (!super_ok) {
            return RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"superCtor\" argument must be of type function",
            );
        }
        if (use_arc and ctor.isCall()) {
            const cp = CallableProps.ensureProps(ctor.asCall());
            var forms_cycle = false;

            if (super_ctor.storage()) |node| {
                Collection.epoch += 1;
                const env_cycle = if (ctor.asCall().env) |ev|
                    node.reaches(ev)
                else
                    false;
                forms_cycle = node.reaches(cp) or env_cycle;
            }

            if (!forms_cycle) {
                Collection.define(V.makeCol(cp), str("super_"), super_ctor.read());
            }
            const c_proto = CallableProps.ensurePrototype(ctor.asCall());
            defer c_proto.drop();
            const s_proto =
                if (super_ctor.isCall())
                    CallableProps.getProp(super_ctor, str("prototype"))
                else
                    Collection.getBorrowed(super_ctor, str("prototype"));
            defer s_proto.drop();
            if (c_proto.isCol() and
                c_proto.asCol().kind == .object and
                (s_proto.isCol() or s_proto.isCall()))
            {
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
            if (std.math.isFinite(sig_v.asNum()) and
                @trunc(sig_v.asNum()) == sig_v.asNum() and
                sig_v.asNum() >= 1.0 and
                sig_v.asNum() <= 64.0)
            {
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
        _ = RtHelpers.throwCodeError(
            "TypeError",
            "ERR_INVALID_ARG_TYPE",
            "The \"" ++ arg_name ++ "\" argument must be of type string or an instance of Array",
        );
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
            return RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"promise\" argument must be an instance of Promise",
            );
        } else {
            const p = Builtins.arg(args, 0);
            if (!p.isCol() or p.asCol().kind != .promise) {
                return RtHelpers.throwCodeError(
                    "TypeError",
                    "ERR_INVALID_ARG_TYPE",
                    "The \"promise\" argument must be an instance of Promise",
                );
            }
            Microtasks.markHandled(p.asCol());
            return .undef;
        }
    }

    const appendArr = NodeUtil39Rate.appendArr;
    const makeArgsArray = NodeUtil39Rate.makeArgsArray;
    const callFnWithBorrowedArgs = NodeUtil39Rate.callFnWithBorrowedArgs;
    const settlePromiseWithCall = NodeUtil39Rate.settlePromiseWithCall;
    const debounceTimerFn = NodeUtil39Rate.debounceTimerFn;
    const debounceCallFn = NodeUtil39Rate.debounceCallFn;
    const debounce = NodeUtil39Rate.debounce;
    const nowLoopMs = NodeUtil39Rate.nowLoopMs;
    const throttleTickFn = NodeUtil39Rate.throttleTickFn;
    const throttleCallFn = NodeUtil39Rate.throttleCallFn;
    const throttle = NodeUtil39Rate.throttle;
};
