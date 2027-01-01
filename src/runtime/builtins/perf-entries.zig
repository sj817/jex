// Native W3C User Timing / node:perf_hooks marks, measures, and performance entries.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const Builtins = _zls.Builtins;
const Collection = _zls.Collection;
const EventLoop = _zls.EventLoop;
const Flow = _zls.Flow;
const NumberBuiltin = _zls.NumberBuiltin;
const PerfObserverOps = _zls.PerfObserverOps;
const RtHelpers = _zls.RtHelpers;
const V = _zls.V;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var pending: ?V = null;
// @jex-zls:end
pub const PerfEntries = struct {
    const eq = std.mem.eql;

    const Entry = struct {
        name: []u8,
        is_measure: bool,
        start_time: f64,
        duration: f64,
        detail: V,
    };
    const MeasureSpec = struct { start: f64, duration: f64, detail: V };

    var entries: std.ArrayList(Entry) = .empty;

    fn cleanup() void {
        PerfObserverOps.cleanup();
        for (entries.items) |rec| {
            rec.detail.drop();
            allocator.free(rec.name);
        }

        entries.deinit(allocator);
        entries = .empty;
    }

    fn nowMs() f64 {
        return @as(f64, @floatFromInt(EventLoop.monotonicNs() - EventLoop.start_ns)) / 1_000_000.0;
    }

    fn makeEntryObj(rec: Entry) V {
        return Collection.make(false, &.{
            str("name"),      RtHelpers.makeStr(rec.name),
            str("entryType"), str(if (rec.is_measure) "measure" else "mark"),
            str("startTime"), num(rec.start_time),
            str("duration"),  num(rec.duration),
            str("detail"),    rec.detail.read(),
        });
    }

    fn findLastMarkTime(name: []const u8) ?f64 {
        var i = entries.items.len;
        while (i > 0) {
            i -= 1;
            const rec = entries.items[i];
            if (!rec.is_measure and eq(u8, rec.name, name)) return rec.start_time;
        }

        return null;
    }

    fn resolveMarkName(v: V) ?f64 {
        const mark_name = RtHelpers.toWebString(v);
        defer allocator.free(mark_name);

        return findLastMarkTime(mark_name) orelse {
            pending = RtHelpers.makeDomError("SyntaxError", "The mark does not exist", 12);
            return null;
        };
    }

    fn resolveMarkOrNumber(v: V) ?f64 {
        if (v.isNum()) {
            if (!std.math.isFinite(v.asNum()) or v.asNum() < 0.0) {
                _ = Flow.throwError("TypeError", "Timestamp must be a non-negative finite number");
                return null;
            }

            return v.asNum();
        }

        return resolveMarkName(v);
    }

    fn mark(args: []const V) V {
        defer Builtins.release(args);

        if (args.len < 1) {
            return RtHelpers.throwCodeError(
                "TypeError",
                "ERR_MISSING_ARGS",
                "The \"name\" argument must be specified",
            );
        }

        var start_time = nowMs();
        var detail_v: V = .nil;
        const opts_v = Builtins.arg(args, 1);
        if (!opts_v.isUndef() and !opts_v.isNil()) {
            if (!opts_v.isCol() or opts_v.asCol().kind != .object) {
                return RtHelpers.throwCodeError(
                    "TypeError",
                    "ERR_INVALID_ARG_TYPE",
                    "The \"options\" argument must be of type object",
                );
            }

            if (opts_v.asCol().lookup("startTime")) |st_slot| {
                if (!st_slot.*.isUndef()) {
                    if (st_slot.*.isCol() or st_slot.*.isCall()) {
                        return Flow.throwError("TypeError", "Invalid startTime");
                    }

                    const n = NumberBuiltin.toNumber(st_slot.*);
                    if (!std.math.isFinite(n) or n < 0.0) {
                        return Flow.throwError(
                            "TypeError",
                            "The startTime must be a non-negative finite number",
                        );
                    }

                    start_time = n;
                }
            }

            if (opts_v.asCol().lookup("detail")) |d_slot| {
                if (!d_slot.*.isUndef()) {
                    detail_v = d_slot.read();
                }
            }
        }

        const rec = Entry{
            .name = RtHelpers.toWebString(args[0]),
            .is_measure = false,
            .start_time = start_time,
            .duration = 0.0,
            .detail = detail_v,
        };
        entries.append(allocator, rec) catch @panic("out of memory");
        const entry_v = makeEntryObj(rec);
        PerfObserverOps.notify(entry_v);
        return entry_v;
    }

    fn parseMeasureOptions(obj: *Collection) ?MeasureSpec {
        const s_slot = obj.lookup("start");
        const e_slot = obj.lookup("end");
        const d_slot = obj.lookup("duration");
        const has_s = s_slot != null and !s_slot.?.*.isUndef();
        const has_e = e_slot != null and !e_slot.?.*.isUndef();
        const has_d = d_slot != null and !d_slot.?.*.isUndef();
        if ((has_s and has_e and has_d) or (has_d and !has_s and !has_e)) {
            _ = Flow.throwError("TypeError", "Invalid combination of start, end, and duration options");
            return null;
        }

        const s_val: f64 =
            if (has_s)
                resolveMarkOrNumber(s_slot.?.*) orelse return null
            else
                0.0;
        const e_val: f64 =
            if (has_e)
                resolveMarkOrNumber(e_slot.?.*) orelse return null
            else
                0.0;
        var d_val: f64 = 0.0;
        if (has_d) {
            const dv = d_slot.?.*;
            if (dv.isCol() or dv.isCall()) {
                _ = Flow.throwError("TypeError", "Invalid duration");
                return null;
            }

            d_val = NumberBuiltin.toNumber(dv);
            if (!std.math.isFinite(d_val)) {
                _ = Flow.throwError("TypeError", "Invalid duration");
                return null;
            }
        }

        const final_start: f64 =
            if (has_s)
                s_val
            else if (has_e and has_d)
                e_val - d_val
            else
                0.0;
        const final_dur: f64 =
            if (has_d)
                d_val
            else if (has_s and has_e)
                e_val - s_val
            else if (has_s)
                nowMs() - s_val
            else if (has_e)
                e_val
            else
                nowMs();
        var detail_v: V = .nil;
        if (obj.lookup("detail")) |det_slot| {
            if (!det_slot.*.isUndef()) {
                detail_v = det_slot.read();
            }
        }

        return .{ .start = final_start, .duration = final_dur, .detail = detail_v };
    }

    fn measure(args: []const V) V {
        defer Builtins.release(args);

        if (args.len < 1) {
            return RtHelpers.throwCodeError(
                "TypeError",
                "ERR_MISSING_ARGS",
                "The \"name\" argument must be specified",
            );
        }

        const a1 = Builtins.arg(args, 1);
        const a2 = Builtins.arg(args, 2);
        const spec: MeasureSpec = if (a1.isCol() and a1.asCol().kind == .object) blk: {
            if (!a2.isUndef()) {
                return Flow.throwError("TypeError", "Cannot provide both measure options and endMark");
            }

            break :blk parseMeasureOptions(a1.asCol()) orelse return .undef;
        } else blk: {
            const start_t: f64 =
                if (a1.isUndef() or a1.isNil())
                    0.0
                else
                    resolveMarkName(a1) orelse return .undef;
            const end_t: f64 =
                if (a2.isUndef() or a2.isNil())
                    nowMs()
                else
                    resolveMarkName(a2) orelse return .undef;
            break :blk .{ .start = start_t, .duration = end_t - start_t, .detail = .nil };
        };
        const rec = Entry{
            .name = RtHelpers.toWebString(args[0]),
            .is_measure = true,
            .start_time = spec.start,
            .duration = spec.duration,
            .detail = spec.detail,
        };
        entries.append(allocator, rec) catch @panic("out of memory");
        const entry_v = makeEntryObj(rec);
        PerfObserverOps.notify(entry_v);
        return entry_v;
    }

    fn getEntriesSorted(name_filter: ?[]const u8, type_filter: ?[]const u8) V {
        var idxs: std.ArrayList(usize) = .empty;
        defer idxs.deinit(allocator);

        for (entries.items, 0..) |rec, idx| {
            if (type_filter) |tf| {
                const rec_type = if (rec.is_measure) "measure" else "mark";
                if (!eq(u8, rec_type, tf)) {
                    continue;
                }
            }

            if (name_filter) |nf| {
                if (!eq(u8, rec.name, nf)) {
                    continue;
                }
            }

            idxs.append(allocator, idx) catch @panic("out of memory");
        }

        var i: usize = 1;
        while (i < idxs.items.len) : (i += 1) {
            const cur = idxs.items[i];
            const cur_t = entries.items[cur].start_time;
            var j = i;
            while (j > 0 and entries.items[idxs.items[j - 1]].start_time > cur_t) : (j -= 1) idxs.items[j] =
                idxs.items[j - 1];
            idxs.items[j] = cur;
        }

        var out: std.ArrayList(V) = .empty;
        defer out.deinit(allocator);

        for (idxs.items) |idx| out.append(allocator, makeEntryObj(entries.items[idx])) catch
            @panic("out of memory");
        return Collection.make(true, out.items);
    }

    fn getEntries(args: []const V) V {
        defer Builtins.release(args);

        return getEntriesSorted(null, null);
    }

    fn getEntriesByName(args: []const V) V {
        defer Builtins.release(args);

        const name_s = RtHelpers.toWebString(Builtins.arg(args, 0));
        defer allocator.free(name_s);

        const type_v = Builtins.arg(args, 1);
        if (type_v.isUndef()) return getEntriesSorted(name_s, null);
        const type_s = RtHelpers.toWebString(type_v);
        defer allocator.free(type_s);

        return getEntriesSorted(name_s, type_s);
    }

    fn getEntriesByType(args: []const V) V {
        defer Builtins.release(args);

        const type_s = RtHelpers.toWebString(Builtins.arg(args, 0));
        defer allocator.free(type_s);

        return getEntriesSorted(null, type_s);
    }

    fn clearByKind(args: []const V, is_measure: bool) V {
        defer Builtins.release(args);

        const name_v = Builtins.arg(args, 0);
        const filter: ?[]u8 =
            if (name_v.isUndef())
                null
            else
                RtHelpers.toWebString(name_v);
        defer if (filter) |f| allocator.free(f);

        var i: usize = 0;
        while (i < entries.items.len) {
            const rec = entries.items[i];
            if (rec.is_measure == is_measure and (filter == null or eq(u8, rec.name, filter.?))) {
                const removed = entries.orderedRemove(i);
                removed.detail.drop();
                allocator.free(removed.name);
            } else {
                i += 1;
            }
        }

        return .undef;
    }

    fn clearMarks(args: []const V) V {
        return clearByKind(args, false);
    }

    fn clearMeasures(args: []const V) V {
        return clearByKind(args, true);
    }
};
