// Performance event loop utilization, timerify, and histogram helpers.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const feat = _zls.feat;
const Builtins = _zls.Builtins;
const Callable = _zls.Callable;
const Collection = _zls.Collection;
const Frame = _zls.Frame;
const PerfEntries = _zls.PerfEntries;
const PerfHist = _zls.PerfHist;
const PerfObserverOps = _zls.PerfObserverOps;
const ProcessBuiltin = _zls.ProcessBuiltin;
const RtHelpers = _zls.RtHelpers;
const V = _zls.V;
const num = _zls.num;
const str = _zls.str;
var global_io: std.Io = undefined;
// @jex-zls:end
pub const PerfHistCalc = struct {
    const findHist = PerfHist.findHist;
    const max_safe_int_f64 = PerfHist.max_safe_int_f64;

    fn readEluPair(v: V, comptime arg_name: []const u8) ?struct { valid: bool, idle: f64, active: f64 } {
        if (!v.isCol() or v.asCol().kind != .object) {
            _ = RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"" ++ arg_name ++ "\" argument must be of type object",
            );
            return null;
        }

        const idle_sl = v.asCol().lookup("idle") orelse return .{ .valid = false, .idle = 0, .active = 0 };
        const act_sl = v.asCol().lookup("active") orelse return .{ .valid = false, .idle = 0, .active = 0 };
        if (!idle_sl.*.isNum() or !act_sl.*.isNum()) {
            return .{ .valid = false, .idle = 0, .active = 0 };
        }

        return .{ .valid = true, .idle = idle_sl.asNum(), .active = act_sl.asNum() };
    }

    fn makeEluObj(idle: f64, active: f64) V {
        const total = idle + active;
        const util_val: f64 = if (total == 0.0) 0.0 else active / total;
        return Collection.make(false, &.{
            str("idle"),        num(idle),
            str("active"),      num(active),
            str("utilization"), num(util_val),
        });
    }

    fn eventLoopUtilization(args: []const V) V {
        defer Builtins.release(args);

        const now_ns = std.Io.Clock.awake.now(global_io).nanoseconds;
        const elapsed_ns: i96 =
            if (now_ns > ProcessBuiltin.start_ns)
                now_ns - ProcessBuiltin.start_ns
            else
                0;
        const cur_active: f64 = @as(f64, @floatFromInt(elapsed_ns)) / 1_000_000.0;
        const cur_idle: f64 = 0.0;
        const u1_v = Builtins.arg(args, 0);
        const u2_v = Builtins.arg(args, 1);
        if (u1_v.isUndef()) return makeEluObj(cur_idle, cur_active);
        const elu1 = readEluPair(u1_v, "utilization1") orelse return .undef;
        if (!elu1.valid) return makeEluObj(0.0, 0.0);
        if (u2_v.isUndef()) return makeEluObj(cur_idle - elu1.idle, cur_active - elu1.active);
        const elu2 = readEluPair(u2_v, "utilization2") orelse return .undef;
        if (!elu2.valid) return makeEluObj(0.0, 0.0);
        return makeEluObj(elu1.idle - elu2.idle, elu1.active - elu2.active);
    }

    fn timerifyWrapper(frame: Frame) V {
        const start_ns = std.Io.Clock.awake.now(global_io).nanoseconds;
        const start_ms: f64 =
            if (comptime feat.async_rt)
                PerfEntries.nowMs()
            else
                0.0;
        const res = frame.env[0].asCall().callWithReceiver(frame.receiver, frame.args);
        const end_ns = std.Io.Clock.awake.now(global_io).nanoseconds;
        const dur_ns: i96 = if (end_ns > start_ns) end_ns - start_ns else 0;
        if (frame.env[1].isNum()) {
            if (findHist(@intFromFloat(frame.env[1].asNum()))) |h| {
                const sample: i64 = @intCast(@min(@max(dur_ns, 1), std.math.maxInt(i64)));
                h.recordVal(sample);
            }
        }

        if (comptime feat.async_rt) {
            const dur_ms: f64 = @as(f64, @floatFromInt(dur_ns)) / 1_000_000.0;
            const entry_v = Collection.make(false, &.{
                str("name"),      str("timerify"),
                str("entryType"), str("function"),
                str("startTime"), num(start_ms),
                str("duration"),  num(dur_ms),
                str("detail"),    .nil,
            });
            defer entry_v.drop();

            PerfObserverOps.notify(entry_v);
        }

        return res;
    }

    fn timerify(args: []const V) V {
        defer Builtins.release(args);

        const fn_v = Builtins.arg(args, 0);
        if (!fn_v.isCall()) {
            return RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"fn\" argument must be of type function",
            );
        }

        var hist_id_v: V = .undef;
        const opts_v = Builtins.arg(args, 1);
        if (!opts_v.isUndef() and !opts_v.isNil()) {
            if (!opts_v.isCol() or opts_v.asCol().kind != .object) {
                return RtHelpers.throwCodeError(
                    "TypeError",
                    "ERR_INVALID_ARG_TYPE",
                    "The \"options\" argument must be of type object",
                );
            }

            if (opts_v.asCol().lookup("histogram")) |hs| {
                if (!hs.*.isUndef()) {
                    if (hs.*.isCol() and hs.asCol().kind == .object) {
                        if (hs.asCol().lookup("\x00hist_id")) |id_sl| {
                            if (id_sl.*.isNum()) {
                                hist_id_v = id_sl.*;
                            }
                        }
                    }

                    if (hist_id_v.isUndef()) {
                        return RtHelpers.throwCodeError(
                            "TypeError",
                            "ERR_INVALID_ARG_TYPE",
                            "The \"options.histogram\" property must be an instance of RecordableHistogram",
                        );
                    }
                }
            }
        }

        return Callable.make(timerifyWrapper, fn_v.asCall().arity, 0, &.{ fn_v.read(), hist_id_v });
    }

    fn parsePositiveInt(v: V, comptime name: []const u8) ?i64 {
        if (v.isNum()) {
            if (!std.math.isFinite(v.asNum()) or
                @trunc(v.asNum()) != v.asNum() or
                v.asNum() < 1.0 or
                v.asNum() > max_safe_int_f64)
            {
                _ = RtHelpers.throwCodeError(
                    "RangeError",
                    "ERR_OUT_OF_RANGE",
                    "The value of \"" ++ name ++ "\" is out of range",
                );
                return null;
            }

            return @intFromFloat(v.asNum());
        }

        if (comptime feat.bigint) {
            if (v.isCol() and v.asCol().kind == .bigint) {
                const exact = v.asCol().data.bigint.?.toI64Exact() orelse {
                    _ = RtHelpers.throwCodeError(
                        "RangeError",
                        "ERR_OUT_OF_RANGE",
                        "The value of \"" ++ name ++ "\" is out of range",
                    );
                    return null;
                };
                if (exact < 1) {
                    _ = RtHelpers.throwCodeError(
                        "RangeError",
                        "ERR_OUT_OF_RANGE",
                        "The value of \"" ++ name ++ "\" is out of range",
                    );
                    return null;
                }

                return exact;
            }
        }

        _ = RtHelpers.throwCodeError(
            "TypeError",
            "ERR_INVALID_ARG_TYPE",
            "The \"" ++ name ++ "\" argument must be of type number or bigint",
        );
        return null;
    }

    fn histPercentileFn(frame: Frame) V {
        defer Builtins.release(frame.args);

        const h = findHist(@intFromFloat(frame.env[0].asNum())) orelse return num(0);
        const p_v = Builtins.arg(frame.args, 0);
        if (!p_v.isNum()) {
            return RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"percentile\" argument must be of type number",
            );
        }

        if (!std.math.isFinite(p_v.asNum()) or p_v.asNum() <= 0.0 or p_v.asNum() > 100.0) {
            return RtHelpers.throwCodeError(
                "RangeError",
                "ERR_OUT_OF_RANGE",
                "The value of \"percentile\" is out of range. It must be > 0 and <= 100",
            );
        }

        return num(h.percentileVal(p_v.asNum()));
    }

    fn histPercentilesFn(frame: Frame) V {
        defer Builtins.release(frame.args);

        const h = findHist(@intFromFloat(frame.env[0].asNum())) orelse return Collection.makeTable(.map);
        const map_v = Collection.makeTable(.map);
        if (h.samples.items.len == 0) return map_v;
        h.ensureSorted();
        const tbl = map_v.asCol().data.table.?;
        tbl.set(map_v.asCol(), num(0.0), num(@floatFromInt(h.samples.items[0])), false);
        const milestones = [_]f64{ 50.0, 75.0, 87.5, 90.0, 95.0, 99.0, 99.9, 100.0 };
        for (milestones) |p| {
            tbl.set(map_v.asCol(), num(p), num(h.percentileVal(p)), false);
        }

        return map_v;
    }

    fn histMinFn(frame: Frame) V {
        defer Builtins.release(frame.args);

        const h = findHist(@intFromFloat(frame.env[0].asNum())) orelse
            return num(@floatFromInt(std.math.maxInt(i64)));
        if (h.samples.items.len == 0) return num(@floatFromInt(std.math.maxInt(i64)));
        h.ensureSorted();
        return num(@floatFromInt(h.samples.items[0]));
    }

    fn histMaxFn(frame: Frame) V {
        defer Builtins.release(frame.args);

        const h = findHist(@intFromFloat(frame.env[0].asNum())) orelse return num(0);
        if (h.samples.items.len == 0) return num(0);
        h.ensureSorted();
        return num(@floatFromInt(h.samples.items[h.samples.items.len - 1]));
    }

    fn histMeanFn(frame: Frame) V {
        defer Builtins.release(frame.args);

        const h = findHist(@intFromFloat(frame.env[0].asNum())) orelse return num(std.math.nan(f64));
        return num(h.calcMean());
    }

    fn histStddevFn(frame: Frame) V {
        defer Builtins.release(frame.args);

        const h = findHist(@intFromFloat(frame.env[0].asNum())) orelse return num(std.math.nan(f64));
        return num(h.calcStddev());
    }

    fn histCountFn(frame: Frame) V {
        defer Builtins.release(frame.args);

        const h = findHist(@intFromFloat(frame.env[0].asNum())) orelse return num(0);
        return num(@floatFromInt(h.samples.items.len));
    }

    fn histExceedsFn(frame: Frame) V {
        defer Builtins.release(frame.args);

        const h = findHist(@intFromFloat(frame.env[0].asNum())) orelse return num(0);
        return num(@floatFromInt(h.exceeds));
    }
};
