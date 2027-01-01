// Native node:fs callback Stats object builders (NodeFsCbStats).
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const feat = _zls.feat;
const Builtins = _zls.Builtins;
const Collection = _zls.Collection;
const Flow = _zls.Flow;
const Frame = _zls.Frame;
const String = _zls.String;
const V = _zls.V;
const boolean = _zls.boolean;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
// @jex-zls:end

pub const NodeFsCbStats = struct {
    fn statDateMs(receiver: V) f64 {
        if (receiver.isCol()) {
            if (receiver.asCol().lookup("\x00ms")) |sl| {
                if (sl.*.isNum()) {
                    return sl.asNum();
                }
            }
        }

        return std.math.nan(f64);
    }

    fn statDateNumThunk(frame: Frame) V {
        defer Builtins.release(frame.args);

        return num(statDateMs(frame.receiver));
    }

    const UtcParts = struct {
        year: i64,
        month: u8,
        day: u8,
        dow: u8,
        hour: u8,
        minute: u8,
        second: u8,
        millis: u16,
    };

    fn decomposeUtcMs(ms: f64) UtcParts {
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
        return .{
            .year = y + @intFromBool(m1 <= 2),
            .month = m1 - 1,
            .day = d,
            .dow = @intCast(@mod(day_num + 4, 7)),
            .hour = @intCast(tod / 3_600_000),
            .minute = @intCast((tod / 60_000) % 60),
            .second = @intCast((tod / 1_000) % 60),
            .millis = @intCast(tod % 1_000),
        };
    }

    fn statDateUtcThunk(frame: Frame) V {
        defer Builtins.release(frame.args);
        const ms = statDateMs(frame.receiver);
        if (!std.math.isFinite(ms)) return str("Invalid Date");
        const c = decomposeUtcMs(ms);
        const days = [_][]const u8{ "Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat" };
        const months = [_][]const u8{
            "Jan", "Feb", "Mar", "Apr", "May", "Jun",
            "Jul", "Aug", "Sep", "Oct", "Nov", "Dec",
        };
        var buf: [48]u8 = undefined;
        const sign: []const u8 = if (c.year < 0) "-" else "";
        const s = std.fmt.bufPrint(&buf, "{s}, {d:0>2} {s} {s}{d:0>4} {d:0>2}:{d:0>2}:{d:0>2} GMT", .{
            days[c.dow], c.day, months[c.month], sign, @abs(c.year), c.hour, c.minute, c.second,
        }) catch unreachable;
        return String.adopt(allocator.dupe(u8, s) catch @panic("out of memory"));
    }

    fn statDateIsoThunk(frame: Frame) V {
        defer Builtins.release(frame.args);
        const ms = statDateMs(frame.receiver);
        if (!std.math.isFinite(ms)) return Flow.throwError("RangeError", "Invalid time value");
        const c = decomposeUtcMs(ms);
        var buf: [48]u8 = undefined;
        const s = if (c.year >= 0 and c.year <= 9999)
            std.fmt.bufPrint(&buf, "{d:0>4}-{d:0>2}-{d:0>2}T{d:0>2}:{d:0>2}:{d:0>2}.{d:0>3}Z", .{
                @as(u32, @intCast(c.year)), c.month + 1, c.day, c.hour, c.minute, c.second, c.millis,
            }) catch unreachable
        else blk: {
            const sign: u8 = if (c.year < 0) '-' else '+';
            break :blk std.fmt.bufPrint(&buf, "{c}{d:0>6}-{d:0>2}-{d:0>2}T{d:0>2}:{d:0>2}:{d:0>2}" ++
                ".{d:0>3}Z", .{
                sign, @abs(c.year), c.month + 1, c.day, c.hour, c.minute, c.second, c.millis,
            }) catch unreachable;
        };
        return String.adopt(allocator.dupe(u8, s) catch @panic("out of memory"));
    }

    fn retTrue(frame: Frame) V {
        defer Builtins.release(frame.args);
        return boolean(true);
    }

    fn retFalse(frame: Frame) V {
        defer Builtins.release(frame.args);
        return boolean(false);
    }

    fn boolMethod(v: bool) V {
        const code: *const fn (Frame) V = if (v) retTrue else retFalse;
        return V.makeCall(.{ .code = code, .arity = 0, .named = 0, .env = null });
    }

    fn makeStatDate(ms: f64) V {
        if (comptime feat.date) return Collection.makeDate(ms);
        return Collection.make(false, &.{
            str("\x00tag"),     str("Date"),
            str("\x00ms"),      num(ms),
            str("getTime"),
            V.makeCall(.{
                .code = statDateNumThunk,
                .arity = 0,
                .named = 0,
                .env = null,
            }),
            str("valueOf"),
            V.makeCall(.{
                .code = statDateNumThunk,
                .arity = 0,
                .named = 0,
                .env = null,
            }),
            str("toUTCString"),
            V.makeCall(.{
                .code = statDateUtcThunk,
                .arity = 0,
                .named = 0,
                .env = null,
            }),
            str("toISOString"),
            V.makeCall(.{
                .code = statDateIsoThunk,
                .arity = 0,
                .named = 0,
                .env = null,
            }),
        });
    }

    fn buildStatsObj(st: std.Io.File.Stat) V {
        const mtime_ms: f64 = @floatFromInt(st.mtime.toMilliseconds());
        const ctime_ms: f64 = @floatFromInt(st.ctime.toMilliseconds());
        const atime_ms: f64 = if (st.atime) |at|
            @floatFromInt(at.toMilliseconds())
        else
            mtime_ms;
        const mtime_d = makeStatDate(mtime_ms);
        const atime_d = if_blk_1: {
            if (atime_ms == mtime_ms) {
                break :if_blk_1 mtime_d.read();
            }
            break :if_blk_1 makeStatDate(atime_ms);
        };
        const ctime_d = if_blk_2: {
            if (ctime_ms == mtime_ms) {
                break :if_blk_2 mtime_d.read();
            }
            break :if_blk_2 makeStatDate(ctime_ms);
        };
        return Collection.make(false, &.{
            str("\x00tag"),           str("FsStats"),
            str("size"),              num(@floatFromInt(st.size)),
            str("ino"),               num(@floatFromInt(st.inode)),
            str("nlink"),             num(@floatFromInt(st.nlink)),
            str("blksize"),           num(@floatFromInt(st.block_size)),
            str("mtimeMs"),           num(mtime_ms),
            str("atimeMs"),           num(atime_ms),
            str("ctimeMs"),           num(ctime_ms),
            str("birthtimeMs"),       num(ctime_ms),
            str("mtime"),             mtime_d,
            str("atime"),             atime_d,
            str("ctime"),             ctime_d,
            str("birthtime"),         ctime_d.read(),
            str("isFile"),            boolMethod(st.kind == .file),
            str("isDirectory"),       boolMethod(st.kind == .directory),
            str("isSymbolicLink"),    boolMethod(st.kind == .sym_link),
            str("isBlockDevice"),     boolMethod(st.kind == .block_device),
            str("isCharacterDevice"), boolMethod(st.kind == .character_device),
            str("isFIFO"),            boolMethod(st.kind == .named_pipe),
            str("isSocket"),          boolMethod(st.kind == .unix_domain_socket),
        });
    }
};
