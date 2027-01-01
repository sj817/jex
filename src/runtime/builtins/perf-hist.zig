// Stage 11 node:perf_hooks additions: eventLoopUtilization, timerify, createHistogram, monitorEventLoopDelay.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const feat = _zls.feat;
const Builtins = _zls.Builtins;
const Callable = _zls.Callable;
const Collection = _zls.Collection;
const EventLoop = _zls.EventLoop;
const Frame = _zls.Frame;
const Pack = _zls.Pack;
const PerfHistCalc = _zls.PerfHistCalc;
const RtHelpers = _zls.RtHelpers;
const V = _zls.V;
const boolean = _zls.boolean;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var global_io: std.Io = undefined;
// @jex-zls:end
pub const PerfHist = struct {
    const max_safe_int_i64: i64 = 9_007_199_254_740_991;

    const max_safe_int_f64: f64 = 9_007_199_254_740_991.0;

    const HistState = struct {
        id: u64,
        lowest: i64 = 1,
        highest: i64 = max_safe_int_i64,
        figures: u8 = 3,
        samples: std.ArrayList(i64) = .empty,
        sorted: bool = true,
        exceeds: u64 = 0,
        prev_ns: i96 = 0,
        is_eld: bool = false,
        resolution_ms: f64 = 10.0,
        enabled: bool = false,
        timer_id: u64 = 0,
        expected_ns: i96 = 0,

        fn recordVal(self: *HistState, raw: i64) void {
            if (raw > self.highest) {
                self.exceeds += 1;
                return;
            }

            const clamped = @max(raw, self.lowest);
            self.samples.append(allocator, clamped) catch @panic("out of memory");
            self.sorted = false;
        }

        fn ensureSorted(self: *HistState) void {
            if (self.sorted) return;
            std.mem.sort(i64, self.samples.items, {}, std.sort.asc(i64));
            self.sorted = true;
        }

        fn percentileVal(self: *HistState, p: f64) f64 {
            if (self.samples.items.len == 0) return 0.0;
            self.ensureSorted();
            const n_f: f64 = @floatFromInt(self.samples.items.len);
            const rank_f = @ceil((p / 100.0) * n_f);
            const rank: usize =
                if (rank_f <= 1.0)
                    1
                else
                    @min(self.samples.items.len, @as(usize, @intFromFloat(rank_f)));
            return @floatFromInt(self.samples.items[rank - 1]);
        }

        fn calcMean(self: *const HistState) f64 {
            if (self.samples.items.len == 0) return std.math.nan(f64);
            var sum: f64 = 0.0;
            for (self.samples.items) |v| sum += @as(f64, @floatFromInt(v));
            return sum / @as(f64, @floatFromInt(self.samples.items.len));
        }

        fn calcStddev(self: *const HistState) f64 {
            if (self.samples.items.len == 0) return std.math.nan(f64);
            const mean = self.calcMean();
            var sq_sum: f64 = 0.0;
            for (self.samples.items) |v| {
                const d = @as(f64, @floatFromInt(v)) - mean;
                sq_sum += d * d;
            }

            return @sqrt(sq_sum / @as(f64, @floatFromInt(self.samples.items.len)));
        }
    };

    var next_id: u64 = 1;

    var histograms: std.ArrayList(HistState) = .empty;

    fn cleanup() void {
        for (histograms.items) |*h| h.samples.deinit(allocator);
        histograms.deinit(allocator);
        histograms = .empty;
        next_id = 1;
    }

    fn findHist(id: u64) ?*HistState {
        for (histograms.items) |*h| if (h.id == id) return h;
        return null;
    }

    fn histRecordFn(frame: Frame) V {
        defer Builtins.release(frame.args);

        const h = findHist(@intFromFloat(frame.env[0].asNum())) orelse return .undef;
        const val = parsePositiveInt(Builtins.arg(frame.args, 0), "val") orelse return .undef;
        h.recordVal(val);
        return .undef;
    }

    fn histRecordDeltaFn(frame: Frame) V {
        defer Builtins.release(frame.args);

        const h = findHist(@intFromFloat(frame.env[0].asNum())) orelse return .undef;
        const now_ns = std.Io.Clock.awake.now(global_io).nanoseconds;
        if (h.prev_ns > 0) {
            const delta_ns: i96 = if (now_ns > h.prev_ns) now_ns - h.prev_ns else 1;
            const sample: i64 = @intCast(@min(@max(delta_ns, 1), std.math.maxInt(i64)));
            h.recordVal(sample);
        }

        h.prev_ns = now_ns;
        return .undef;
    }

    fn histAddFn(frame: Frame) V {
        defer Builtins.release(frame.args);

        const h = findHist(@intFromFloat(frame.env[0].asNum())) orelse return .undef;
        const other_v = Builtins.arg(frame.args, 0);
        if (!other_v.isCol() or other_v.asCol().kind != .object) {
            return RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"other\" argument must be an instance of Histogram",
            );
        }

        const id_sl = other_v.asCol().lookup("\x00hist_id") orelse {
            return RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"other\" argument must be an instance of Histogram",
            );
        };
        if (!id_sl.*.isNum()) {
            return RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"other\" argument must be an instance of Histogram",
            );
        }

        const other_id: u64 = @intFromFloat(id_sl.asNum());
        const other = findHist(other_id) orelse return .undef;
        const src_len = other.samples.items.len;
        if (src_len > 0) {
            h.samples.ensureUnusedCapacity(allocator, src_len) catch @panic("out of memory");
            const src_ptr = findHist(other_id).?;
            const dst_ptr = findHist(@intFromFloat(frame.env[0].asNum())).?;
            for (0..src_len) |i| dst_ptr.samples.appendAssumeCapacity(src_ptr.samples.items[i]);
            dst_ptr.sorted = false;
        }

        const dst_final = findHist(@intFromFloat(frame.env[0].asNum())).?;
        dst_final.exceeds += findHist(other_id).?.exceeds;
        return .undef;
    }

    fn histResetFn(frame: Frame) V {
        defer Builtins.release(frame.args);

        const h = findHist(@intFromFloat(frame.env[0].asNum())) orelse return .undef;
        h.samples.clearRetainingCapacity();
        h.sorted = true;
        h.exceeds = 0;
        h.prev_ns = 0;
        return .undef;
    }

    fn eldTickFn(frame: Frame) V {
        defer Builtins.release(frame.args);

        const h = findHist(@intFromFloat(frame.env[0].asNum())) orelse return .undef;
        if (!h.enabled) return .undef;
        const now_ns = std.Io.Clock.awake.now(global_io).nanoseconds;
        const delay_ns: i96 =
            if (now_ns > h.expected_ns)
                now_ns - h.expected_ns
            else
                0;
        const sample: i64 = @intCast(@min(@max(delay_ns, 1), std.math.maxInt(i64)));
        h.recordVal(sample);
        h.expected_ns = now_ns + @as(i96, @intFromFloat(h.resolution_ms)) * std.time.ns_per_ms;
        return .undef;
    }

    fn eldEnableFn(frame: Frame) V {
        defer Builtins.release(frame.args);

        const id: u64 = @intFromFloat(frame.env[0].asNum());
        const h = findHist(id) orelse return boolean(false);
        if (h.enabled) return boolean(false);
        h.enabled = true;
        if (comptime feat.async_rt) {
            if (use_arc) {
                const now_ns = std.Io.Clock.awake.now(global_io).nanoseconds;
                h.expected_ns = now_ns + @as(i96, @intFromFloat(h.resolution_ms)) * std.time.ns_per_ms;
                const cb = Callable.make(eldTickFn, 0, 0, &.{num(@floatFromInt(id))});
                const tid = EventLoop.scheduleTimer(&.{ cb, num(h.resolution_ms) }, true);
                h.timer_id = @intFromFloat(tid.asNum());
            }
        }

        return boolean(true);
    }

    fn eldDisableFn(frame: Frame) V {
        defer Builtins.release(frame.args);

        const h = findHist(@intFromFloat(frame.env[0].asNum())) orelse return boolean(false);
        if (!h.enabled) return boolean(false);
        h.enabled = false;
        if (comptime feat.async_rt) {
            if (use_arc and h.timer_id != 0) {
                _ = EventLoop.clearTimer(&.{num(@floatFromInt(h.timer_id))});
                h.timer_id = 0;
            }
        }

        return boolean(true);
    }

    fn makeHistObj(id: u64, is_eld: bool) V {
        const id_v = num(@floatFromInt(id));
        var pack: Pack = .{};
        defer pack.free();

        const tag_name = if (is_eld) "IntervalHistogram" else "RecordableHistogram";
        pack.field(str("\x00tag"), str(tag_name));
        pack.field(str("\x00hist_id"), id_v);
        pack.field(str("record"), Callable.make(histRecordFn, 1, 0, &.{id_v}));
        pack.field(str("recordDelta"), Callable.make(histRecordDeltaFn, 0, 0, &.{id_v}));
        pack.field(str("add"), Callable.make(histAddFn, 1, 0, &.{id_v}));
        pack.field(str("reset"), Callable.make(histResetFn, 0, 0, &.{id_v}));
        pack.field(str("percentile"), Callable.make(histPercentileFn, 1, 0, &.{id_v}));
        pack.field(str("\x00g:percentiles"), Callable.make(histPercentilesFn, 0, 0, &.{id_v}));
        pack.field(str("\x00g:min"), Callable.make(histMinFn, 0, 0, &.{id_v}));
        pack.field(str("\x00g:max"), Callable.make(histMaxFn, 0, 0, &.{id_v}));
        pack.field(str("\x00g:mean"), Callable.make(histMeanFn, 0, 0, &.{id_v}));
        pack.field(str("\x00g:stddev"), Callable.make(histStddevFn, 0, 0, &.{id_v}));
        pack.field(str("\x00g:count"), Callable.make(histCountFn, 0, 0, &.{id_v}));
        pack.field(str("\x00g:exceeds"), Callable.make(histExceedsFn, 0, 0, &.{id_v}));
        if (is_eld) {
            pack.field(str("enable"), Callable.make(eldEnableFn, 0, 0, &.{id_v}));
            pack.field(str("disable"), Callable.make(eldDisableFn, 0, 0, &.{id_v}));
        }

        return Collection.make(false, pack.values.items);
    }

    fn createHistogram(args: []const V) V {
        defer Builtins.release(args);

        var lowest: i64 = 1;
        var highest: i64 = max_safe_int_i64;
        var figures: u8 = 3;
        const opts_v = Builtins.arg(args, 0);
        if (!opts_v.isUndef() and !opts_v.isNil()) {
            if (!opts_v.isCol() or opts_v.asCol().kind != .object) {
                return RtHelpers.throwCodeError(
                    "TypeError",
                    "ERR_INVALID_ARG_TYPE",
                    "The \"options\" argument must be of type object",
                );
            }

            if (opts_v.asCol().lookup("lowest")) |sl| {
                if (!sl.*.isUndef()) {
                    lowest = parsePositiveInt(sl.*, "options.lowest") orelse return .undef;
                }
            }

            if (opts_v.asCol().lookup("highest")) |sl| {
                if (!sl.*.isUndef()) {
                    highest = parsePositiveInt(sl.*, "options.highest") orelse return .undef;
                }
            }

            if (opts_v.asCol().lookup("figures")) |sl| {
                if (!sl.*.isUndef()) {
                    if (!sl.*.isNum()) {
                        return RtHelpers.throwCodeError(
                            "TypeError",
                            "ERR_INVALID_ARG_TYPE",
                            "The \"options.figures\" property must be of type number",
                        );
                    }

                    if (!std.math.isFinite(sl.asNum()) or
                        @trunc(sl.asNum()) != sl.asNum() or
                        sl.asNum() < 1.0 or
                        sl.asNum() > 5.0)
                    {
                        return RtHelpers.throwCodeError(
                            "RangeError",
                            "ERR_OUT_OF_RANGE",
                            "The value of \"options.figures\" is out of range",
                        );
                    }

                    figures = @intFromFloat(sl.asNum());
                }
            }

            if (@as(i128, highest) < @as(i128, lowest) * 2) {
                return RtHelpers.throwCodeError(
                    "RangeError",
                    "ERR_OUT_OF_RANGE",
                    "The value of \"options.highest\" is out of range",
                );
            }
        }

        const id = next_id;
        next_id += 1;
        histograms.append(
            allocator,
            .{ .id = id, .lowest = lowest, .highest = highest, .figures = figures },
        ) catch
            @panic("out of memory");
        return makeHistObj(id, false);
    }

    fn monitorEventLoopDelay(args: []const V) V {
        defer Builtins.release(args);

        var res_ms: f64 = 10.0;
        const opts_v = Builtins.arg(args, 0);
        if (!opts_v.isUndef() and !opts_v.isNil()) {
            if (!opts_v.isCol() or opts_v.asCol().kind != .object) {
                return RtHelpers.throwCodeError(
                    "TypeError",
                    "ERR_INVALID_ARG_TYPE",
                    "The \"options\" argument must be of type object",
                );
            }

            if (opts_v.asCol().lookup("resolution")) |sl| {
                if (!sl.*.isUndef()) {
                    if (!sl.*.isNum()) {
                        return RtHelpers.throwCodeError(
                            "TypeError",
                            "ERR_INVALID_ARG_TYPE",
                            "The \"options.resolution\" property must be of type number",
                        );
                    }

                    if (!std.math.isFinite(sl.asNum()) or
                        @trunc(sl.asNum()) != sl.asNum() or
                        sl.asNum() < 1.0 or
                        sl.asNum() > 2_147_483_647.0)
                    {
                        return RtHelpers.throwCodeError(
                            "RangeError",
                            "ERR_OUT_OF_RANGE",
                            "The value of \"options.resolution\" is out of range",
                        );
                    }

                    res_ms = sl.asNum();
                }
            }
        }

        const id = next_id;
        next_id += 1;
        histograms.append(allocator, .{
            .id = id,
            .lowest = 1,
            .highest = 3_600_000_000_000,
            .figures = 3,
            .is_eld = true,
            .resolution_ms = res_ms,
        }) catch @panic("out of memory");
        return makeHistObj(id, true);
    }

    const eventLoopUtilization = PerfHistCalc.eventLoopUtilization;
    const histCountFn = PerfHistCalc.histCountFn;
    const histExceedsFn = PerfHistCalc.histExceedsFn;
    const histMaxFn = PerfHistCalc.histMaxFn;
    const histMeanFn = PerfHistCalc.histMeanFn;
    const histMinFn = PerfHistCalc.histMinFn;
    const histPercentileFn = PerfHistCalc.histPercentileFn;
    const histPercentilesFn = PerfHistCalc.histPercentilesFn;
    const histStddevFn = PerfHistCalc.histStddevFn;
    const makeEluObj = PerfHistCalc.makeEluObj;
    const parsePositiveInt = PerfHistCalc.parsePositiveInt;
    const readEluPair = PerfHistCalc.readEluPair;
    const timerify = PerfHistCalc.timerify;
    const timerifyWrapper = PerfHistCalc.timerifyWrapper;
};
