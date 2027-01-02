// Native Date built-in using proleptic Gregorian civil math and OS timezone APIs.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const Builtins = _zls.Builtins;
const Collection = _zls.Collection;
const DateParse = _zls.DateParse;
const Flow = _zls.Flow;
const Frame = _zls.Frame;
const NumberBuiltin = _zls.NumberBuiltin;
const String = _zls.String;
const V = _zls.V;
const fail = _zls.fail;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var global_io: std.Io = undefined;
// @jex-zls:end
pub const DateBuiltin = struct {
    const builtin = @import("builtin");
    const eq = std.mem.eql;
    const nan = std.math.nan(f64);
    const ms_per_day: f64 = 86_400_000.0;
    const max_time_ms: f64 = 8.64e15;

    const Civil = struct {
        year: i64,
        month: u8,
        day: u8,
        dow: u8,
        hour: u8,
        minute: u8,
        second: u8,
        ms: u16,
    };

    const SystemTime = extern struct {
        year: u16,
        month: u16,
        day_of_week: u16,
        day: u16,
        hour: u16,
        minute: u16,
        second: u16,
        milliseconds: u16,
    };
    const WinTz = if (builtin.os.tag == .windows) struct {
        extern "kernel32" fn SystemTimeToTzSpecificLocalTime(
            ?*const anyopaque,
            *const SystemTime,
            *SystemTime,
        ) callconv(.winapi) i32;
        extern "kernel32" fn TzSpecificLocalTimeToSystemTime(
            ?*const anyopaque,
            *const SystemTime,
            *SystemTime,
        ) callconv(.winapi) i32;
    } else struct {};

    fn nowMs() f64 {
        return @floatFromInt(std.Io.Clock.real.now(global_io).toMilliseconds());
    }

    fn timeClip(t: f64) f64 {
        if (!std.math.isFinite(t) or @abs(t) > max_time_ms) return nan;
        return @trunc(t) + 0.0;
    }

    fn isLeap(year: i64) bool {
        return @mod(year, 4) == 0 and (@mod(year, 100) != 0 or @mod(year, 400) == 0);
    }

    fn daysFromCivil(y: i64, m: i64, d: i64) i64 {
        const yr = y - @intFromBool(m <= 2);
        const era = @divFloor(yr, 400);
        const yoe: u64 = @intCast(yr - era * 400);
        const mp: u64 = @intCast(if (m > 2) m - 3 else m + 9);
        const doy: u64 = (153 * mp + 2) / 5 + @as(u64, @intCast(d)) - 1;
        const doe: u64 = yoe * 365 + yoe / 4 - yoe / 100 + doy;
        return era * 146097 + @as(i64, @intCast(doe)) - 719468;
    }

    fn decompose(ms: f64) Civil {
        const total_ms: i64 = @intFromFloat(@trunc(ms));
        const day_num = @divFloor(total_ms, 86_400_000);
        const tod: u64 = @intCast(total_ms - day_num * 86_400_000);
        const z = day_num + 719468;
        const era = @divFloor(z, 146097);
        const doe: u64 = @intCast(z - era * 146097);
        const yoe: u64 = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365;
        const y: i64 = @as(i64, @intCast(yoe)) + era * 400;
        const doy: u64 = doe - (365 * yoe + yoe / 4 - yoe / 100);
        const mp: u64 = (5 * doy + 2) / 153;
        const d: u8 = @intCast(doy - (153 * mp + 2) / 5 + 1);
        const m1: u8 = @intCast(if (mp < 10) mp + 3 else mp - 9);
        const dow: u8 = @intCast(@mod(day_num + 4, 7));
        return .{
            .year = y + @intFromBool(m1 <= 2),
            .month = m1 - 1,
            .day = d,
            .dow = dow,
            .hour = @intCast(tod / 3_600_000),
            .minute = @intCast((tod / 60_000) % 60),
            .second = @intCast((tod / 1_000) % 60),
            .ms = @intCast(tod % 1_000),
        };
    }

    fn makeDay(year_f: f64, month_f: f64, date_f: f64) f64 {
        if (!std.math.isFinite(year_f) or !std.math.isFinite(month_f) or !std.math.isFinite(date_f)) {
            return nan;
        }

        const y = @trunc(year_f);
        const m = @trunc(month_f);
        const dt = @trunc(date_f);
        const ym = y + @floor(m / 12.0);
        if (!std.math.isFinite(ym) or @abs(ym) > 1_000_000.0) return nan;
        var mn = @mod(m, 12.0);
        if (mn < 0) mn += 12.0;
        const base = daysFromCivil(@intFromFloat(ym), @as(i64, @intFromFloat(mn)) + 1, 1);
        return @as(f64, @floatFromInt(base)) + dt - 1.0;
    }

    fn makeTime(hr: f64, min: f64, sec: f64, ms: f64) f64 {
        const all_fin = std.math.isFinite(hr) and std.math.isFinite(min) and
            std.math.isFinite(sec) and std.math.isFinite(ms);
        if (!all_fin) {
            return nan;
        }

        return @trunc(hr) * 3_600_000.0 + @trunc(min) * 60_000.0 + @trunc(sec) * 1_000.0 + @trunc(ms);
    }

    fn equivWinYear(year: i64) u16 {
        if (year >= 1601 and year <= 9999) return @intCast(year);
        const jan1_dow = @mod(daysFromCivil(year, 1, 1) + 4, 7);
        const leap = isLeap(year);
        var probe: i64 = 2000;
        while (probe < 2040) : (probe += 1) {
            if (isLeap(probe) == leap and @mod(daysFromCivil(probe, 1, 1) + 4, 7) == jan1_dow) {
                return @intCast(probe);
            }
        }

        return 2000;
    }

    fn toSystemTime(c: Civil, year_override: u16) SystemTime {
        return .{
            .year = year_override,
            .month = @as(u16, c.month) + 1,
            .day_of_week = c.dow,
            .day = c.day,
            .hour = c.hour,
            .minute = c.minute,
            .second = c.second,
            .milliseconds = c.ms,
        };
    }

    fn systemTimeToMs(st: SystemTime) f64 {
        const d = daysFromCivil(st.year, st.month, st.day);
        return @as(f64, @floatFromInt(d)) * ms_per_day + makeTime(
            @floatFromInt(st.hour),
            @floatFromInt(st.minute),
            @floatFromInt(st.second),
            @floatFromInt(st.milliseconds),
        );
    }

    fn utcToLocal(utc_ms: f64) f64 {
        if (!std.math.isFinite(utc_ms)) return nan;
        if (builtin.os.tag != .windows) return utc_ms;
        const c = decompose(utc_ms);
        const wy = equivWinYear(c.year);
        const in_st = toSystemTime(c, wy);
        var out_st: SystemTime = undefined;
        if (WinTz.SystemTimeToTzSpecificLocalTime(null, &in_st, &out_st) == 0) return utc_ms;
        const base_in = systemTimeToMs(in_st);
        const base_out = systemTimeToMs(out_st);
        return utc_ms + (base_out - base_in);
    }

    fn localToUtc(local_ms: f64) f64 {
        if (!std.math.isFinite(local_ms)) return nan;
        if (builtin.os.tag != .windows) return local_ms;
        const c = decompose(local_ms);
        const wy = equivWinYear(c.year);
        const in_st = toSystemTime(c, wy);
        var out_st: SystemTime = undefined;
        if (WinTz.TzSpecificLocalTimeToSystemTime(null, &in_st, &out_st) == 0) return local_ms;
        const base_in = systemTimeToMs(in_st);
        const base_out = systemTimeToMs(out_st);
        return local_ms + (base_out - base_in);
    }

    fn expandYear(y: f64) f64 {
        if (std.math.isFinite(y)) {
            const yi = @trunc(y);
            if (yi >= 0 and yi <= 99) return 1900.0 + yi;
        }

        return y;
    }

    fn dateFromArgs(args: []const V, is_utc: bool) f64 {
        const y = expandYear(NumberBuiltin.toNumber(Builtins.arg(args, 0)));
        const m = if (args.len > 1) NumberBuiltin.toNumber(args[1]) else 0.0;
        const d = if (args.len > 2) NumberBuiltin.toNumber(args[2]) else 1.0;
        const hr = if (args.len > 3) NumberBuiltin.toNumber(args[3]) else 0.0;
        const min = if (args.len > 4) NumberBuiltin.toNumber(args[4]) else 0.0;
        const sec = if (args.len > 5) NumberBuiltin.toNumber(args[5]) else 0.0;
        const ms = if (args.len > 6) NumberBuiltin.toNumber(args[6]) else 0.0;
        const combined = makeDay(y, m, d) * ms_per_day + makeTime(hr, min, sec, ms);
        return timeClip(if (is_utc) combined else localToUtc(combined));
    }

    fn dateNew(args: []const V) V {
        defer Builtins.release(args);

        if (args.len == 0) return Collection.makeDate(nowMs());
        if (args.len == 1) {
            const v = args[0];
            if (v.isCol() and v.asCol().kind == .date) {
                return Collection.makeDate(v.asCol().data.time_ms);
            }

            if (v.isStr()) return Collection.makeDate(DateParse.parseString(v.asStr().bytes));
            return Collection.makeDate(timeClip(NumberBuiltin.toNumber(v)));
        }

        return Collection.makeDate(dateFromArgs(args, false));
    }

    fn dateNow(args: []const V) V {
        defer Builtins.release(args);

        return num(nowMs());
    }

    fn dateUtc(args: []const V) V {
        defer Builtins.release(args);

        if (args.len == 0) return num(nan);
        return num(dateFromArgs(args, true));
    }

    fn dateParse(args: []const V) V {
        defer Builtins.release(args);

        var buf: [64]u8 = undefined;
        return num(DateParse.parseString(Builtins.asText(Builtins.arg(args, 0), &buf)));
    }

    fn formatIso(ms: f64) V {
        if (!std.math.isFinite(ms)) return Flow.throwError("RangeError", "Invalid time value");
        const c = decompose(ms);
        var buf: [48]u8 = undefined;
        const s = if (c.year >= 0 and c.year <= 9999)
            std.fmt.bufPrint(&buf, "{d:0>4}-{d:0>2}-{d:0>2}T{d:0>2}:{d:0>2}:{d:0>2}.{d:0>3}Z", .{
                @as(u32, @intCast(c.year)), c.month + 1, c.day, c.hour, c.minute, c.second, c.ms,
            }) catch unreachable
        else blk: {
            const sign: u8 = if (c.year < 0) '-' else '+';
            const abs_y: u64 = @abs(c.year);
            break :blk std.fmt.bufPrint(&buf, "{c}{d:0>6}-{d:0>2}-{d:0>2}T{d:0>2}:{d:0>2}:{d:0>2}.{d:0>3}Z", .{
                sign, abs_y, c.month + 1, c.day, c.hour, c.minute, c.second, c.ms,
            }) catch unreachable;
        };
        return String.adopt(allocator.dupe(u8, s) catch @panic("out of memory"));
    }

    fn formatUtc(ms: f64) V {
        if (!std.math.isFinite(ms)) return str("Invalid Date");
        const c = decompose(ms);
        const days = [_][]const u8{ "Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat" };
        const months = [_][]const u8{
            "Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec",
        };
        var buf: [48]u8 = undefined;
        const sign: []const u8 = if (c.year < 0) "-" else "";
        const abs_y: u64 = @abs(c.year);
        const s = std.fmt.bufPrint(&buf, "{s}, {d:0>2} {s} {s}{d:0>4} {d:0>2}:{d:0>2}:{d:0>2} GMT", .{
            days[c.dow], c.day, months[c.month], sign, abs_y, c.hour, c.minute, c.second,
        }) catch unreachable;
        return String.adopt(allocator.dupe(u8, s) catch @panic("out of memory"));
    }
    const LocalFmt = enum { full, date_only, time_only };

    fn formatLocalString(ms: f64, comptime mode: LocalFmt) V {
        if (!std.math.isFinite(ms)) return str("Invalid Date");
        const local_ms = utcToLocal(ms);
        const c = decompose(local_ms);
        const days = [_][]const u8{ "Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat" };
        const months = [_][]const u8{
            "Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec",
        };
        var buf: [64]u8 = undefined;
        const sign_y: []const u8 = if (c.year < 0) "-" else "";
        const abs_y: u64 = @abs(c.year);
        if (mode == .date_only) {
            const s = std.fmt.bufPrint(&buf, "{s} {s} {d:0>2} {s}{d:0>4}", .{
                days[c.dow], months[c.month], c.day, sign_y, abs_y,
            }) catch unreachable;
            return String.adopt(allocator.dupe(u8, s) catch @panic("out of memory"));
        }

        const off_min: i64 = @intFromFloat(@round((local_ms - ms) / 60_000.0));
        const off_sign: u8 = if (off_min >= 0) '+' else '-';
        const abs_off: u64 = @abs(off_min);
        const oh = abs_off / 60;
        const om = abs_off % 60;
        const s = if (mode == .time_only)
            std.fmt.bufPrint(&buf, "{d:0>2}:{d:0>2}:{d:0>2} GMT{c}{d:0>2}{d:0>2}", .{
                c.hour, c.minute, c.second, off_sign, oh, om,
            }) catch unreachable
        else
            std.fmt.bufPrint(&buf, "{s} {s} {d:0>2} {s}{d:0>4} " ++
                "{d:0>2}:{d:0>2}:{d:0>2} GMT{c}{d:0>2}{d:0>2}", .{
                days[c.dow], months[c.month], c.day,    sign_y,   abs_y,
                c.hour,      c.minute,        c.second, off_sign, oh,
                om,
            }) catch unreachable;
        return String.adopt(allocator.dupe(u8, s) catch @panic("out of memory"));
    }

    fn dateCall(args: []const V) V {
        defer Builtins.release(args);

        return formatLocalString(nowMs(), .full);
    }

    fn toJson(ms: f64) V {
        if (!std.math.isFinite(ms)) return V.nil;
        return formatIso(ms);
    }

    fn getComponent(comptime field: []const u8, ms: f64, is_utc: bool) V {
        if (!std.math.isFinite(ms)) return num(nan);
        const c = decompose(if (is_utc) ms else utcToLocal(ms));
        if (comptime eq(u8, field, "FullYear")) return num(@floatFromInt(c.year));
        if (comptime eq(u8, field, "Month")) return num(@floatFromInt(c.month));
        if (comptime eq(u8, field, "Date")) return num(@floatFromInt(c.day));
        if (comptime eq(u8, field, "Day")) return num(@floatFromInt(c.dow));
        if (comptime eq(u8, field, "Hours")) return num(@floatFromInt(c.hour));
        if (comptime eq(u8, field, "Minutes")) return num(@floatFromInt(c.minute));
        if (comptime eq(u8, field, "Seconds")) return num(@floatFromInt(c.second));
        if (comptime eq(u8, field, "Milliseconds")) return num(@floatFromInt(c.ms));
        unreachable;
    }

    fn setComponent(comptime field: []const u8, col: *Collection, args: []const V, is_utc: bool) V {
        if (!use_arc) fail("date mutation requires ARC");
        const allow_nan = comptime eq(u8, field, "FullYear");
        if (!std.math.isFinite(col.data.time_ms) and !allow_nan) {
            col.data.time_ms = nan;
            return num(nan);
        }

        const base_ms = if (std.math.isFinite(col.data.time_ms))
            (if (is_utc)
                col.data.time_ms
            else
                utcToLocal(col.data.time_ms))
        else
            0.0;
        const c = decompose(base_ms);
        var y: f64 = @floatFromInt(c.year);
        var mo: f64 = @floatFromInt(c.month);
        var da: f64 = @floatFromInt(c.day);
        var hr: f64 = @floatFromInt(c.hour);
        var mi: f64 = @floatFromInt(c.minute);
        var se: f64 = @floatFromInt(c.second);
        var ms: f64 = @floatFromInt(c.ms);
        const a0 = NumberBuiltin.toNumber(Builtins.arg(args, 0));
        if (comptime eq(u8, field, "FullYear")) {
            y = a0;
            if (args.len > 1) mo = NumberBuiltin.toNumber(args[1]);
            if (args.len > 2) da = NumberBuiltin.toNumber(args[2]);
        } else if (comptime eq(u8, field, "Month")) {
            mo = a0;
            if (args.len > 1) da = NumberBuiltin.toNumber(args[1]);
        } else if (comptime eq(u8, field, "Date")) {
            da = a0;
        } else if (comptime eq(u8, field, "Hours")) {
            hr = a0;
            if (args.len > 1) mi = NumberBuiltin.toNumber(args[1]);
            if (args.len > 2) se = NumberBuiltin.toNumber(args[2]);
            if (args.len > 3) ms = NumberBuiltin.toNumber(args[3]);
        } else if (comptime eq(u8, field, "Minutes")) {
            mi = a0;
            if (args.len > 1) se = NumberBuiltin.toNumber(args[1]);
            if (args.len > 2) ms = NumberBuiltin.toNumber(args[2]);
        } else if (comptime eq(u8, field, "Seconds")) {
            se = a0;
            if (args.len > 1) ms = NumberBuiltin.toNumber(args[1]);
        } else if (comptime eq(u8, field, "Milliseconds")) {
            ms = a0;
        }

        const combined = makeDay(y, mo, da) * ms_per_day + makeTime(hr, mi, se, ms);
        col.data.time_ms = timeClip(if (is_utc) combined else localToUtc(combined));
        return num(col.data.time_ms);
    }

    fn method(comptime name: []const u8, base: V, args: []const V) V {
        const col = base.asCol();
        if (comptime eq(u8, name, "getTime") or eq(u8, name, "valueOf")) {
            return num(col.data.time_ms);
        }

        if (comptime eq(u8, name, "setTime")) {
            if (!use_arc) fail("date mutation requires ARC");
            col.data.time_ms = timeClip(NumberBuiltin.toNumber(Builtins.arg(args, 0)));
            return num(col.data.time_ms);
        }

        if (comptime eq(u8, name, "toISOString")) return formatIso(col.data.time_ms);
        if (comptime eq(u8, name, "toUTCString")) return formatUtc(col.data.time_ms);
        if (comptime eq(u8, name, "toString")) {
            return formatLocalString(col.data.time_ms, .full);
        }

        if (comptime eq(u8, name, "toDateString")) {
            return formatLocalString(col.data.time_ms, .date_only);
        }

        if (comptime eq(u8, name, "toTimeString") or eq(u8, name, "toLocaleTimeString")) {
            return formatLocalString(col.data.time_ms, .time_only);
        }

        if (comptime eq(u8, name, "toLocaleString")) {
            return formatLocalString(col.data.time_ms, .full);
        }

        if (comptime eq(u8, name, "toLocaleDateString")) {
            return formatLocalString(col.data.time_ms, .date_only);
        }

        if (comptime eq(u8, name, "toJSON")) return toJson(col.data.time_ms);
        if (comptime eq(u8, name, "getTimezoneOffset")) {
            if (!std.math.isFinite(col.data.time_ms)) return num(nan);
            return num((col.data.time_ms - utcToLocal(col.data.time_ms)) / 60_000.0 + 0.0);
        }

        inline for (.{
            "FullYear", "Month", "Date", "Day", "Hours", "Minutes", "Seconds", "Milliseconds",
        }) |f| {
            if (comptime eq(u8, name, "getUTC" ++ f)) {
                return getComponent(f, col.data.time_ms, true);
            }

            if (comptime eq(u8, name, "get" ++ f)) {
                return getComponent(f, col.data.time_ms, false);
            }
        }

        inline for (.{ "FullYear", "Month", "Date", "Hours", "Minutes", "Seconds", "Milliseconds" }) |f| {
            if (comptime eq(u8, name, "setUTC" ++ f)) return setComponent(f, col, args, true);
            if (comptime eq(u8, name, "set" ++ f)) return setComponent(f, col, args, false);
        }

        fail("unsupported Date method");
    }

    pub const date_methods = [_][]const u8{
        "getTime",         "valueOf",            "getFullYear",        "getUTCFullYear",
        "getMonth",        "getUTCMonth",        "getDate",            "getUTCDate",
        "getDay",          "getUTCDay",          "getHours",           "getUTCHours",
        "getMinutes",      "getUTCMinutes",      "getSeconds",         "getUTCSeconds",
        "getMilliseconds", "getUTCMilliseconds", "getTimezoneOffset",  "setTime",
        "setFullYear",     "setUTCFullYear",     "setMonth",           "setUTCMonth",
        "setDate",         "setUTCDate",         "setHours",           "setUTCHours",
        "setMinutes",      "setUTCMinutes",      "setSeconds",         "setUTCSeconds",
        "setMilliseconds", "setUTCMilliseconds", "toISOString",        "toUTCString",
        "toJSON",          "toString",           "toDateString",       "toTimeString",
        "toLocaleString",  "toLocaleDateString", "toLocaleTimeString",
    };

    fn makeMethodThunk(comptime name: []const u8, comptime idx: usize) V {
        const S = struct {
            fn run(frame: Frame) V {
                defer Builtins.release(frame.args);
                if (!frame.receiver.isCol() or frame.receiver.asCol().kind != .date) {
                    return Flow.throwError("TypeError", "Date method called on incompatible receiver");
                }
                return DateBuiltin.method(name, frame.receiver, frame.args);
            }
        };
        return V.makeCall(.{ .code = S.run, .arity = 0, .named = @intCast(0x4441_0001 + idx), .env = null });
    }

    pub fn lookupMethodThunk(name: []const u8) ?V {
        inline for (date_methods, 0..) |m, idx| {
            if (eq(u8, name, m)) return makeMethodThunk(m, idx);
        }
        return null;
    }
};
