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
const PerfEntries = _zls.PerfEntries;
const PerfObserverOps = _zls.PerfObserverOps;
const ProcessBuiltin = _zls.ProcessBuiltin;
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
            const rank: usize = if (rank_f <= 1.0) 1 else @min(self.samples.items.len, @as(usize, @intFromFloat(rank_f)));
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

    fn readEluPair(v: V, comptime arg_name: []const u8) ?struct { valid: bool, idle: f64, active: f64 } {
        if (!v.isCol() or v.asCol().kind != .object) {
            _ = RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"" ++ arg_name ++ "\" argument must be of type object");
            return null;
        }
        const idle_sl = v.asCol().lookup("idle") orelse return .{ .valid = false, .idle = 0, .active = 0 };
        const act_sl = v.asCol().lookup("active") orelse return .{ .valid = false, .idle = 0, .active = 0 };
        if (!idle_sl.*.isNum() or !act_sl.*.isNum()) return .{ .valid = false, .idle = 0, .active = 0 };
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
        const elapsed_ns: i96 = if (now_ns > ProcessBuiltin.start_ns) now_ns - ProcessBuiltin.start_ns else 0;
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
        const start_ms: f64 = if (comptime feat.async_rt) PerfEntries.nowMs() else 0.0;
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
            return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"fn\" argument must be of type function");
        }
        var hist_id_v: V = .undef;
        const opts_v = Builtins.arg(args, 1);
        if (!opts_v.isUndef() and !opts_v.isNil()) {
            if (!opts_v.isCol() or opts_v.asCol().kind != .object) {
                return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"options\" argument must be of type object");
            }
            if (opts_v.asCol().lookup("histogram")) |hs| if (!hs.*.isUndef()) {
                if (hs.*.isCol() and hs.asCol().kind == .object) {
                    if (hs.asCol().lookup("\x00hist_id")) |id_sl| if (id_sl.*.isNum()) {
                        hist_id_v = id_sl.*;
                    };
                }
                if (hist_id_v.isUndef()) {
                    return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"options.histogram\" property must be an instance of RecordableHistogram");
                }
            };
        }
        return Callable.make(timerifyWrapper, fn_v.asCall().arity, 0, &.{ fn_v.read(), hist_id_v });
    }

    fn parsePositiveInt(v: V, comptime name: []const u8) ?i64 {
        if (v.isNum()) {
            if (!std.math.isFinite(v.asNum()) or @trunc(v.asNum()) != v.asNum() or v.asNum() < 1.0 or v.asNum() > max_safe_int_f64) {
                _ = RtHelpers.throwCodeError("RangeError", "ERR_OUT_OF_RANGE", "The value of \"" ++ name ++ "\" is out of range");
                return null;
            }
            return @intFromFloat(v.asNum());
        }
        if (comptime feat.bigint) {
            if (v.isCol() and v.asCol().kind == .bigint) {
                const exact = v.asCol().data.bigint.?.toI64Exact() orelse {
                    _ = RtHelpers.throwCodeError("RangeError", "ERR_OUT_OF_RANGE", "The value of \"" ++ name ++ "\" is out of range");
                    return null;
                };
                if (exact < 1) {
                    _ = RtHelpers.throwCodeError("RangeError", "ERR_OUT_OF_RANGE", "The value of \"" ++ name ++ "\" is out of range");
                    return null;
                }
                return exact;
            }
        }
        _ = RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"" ++ name ++ "\" argument must be of type number or bigint");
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
            return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"other\" argument must be an instance of Histogram");
        }
        const id_sl = other_v.asCol().lookup("\x00hist_id") orelse {
            return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"other\" argument must be an instance of Histogram");
        };
        if (!id_sl.*.isNum()) {
            return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"other\" argument must be an instance of Histogram");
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

    fn histPercentileFn(frame: Frame) V {
        defer Builtins.release(frame.args);
        const h = findHist(@intFromFloat(frame.env[0].asNum())) orelse return num(0);
        const p_v = Builtins.arg(frame.args, 0);
        if (!p_v.isNum()) {
            return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"percentile\" argument must be of type number");
        }
        if (!std.math.isFinite(p_v.asNum()) or p_v.asNum() <= 0.0 or p_v.asNum() > 100.0) {
            return RtHelpers.throwCodeError("RangeError", "ERR_OUT_OF_RANGE", "The value of \"percentile\" is out of range. It must be > 0 and <= 100");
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
        const h = findHist(@intFromFloat(frame.env[0].asNum())) orelse return num(@floatFromInt(std.math.maxInt(i64)));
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

    fn eldTickFn(frame: Frame) V {
        defer Builtins.release(frame.args);
        const h = findHist(@intFromFloat(frame.env[0].asNum())) orelse return .undef;
        if (!h.enabled) return .undef;
        const now_ns = std.Io.Clock.awake.now(global_io).nanoseconds;
        const delay_ns: i96 = if (now_ns > h.expected_ns) now_ns - h.expected_ns else 0;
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
        pack.field(str("\x00tag"), str(if (is_eld) "IntervalHistogram" else "RecordableHistogram"));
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
                return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"options\" argument must be of type object");
            }
            if (opts_v.asCol().lookup("lowest")) |sl| if (!sl.*.isUndef()) {
                lowest = parsePositiveInt(sl.*, "options.lowest") orelse return .undef;
            };
            if (opts_v.asCol().lookup("highest")) |sl| if (!sl.*.isUndef()) {
                highest = parsePositiveInt(sl.*, "options.highest") orelse return .undef;
            };
            if (opts_v.asCol().lookup("figures")) |sl| if (!sl.*.isUndef()) {
                if (!sl.*.isNum()) {
                    return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"options.figures\" property must be of type number");
                }
                if (!std.math.isFinite(sl.asNum()) or @trunc(sl.asNum()) != sl.asNum() or sl.asNum() < 1.0 or sl.asNum() > 5.0) {
                    return RtHelpers.throwCodeError("RangeError", "ERR_OUT_OF_RANGE", "The value of \"options.figures\" is out of range");
                }
                figures = @intFromFloat(sl.asNum());
            };
            if (@as(i128, highest) < @as(i128, lowest) * 2) {
                return RtHelpers.throwCodeError("RangeError", "ERR_OUT_OF_RANGE", "The value of \"options.highest\" is out of range");
            }
        }
        const id = next_id;
        next_id += 1;
        histograms.append(allocator, .{ .id = id, .lowest = lowest, .highest = highest, .figures = figures }) catch @panic("out of memory");
        return makeHistObj(id, false);
    }

    fn monitorEventLoopDelay(args: []const V) V {
        defer Builtins.release(args);
        var res_ms: f64 = 10.0;
        const opts_v = Builtins.arg(args, 0);
        if (!opts_v.isUndef() and !opts_v.isNil()) {
            if (!opts_v.isCol() or opts_v.asCol().kind != .object) {
                return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"options\" argument must be of type object");
            }
            if (opts_v.asCol().lookup("resolution")) |sl| if (!sl.*.isUndef()) {
                if (!sl.*.isNum()) {
                    return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"options.resolution\" property must be of type number");
                }
                if (!std.math.isFinite(sl.asNum()) or @trunc(sl.asNum()) != sl.asNum() or sl.asNum() < 1.0 or sl.asNum() > 2_147_483_647.0) {
                    return RtHelpers.throwCodeError("RangeError", "ERR_OUT_OF_RANGE", "The value of \"options.resolution\" is out of range");
                }
                res_ms = sl.asNum();
            };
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
};
