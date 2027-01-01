// Native Date ISO-8601 and RFC-2822 parsing helpers.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const DateBuiltin = _zls.DateBuiltin;
const NumberBuiltin = _zls.NumberBuiltin;
// @jex-zls:end
pub const DateParse = struct {
    const nan = std.math.nan(f64);

    fn parseDigits(s: []const u8) ?i64 {
        if (s.len == 0) return null;
        var val: i64 = 0;
        for (s) |c| {
            if (c < '0' or c > '9') return null;
            val = val * 10 + (c - '0');
        }

        return val;
    }

    fn parseIso(s: []const u8) ?f64 {
        var i: usize = 0;
        var year: i64 = 0;
        if (s.len >= 7 and (s[0] == '+' or s[0] == '-')) {
            const digits = parseDigits(s[1..7]) orelse return null;
            if (s[0] == '-' and digits == 0) return null;
            year = if (s[0] == '-') -digits else digits;
            i = 7;
        } else if (s.len >= 4) {
            year = parseDigits(s[0..4]) orelse return null;
            i = 4;
        } else return null;

        var month: i64 = 1;
        var day: i64 = 1;
        if (i < s.len and s[i] == '-') {
            if (i + 3 > s.len) return null;
            month = parseDigits(s[i + 1 .. i + 3]) orelse return null;
            if (month < 1 or month > 12) return null;
            i += 3;
            if (i < s.len and s[i] == '-') {
                if (i + 3 > s.len) return null;
                day = parseDigits(s[i + 1 .. i + 3]) orelse return null;
                if (day < 1 or day > 31) return null;
                i += 3;
            }
        }

        if (i == s.len) {
            const d = DateBuiltin.makeDay(@floatFromInt(year), @floatFromInt(month - 1), @floatFromInt(day));
            return DateBuiltin.timeClip(d * DateBuiltin.ms_per_day);
        }

        if (s[i] != 'T' and s[i] != 't' and s[i] != ' ') return null;
        i += 1;
        if (i + 5 > s.len or s[i + 2] != ':') return null;
        const hour = parseDigits(s[i .. i + 2]) orelse return null;
        const minute = parseDigits(s[i + 3 .. i + 5]) orelse return null;
        i += 5;
        var second: i64 = 0;
        var ms: i64 = 0;
        if (i < s.len and s[i] == ':') {
            if (i + 3 > s.len) return null;
            second = parseDigits(s[i + 1 .. i + 3]) orelse return null;
            i += 3;
            if (i < s.len and s[i] == '.') {
                i += 1;
                const frac_start = i;
                var scale: i64 = 100;
                while (i < s.len and s[i] >= '0' and s[i] <= '9') : (i += 1) {
                    if (scale > 0) {
                        ms += (s[i] - '0') * scale;
                        scale = @divTrunc(scale, 10);
                    }
                }

                if (i == frac_start) return null;
            }
        }

        if (hour > 24 or minute > 59 or second > 59) return null;
        if (hour == 24 and (minute != 0 or second != 0 or ms != 0)) return null;

        var has_tz = false;
        var tz_offset_ms: f64 = 0;
        if (i < s.len) {
            if (s[i] == 'Z' or s[i] == 'z') {
                if (i + 1 != s.len) return null;
                has_tz = true;
            } else if (s[i] == '+' or s[i] == '-') {
                const sign: f64 = if (s[i] == '-') -1.0 else 1.0;
                const rest = s[i + 1 ..];
                const off = parseTzOffset(rest) orelse return null;
                tz_offset_ms = sign * off;
                has_tz = true;
            } else return null;
        }

        const day_num = DateBuiltin.makeDay(
            @floatFromInt(year),
            @floatFromInt(month - 1),
            @floatFromInt(day),
        );
        const time_num = DateBuiltin.makeTime(
            @floatFromInt(hour),
            @floatFromInt(minute),
            @floatFromInt(second),
            @floatFromInt(ms),
        );
        const combined = day_num * DateBuiltin.ms_per_day + time_num;
        if (has_tz) return DateBuiltin.timeClip(combined - tz_offset_ms);
        return DateBuiltin.timeClip(DateBuiltin.localToUtc(combined));
    }

    fn parseTzOffset(rest: []const u8) ?f64 {
        var hh: i64 = 0;
        var mm: i64 = 0;
        if (rest.len == 5 and rest[2] == ':') {
            hh = parseDigits(rest[0..2]) orelse return null;
            mm = parseDigits(rest[3..5]) orelse return null;
        } else if (rest.len == 4) {
            hh = parseDigits(rest[0..2]) orelse return null;
            mm = parseDigits(rest[2..4]) orelse return null;
        } else return null;
        if (hh > 23 or mm > 59) return null;
        return @as(f64, @floatFromInt(hh * 60 + mm)) * 60000.0;
    }

    fn parseMonthName(s: []const u8) ?i64 {
        const names = [
            _
        ][]const u8{ "Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec" };
        if (s.len < 3) return null;
        for (names, 0..) |name, idx| {
            if (std.ascii.eqlIgnoreCase(s[0..3], name)) return @intCast(idx);
        }

        return null;
    }

    // Parses RFC 2822 / Date.prototype.toUTCString() format:
    // e.g. "Thu, 01 Jan 1970 00:00:00 GMT" or "01 Jan 1970 00:00:00 +0800"
    fn parseRfc2822(s: []const u8) ?f64 {
        var slice = s;
        if (std.mem.indexOfScalar(u8, slice, ',')) |comma| {
            slice = std.mem.trimStart(u8, slice[comma + 1 ..], " \t");
        }

        var tok = std.mem.tokenizeAny(u8, slice, " \t");
        const day_s = tok.next() orelse return null;
        const mon_s = tok.next() orelse return null;
        const year_s = tok.next() orelse return null;
        const time_s = tok.next() orelse return null;
        const tz_s = tok.next();
        if (tok.next() != null) return null;

        const day = parseDigits(day_s) orelse return null;
        const month = parseMonthName(mon_s) orelse return null;
        const year_neg = year_s.len > 0 and year_s[0] == '-';
        const year_abs = parseDigits(if (year_neg)
            year_s[1..]
        else
            year_s) orelse return null;
        const year: i64 = if (year_neg) -year_abs else year_abs;

        if (time_s.len != 8 or time_s[2] != ':' or time_s[5] != ':') return null;
        const hour = parseDigits(time_s[0..2]) orelse return null;
        const minute = parseDigits(time_s[3..5]) orelse return null;
        const second = parseDigits(time_s[6..8]) orelse return null;
        if (day < 1 or day > 31 or hour > 23 or minute > 59 or second > 59) return null;

        const day_num = DateBuiltin.makeDay(@floatFromInt(year), @floatFromInt(month), @floatFromInt(day));
        const combined = day_num * DateBuiltin.ms_per_day + DateBuiltin.makeTime(
            @floatFromInt(hour),
            @floatFromInt(minute),
            @floatFromInt(second),
            0,
        );
        if (tz_s) |tz| {
            if (std.ascii.eqlIgnoreCase(
                tz,
                "GMT",
            ) or std.ascii.eqlIgnoreCase(tz, "UTC") or std.ascii.eqlIgnoreCase(tz, "Z"))
                return DateBuiltin.timeClip(combined);
            if (tz.len >= 5 and (tz[0] == '+' or tz[0] == '-')) {
                const sign: f64 = if (tz[0] == '-') -1.0 else 1.0;
                const off = parseTzOffset(tz[1..]) orelse return null;
                return DateBuiltin.timeClip(combined - sign * off);
            }

            return null;
        }

        return DateBuiltin.timeClip(DateBuiltin.localToUtc(combined));
    }

    fn parseString(raw: []const u8) f64 {
        const s = NumberBuiltin.trimUtf8(raw);
        if (s.len == 0) return nan;
        if (parseIso(s)) |ms| return ms;
        if (parseRfc2822(s)) |ms| return ms;
        return nan;
    }
};
