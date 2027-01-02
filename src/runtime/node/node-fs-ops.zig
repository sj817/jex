// Native node:fs stat/dir/path operations (NodeFsOps).
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const feat = _zls.feat;
const BigIntBuiltin = _zls.BigIntBuiltin;
const BigIntObj = _zls.BigIntObj;
const Builtins = _zls.Builtins;
const Collection = _zls.Collection;
const EmbedVfs = _zls.EmbedVfs;
const Flow = _zls.Flow;
const Frame = _zls.Frame;
const NodeFs = _zls.NodeFs;
const NodeFsOpsExtra = _zls.NodeFsOpsExtra;
const String = _zls.String;
const V = _zls.V;
const fail = _zls.fail;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var global_io: std.Io = undefined;
// @jex-zls:end

pub const NodeFsOps = struct {
    const boolMethod = NodeFs.boolMethod;

    const builtin = NodeFs.builtin;

    const makeKindMethods = NodeFs.makeKindMethods;

    const optBool = NodeFs.optBool;

    const parseStatOpts = NodeFs.parseStatOpts;

    const requirePath = NodeFs.requirePath;

    const throwFsError = NodeFs.throwFsError;

    pub fn statDateMs(receiver: V) f64 {
        if (receiver.isCol()) {
            if (receiver.asCol().lookup("\x00ms")) |sl| {
                if (sl.*.isNum()) {
                    return sl.asNum();
                }
            }
        }

        return std.math.nan(f64);
    }

    pub fn statDateNumThunk(frame: Frame) V {
        defer Builtins.release(frame.args);

        return num(statDateMs(frame.receiver));
    }

    pub const UtcParts = struct {
        year: i64,
        month: u8,
        day: u8,
        dow: u8,
        hour: u8,
        minute: u8,
        second: u8,
        millis: u16,
    };

    pub fn decomposeUtcMs(ms: f64) UtcParts {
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

    pub fn statDateUtcThunk(frame: Frame) V {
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

    pub fn statDateIsoThunk(frame: Frame) V {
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

    pub fn makeStatDate(ms: f64) V {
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

    pub fn computeMode(st: std.Io.File.Stat) u64 {
        const type_bits: u64 = switch (st.kind) {
            .file => 0o100000,
            .directory => 0o040000,
            .sym_link => 0o120000,
            .named_pipe => 0o010000,
            .character_device => 0o020000,
            .block_device => 0o060000,
            .unix_domain_socket => 0o140000,
            else => 0,
        };
        if (comptime builtin.os.tag == .windows) {
            const ro = (@intFromEnum(st.permissions) & 0x1) != 0;
            const perm: u64 = if_blk_1: {
                if (st.kind == .directory) {
                    break :if_blk_1 if (ro) 0o555 else 0o777;
                }
                break :if_blk_1 if (ro) 0o444 else 0o666;
            };
            return type_bits | perm;
        } else {
            const raw: u64 = @intCast(@intFromEnum(st.permissions));
            if ((raw & 0o170000) != 0) {
                return raw;
            }
            return type_bits | (raw & 0o7777);
        }
    }

    pub fn buildNormalStats(st: std.Io.File.Stat) V {
        const mtime_ms: f64 = @floatFromInt(st.mtime.toMilliseconds());
        const ctime_ms: f64 = @floatFromInt(st.ctime.toMilliseconds());
        const atime_ms: f64 = if (st.atime) |at|
            @floatFromInt(at.toMilliseconds())
        else
            mtime_ms;
        const blocks: u64 = if (st.kind == .file and st.size > 0)
            (st.size + 511) / 512
        else
            0;
        const mtime_d = makeStatDate(mtime_ms);
        const atime_d = if_blk_2: {
            if (atime_ms == mtime_ms) {
                break :if_blk_2 mtime_d.read();
            }
            break :if_blk_2 makeStatDate(atime_ms);
        };
        const ctime_d = if_blk_3: {
            if (ctime_ms == mtime_ms) {
                break :if_blk_3 mtime_d.read();
            }
            break :if_blk_3 makeStatDate(ctime_ms);
        };
        return Collection.make(false, &.{
            str("\x00tag"),           str("FsStats"),
            str("dev"),               num(0),
            str("mode"),              num(@floatFromInt(computeMode(st))),
            str("nlink"),             num(@floatFromInt(st.nlink)),
            str("uid"),               num(0),
            str("gid"),               num(0),
            str("rdev"),              num(0),
            str("blksize"),           num(@floatFromInt(st.block_size)),
            str("ino"),               num(@floatFromInt(st.inode)),
            str("size"),              num(@floatFromInt(st.size)),
            str("blocks"),            num(@floatFromInt(blocks)),
            str("atimeMs"),           num(atime_ms),
            str("mtimeMs"),           num(mtime_ms),
            str("ctimeMs"),           num(ctime_ms),
            str("birthtimeMs"),       num(ctime_ms),
            str("atime"),             atime_d,
            str("mtime"),             mtime_d,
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

    pub fn buildBigIntStats(st: std.Io.File.Stat) V {
        if (comptime !feat.bigint) {
            fail("BigInt stats require BigInt runtime");
        } else {
            const mtime_ns: i128 = st.mtime.nanoseconds;
            const ctime_ns: i128 = st.ctime.nanoseconds;
            const atime_ns: i128 = if (st.atime) |at| at.nanoseconds else mtime_ns;
            const mtime_ms_i = st.mtime.toMilliseconds();
            const ctime_ms_i = st.ctime.toMilliseconds();
            const atime_ms_i = if (st.atime) |at|
                at.toMilliseconds()
            else
                mtime_ms_i;
            const mtime_ms: f64 = @floatFromInt(mtime_ms_i);
            const ctime_ms: f64 = @floatFromInt(ctime_ms_i);
            const atime_ms: f64 = @floatFromInt(atime_ms_i);
            const blocks: u64 = if (st.kind == .file and st.size > 0)
                (st.size + 511) / 512
            else
                0;
            const zero = BigIntBuiltin.fromU64V(0);
            defer zero.drop();
            const mtime_ms_bi = BigIntBuiltin.fromI64V(mtime_ms_i);
            const atime_ms_bi = if_blk_4: {
                if (atime_ms_i == mtime_ms_i) {
                    break :if_blk_4 mtime_ms_bi.read();
                }
                break :if_blk_4 BigIntBuiltin.fromI64V(atime_ms_i);
            };
            const ctime_ms_bi = if_blk_5: {
                if (ctime_ms_i == mtime_ms_i) {
                    break :if_blk_5 mtime_ms_bi.read();
                }
                break :if_blk_5 BigIntBuiltin.fromI64V(ctime_ms_i);
            };
            const mtime_ns_bi = BigIntBuiltin.make(BigIntObj.fromI128(mtime_ns));
            const atime_ns_bi = if_blk_6: {
                if (atime_ns == mtime_ns) {
                    break :if_blk_6 mtime_ns_bi.read();
                }
                break :if_blk_6 BigIntBuiltin.make(BigIntObj.fromI128(atime_ns));
            };
            const ctime_ns_bi = if_blk_7: {
                if (ctime_ns == mtime_ns) {
                    break :if_blk_7 mtime_ns_bi.read();
                }
                break :if_blk_7 BigIntBuiltin.make(BigIntObj.fromI128(ctime_ns));
            };
            const mtime_d = makeStatDate(mtime_ms);
            const atime_d = if_blk_8: {
                if (atime_ms == mtime_ms) {
                    break :if_blk_8 mtime_d.read();
                }
                break :if_blk_8 makeStatDate(atime_ms);
            };
            const ctime_d = if_blk_9: {
                if (ctime_ms == mtime_ms) {
                    break :if_blk_9 mtime_d.read();
                }
                break :if_blk_9 makeStatDate(ctime_ms);
            };
            return Collection.make(false, &.{
                str("\x00tag"),           str("FsStats"),
                str("dev"),               zero.read(),
                str("mode"),              BigIntBuiltin.fromU64V(computeMode(st)),
                str("nlink"),             BigIntBuiltin.fromU64V(@intCast(st.nlink)),
                str("uid"),               zero.read(),
                str("gid"),               zero.read(),
                str("rdev"),              zero.read(),
                str("blksize"),           BigIntBuiltin.fromU64V(@intCast(st.block_size)),
                str("ino"),               BigIntBuiltin.fromU64V(@intCast(st.inode)),
                str("size"),              BigIntBuiltin.fromU64V(st.size),
                str("blocks"),
                if (blocks == 0)
                    zero.read()
                else
                    BigIntBuiltin.fromU64V(blocks),
                str("atimeMs"),           atime_ms_bi,
                str("mtimeMs"),           mtime_ms_bi,
                str("ctimeMs"),           ctime_ms_bi,
                str("birthtimeMs"),       ctime_ms_bi.read(),
                str("atimeNs"),           atime_ns_bi,
                str("mtimeNs"),           mtime_ns_bi,
                str("ctimeNs"),           ctime_ns_bi,
                str("birthtimeNs"),       ctime_ns_bi.read(),
                str("atime"),             atime_d,
                str("mtime"),             mtime_d,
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
    }

    pub fn buildStats(st: std.Io.File.Stat, want_bigint: bool) V {
        if (want_bigint) {
            return buildBigIntStats(st);
        }
        return buildNormalStats(st);
    }

    pub fn statPath(args: []const V, comptime follow: bool, comptime op: []const u8) V {
        defer Builtins.release(args);
        const path = requirePath(args, 0) orelse return .undef;
        const opts = parseStatOpts(Builtins.arg(args, 1)) orelse return .undef;
        if (EmbedVfs.lookupFile(path)) |embedded| {
            const v_st = std.Io.File.Stat{
                .inode = 0,
                .nlink = 1,
                .size = embedded.len,
                .permissions = @enumFromInt(0o444),
                .kind = .file,
                .atime = null,
                .mtime = .{ .nanoseconds = 0 },
                .ctime = .{ .nanoseconds = 0 },
                .block_size = 4096,
            };
            return buildStats(v_st, opts.want_bigint);
        }
        if (EmbedVfs.isDirectory(path)) {
            const d_st = std.Io.File.Stat{
                .inode = 0,
                .nlink = 1,
                .size = 0,
                .permissions = @enumFromInt(0o555),
                .kind = .directory,
                .atime = null,
                .mtime = .{ .nanoseconds = 0 },
                .ctime = .{ .nanoseconds = 0 },
                .block_size = 4096,
            };
            return buildStats(d_st, opts.want_bigint);
        }
        const st = std.Io.Dir.cwd().statFile(global_io, path, .{ .follow_symlinks = follow }) catch |err| {
            if (!opts.throw_if_no_entry and (err == error.FileNotFound or err == error.NotDir)) {
                return .undef;
            }
            return throwFsError(err, op, path);
        };
        return buildStats(st, opts.want_bigint);
    }

    pub fn statSync(args: []const V) V {
        return statPath(args, true, "stat");
    }

    pub fn lstatSync(args: []const V) V {
        return statPath(args, false, "lstat");
    }

    pub const readdirSync = NodeFsOpsExtra.readdirSync;
    pub const mkdirSync = NodeFsOpsExtra.mkdirSync;
    pub const unlinkSync = NodeFsOpsExtra.unlinkSync;
    pub const rmdirSync = NodeFsOpsExtra.rmdirSync;
    pub const rmSync = NodeFsOpsExtra.rmSync;
    pub const renameSync = NodeFsOpsExtra.renameSync;
    pub const copyFileSync = NodeFsOpsExtra.copyFileSync;
    pub const realpathSync = NodeFsOpsExtra.realpathSync;
    pub const wrapAsync = NodeFsOpsExtra.wrapAsync;
};
