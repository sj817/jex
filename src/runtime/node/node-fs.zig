// Native node:fs and node:fs/promises built-in implementation.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const feat = _zls.feat;
const BigIntBuiltin = _zls.BigIntBuiltin;
const BigIntObj = _zls.BigIntObj;
const BufferBuiltin = _zls.BufferBuiltin;
const BufferEncoding = _zls.BufferEncoding;
const Builtins = _zls.Builtins;
const Collection = _zls.Collection;
const Flow = _zls.Flow;
const Frame = _zls.Frame;
const NodePath = _zls.NodePath;
const Pack = _zls.Pack;
const PromiseBuiltin = _zls.PromiseBuiltin;
const RtHelpers = _zls.RtHelpers;
const String = _zls.String;
const V = _zls.V;
const boolean = _zls.boolean;
const fail = _zls.fail;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var global_io: std.Io = undefined;
var pending: ?V = null;
// @jex-zls:end
pub const NodeFs = struct {
    const builtin = @import("builtin");
    const eq = std.mem.eql;
    const max_file_bytes: usize = 64 * 1024 * 1024;
    fn errCode(err: anyerror) []const u8 {
        return switch (err) {
            error.FileNotFound => "ENOENT",
            error.PathAlreadyExists => "EEXIST",
            error.IsDir => "EISDIR",
            error.NotDir => "ENOTDIR",
            error.DirNotEmpty => "ENOTEMPTY",
            error.AccessDenied, error.PermissionDenied => "EACCES",
            else => "EIO",
        };
    }
    fn throwFsError(err: anyerror, op: []const u8, path: []const u8) V {
        const code = errCode(err);
        const desc: []const u8 = switch (err) {
            error.FileNotFound => "no such file or directory, ",
            error.PathAlreadyExists => "file already exists, ",
            error.IsDir => "illegal operation on a directory, ",
            error.NotDir => "not a directory, ",
            error.DirNotEmpty => "directory not empty, ",
            error.AccessDenied, error.PermissionDenied => "permission denied, ",
            else => "",
        };
        const resolved: ?[]u8 = if (comptime builtin.os.tag == .windows and @hasDecl(NodePath, "isAbsSlice") and @hasDecl(NodePath, "resolveSlice")) blk: {
            if (path.len > 0 and !NodePath.isAbsSlice(path, true)) break :blk NodePath.resolveSlice(&.{path}, true);
            break :blk null;
        } else null;
        defer if (resolved) |res| allocator.free(res);
        const display_path = resolved orelse path;
        const msg = std.fmt.allocPrint(allocator, "{s}: {s}{s} '{s}'", .{ code, desc, op, display_path }) catch @panic("out of memory");
        const value = Collection.make(false, &.{
            str("name"),    str("Error"),
            str("message"), String.adopt(msg),
            str("code"),    str(code),
            str("path"),    String.adopt(allocator.dupe(u8, display_path) catch @panic("out of memory")),
        });
        value.asCol().is_error = true;
        pending = value;
        return .undef;
    }
    fn requirePath(args: []const V, idx: usize) ?[]const u8 {
        const v = Builtins.arg(args, idx);
        if (!v.isStr()) {
            _ = Flow.throwError("TypeError", "The \"path\" argument must be of type string");
            return null;
        }
        return v.asStr().bytes;
    }
    fn optEncoding(opt: V) ?BufferEncoding {
        if (opt.isUndef() or opt.isNil()) return null;
        if (opt.isStr()) return BufferBuiltin.parseEncoding(opt);
        if (opt.isCol() and opt.asCol().kind == .object) {
            if (opt.asCol().lookup("encoding")) |slot| {
                if (!slot.*.isUndef() and !slot.*.isNil()) return BufferBuiltin.parseEncoding(slot.*);
            }
        }
        return null;
    }
    fn optBool(opt: V, key: []const u8) bool {
        if (!opt.isCol() or opt.asCol().kind != .object) return false;
        const slot = opt.asCol().lookup(key) orelse return false;
        return slot.truthy();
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
        return .{ .callable = .{ .code = if (v) retTrue else retFalse, .arity = 0, .named = 0, .env = null } };
    }
    fn boolThunk(frame: Frame) V {
        defer frame.releaseExtra(0);
        return frame.env[0].read();
    }
    fn makeKindMethods(kind: std.Io.File.Kind) struct { is_file: V, is_dir: V, is_link: V } {
        return .{
            .is_file = boolMethod(kind == .file),
            .is_dir = boolMethod(kind == .directory),
            .is_link = boolMethod(kind == .sym_link),
        };
    }
    const StatOpts = struct {
        throw_if_no_entry: bool = true,
        want_bigint: bool = false,
    };
    fn parseStatOpts(opt: V) ?StatOpts {
        var res: StatOpts = .{};
        if (opt.isUndef() or opt.isNil()) return res;
        if (!opt.isCol() or opt.asCol().kind != .object) {
            _ = RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"options\" argument must be of type object");
            return null;
        }
        if (opt.asCol().lookup("throwIfNoEntry")) |sl| if (!sl.*.isUndef()) {
            res.throw_if_no_entry = sl.truthy();
        };
        if (opt.asCol().lookup("bigint")) |sl| if (!sl.*.isUndef()) {
            res.want_bigint = sl.truthy();
        };
        return res;
    }
    fn encodeInput(data: V, opt: V) ?struct { bytes: []const u8, owned: ?[]u8 } {
        if (data.isCol() and data.asCol().kind == .bytes) {
            return .{ .bytes = data.asCol().data.bytes.?.slice(), .owned = null };
        }
        if (data.isStr()) {
            const enc = optEncoding(opt) orelse .utf8;
            if (enc == .utf8) return .{ .bytes = data.asStr().bytes, .owned = null };
            const raw = BufferBuiltin.encodeString(data.asStr().bytes, enc);
            return .{ .bytes = raw, .owned = raw };
        }
        _ = Flow.throwError("TypeError", "The \"data\" argument must be a string, Buffer, or Uint8Array");
        return null;
    }
    fn readFileUtf8Fast(path: []const u8) V {
        if (comptime use_arc) {
            const file = std.Io.Dir.cwd().openFile(global_io, path, .{}) catch |err| return throwFsError(err, "open", path);
            defer file.close(global_io);
            const st = file.stat(global_io) catch |err| return throwFsError(err, "fstat", path);
            if (st.kind == .directory) return throwFsError(error.IsDir, "read", path);
            if (st.kind == .file and st.size > 0 and st.size <= max_file_bytes) {
                const size: usize = @intCast(st.size);
                const mem = String.allocInline(size);
                const n = file.readPositionalAll(global_io, mem.dst, 0) catch |err| {
                    (V{ .str = .{ .bytes = mem.dst, .owner = mem.owner } }).drop();
                    return throwFsError(err, "read", path);
                };
                if (n == size) {
                    const hdr: *String.Header = @ptrFromInt(mem.owner & ~@as(usize, 1));
                    if (Builtins.isAscii(mem.dst)) {
                        hdr.alloc_len = size | (@as(usize, 1) << String.len_shift);
                        return .{ .str = .{ .bytes = mem.dst, .owner = mem.owner } };
                    }
                    if (std.unicode.utf8ValidateSlice(mem.dst)) {
                        hdr.alloc_len = size | (@as(usize, 2) << String.len_shift);
                        return .{ .str = .{ .bytes = mem.dst, .owner = mem.owner } };
                    }
                }
                const out = BufferBuiltin.decodeBytes(mem.dst[0..n], .utf8);
                (V{ .str = .{ .bytes = mem.dst, .owner = mem.owner } }).drop();
                return out;
            }
        }
        const bytes = std.Io.Dir.cwd().readFileAlloc(global_io, path, allocator, .limited(max_file_bytes)) catch |err| return throwFsError(err, "open", path);
        defer allocator.free(bytes);
        return if (bytes.len == 0) str("") else BufferBuiltin.decodeBytes(bytes, .utf8);
    }
    fn readFileSync(args: []const V) V {
        defer Builtins.release(args);
        const path = requirePath(args, 0) orelse return .undef;
        const opt = Builtins.arg(args, 1);
        const has_enc_opt = opt.isStr() or (opt.isCol() and opt.asCol().kind == .object and blk: {
            const slot = opt.asCol().lookup("encoding") orelse break :blk false;
            break :blk !slot.*.isUndef() and !slot.*.isNil();
        });
        const enc = optEncoding(opt);
        if (has_enc_opt and enc == null) return Flow.throwError("TypeError", "Unknown encoding");
        if (enc) |e| {
            if (e == .utf8) return readFileUtf8Fast(path);
            const bytes = std.Io.Dir.cwd().readFileAlloc(global_io, path, allocator, .limited(max_file_bytes)) catch |err| return throwFsError(err, "open", path);
            defer allocator.free(bytes);
            return BufferBuiltin.decodeBytes(bytes, e);
        }
        const bytes = std.Io.Dir.cwd().readFileAlloc(global_io, path, allocator, .limited(max_file_bytes)) catch |err| return throwFsError(err, "open", path);
        return BufferBuiltin.makeFromRaw(bytes, true);
    }
    fn writeFileSync(args: []const V) V {
        defer Builtins.release(args);
        const path = requirePath(args, 0) orelse return .undef;
        const opt = Builtins.arg(args, 2);
        const enc_in = encodeInput(Builtins.arg(args, 1), opt) orelse return .undef;
        defer if (enc_in.owned) |o| allocator.free(o);
        const flag: []const u8 = if (opt.isCol() and opt.asCol().kind == .object) blk: {
            const sl = opt.asCol().lookup("flag") orelse break :blk "w";
            break :blk if (sl.*.isStr()) sl.asStr().bytes else "w";
        } else "w";
        const excl_w = eq(u8, flag, "wx") or eq(u8, flag, "wx+") or eq(u8, flag, "xw") or eq(u8, flag, "xw+");
        if (excl_w or eq(u8, flag, "ax") or eq(u8, flag, "ax+") or eq(u8, flag, "xa") or eq(u8, flag, "xa+")) {
            const file = std.Io.Dir.cwd().createFile(global_io, path, .{ .exclusive = true, .truncate = excl_w }) catch |err| return throwFsError(err, "open", path);
            defer file.close(global_io);
            file.writePositionalAll(global_io, enc_in.bytes, 0) catch |err| return throwFsError(err, "write", path);
            return .undef;
        }
        if (eq(u8, flag, "a") or eq(u8, flag, "a+")) return appendBytes(path, enc_in.bytes);
        std.Io.Dir.cwd().writeFile(global_io, .{ .sub_path = path, .data = enc_in.bytes }) catch |err| return throwFsError(err, "open", path);
        return .undef;
    }
    fn appendBytes(path: []const u8, data: []const u8) V {
        const file = std.Io.Dir.cwd().createFile(global_io, path, .{ .read = true, .truncate = false }) catch |err| return throwFsError(err, "open", path);
        defer file.close(global_io);
        const len = file.length(global_io) catch |err| return throwFsError(err, "stat", path);
        file.writePositionalAll(global_io, data, len) catch |err| return throwFsError(err, "write", path);
        return .undef;
    }
    fn appendFileSync(args: []const V) V {
        defer Builtins.release(args);
        const path = requirePath(args, 0) orelse return .undef;
        const enc_in = encodeInput(Builtins.arg(args, 1), Builtins.arg(args, 2)) orelse return .undef;
        defer if (enc_in.owned) |o| allocator.free(o);
        return appendBytes(path, enc_in.bytes);
    }
    fn existsSync(args: []const V) V {
        defer Builtins.release(args);
        const v = Builtins.arg(args, 0);
        if (!v.isStr()) return boolean(false);
        std.Io.Dir.cwd().access(global_io, v.asStr().bytes, .{}) catch return boolean(false);
        return boolean(true);
    }
    fn accessSync(args: []const V) V {
        defer Builtins.release(args);
        const path = requirePath(args, 0) orelse return .undef;
        std.Io.Dir.cwd().access(global_io, path, .{}) catch |err|
            return throwFsError(err, "access", path);
        return .undef;
    }
    fn statDateMs(receiver: V) f64 {
        if (receiver.isCol()) if (receiver.asCol().lookup("\x00ms")) |sl| if (sl.*.isNum()) return sl.asNum();
        return std.math.nan(f64);
    }
    fn statDateNumThunk(frame: Frame) V {
        defer Builtins.release(frame.args);
        return num(statDateMs(frame.receiver));
    }
    fn decomposeUtcMs(ms: f64) struct { year: i64, month: u8, day: u8, dow: u8, hour: u8, minute: u8, second: u8, millis: u16 } {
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
        const months = [_][]const u8{ "Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec" };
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
            break :blk std.fmt.bufPrint(&buf, "{c}{d:0>6}-{d:0>2}-{d:0>2}T{d:0>2}:{d:0>2}:{d:0>2}.{d:0>3}Z", .{
                sign, @abs(c.year), c.month + 1, c.day, c.hour, c.minute, c.second, c.millis,
            }) catch unreachable;
        };
        return String.adopt(allocator.dupe(u8, s) catch @panic("out of memory"));
    }
    fn makeStatDate(ms: f64) V {
        if (comptime feat.date) return Collection.makeDate(ms);
        return Collection.make(false, &.{
            str("\x00tag"),     str("Date"),
            str("\x00ms"),      num(ms),
            str("getTime"),     .{ .callable = .{ .code = statDateNumThunk, .arity = 0, .named = 0, .env = null } },
            str("valueOf"),     .{ .callable = .{ .code = statDateNumThunk, .arity = 0, .named = 0, .env = null } },
            str("toUTCString"), .{ .callable = .{ .code = statDateUtcThunk, .arity = 0, .named = 0, .env = null } },
            str("toISOString"), .{ .callable = .{ .code = statDateIsoThunk, .arity = 0, .named = 0, .env = null } },
        });
    }
    fn computeMode(st: std.Io.File.Stat) u64 {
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
            const perm: u64 = if (st.kind == .directory) (if (ro) 0o555 else 0o777) else (if (ro) 0o444 else 0o666);
            return type_bits | perm;
        } else {
            const raw: u64 = @intCast(@intFromEnum(st.permissions));
            return if ((raw & 0o170000) != 0) raw else (type_bits | (raw & 0o7777));
        }
    }
    fn buildNormalStats(st: std.Io.File.Stat) V {
        const mtime_ms: f64 = @floatFromInt(st.mtime.toMilliseconds());
        const ctime_ms: f64 = @floatFromInt(st.ctime.toMilliseconds());
        const atime_ms: f64 = if (st.atime) |at| @floatFromInt(at.toMilliseconds()) else mtime_ms;
        const blocks: u64 = if (st.kind == .file and st.size > 0) (st.size + 511) / 512 else 0;
        const mtime_d = makeStatDate(mtime_ms);
        const atime_d = if (atime_ms == mtime_ms) mtime_d.read() else makeStatDate(atime_ms);
        const ctime_d = if (ctime_ms == mtime_ms) mtime_d.read() else makeStatDate(ctime_ms);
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
    fn buildBigIntStats(st: std.Io.File.Stat) V {
        if (comptime !feat.bigint) {
            fail("BigInt stats require BigInt runtime");
        } else {
            const mtime_ns: i128 = st.mtime.nanoseconds;
            const ctime_ns: i128 = st.ctime.nanoseconds;
            const atime_ns: i128 = if (st.atime) |at| at.nanoseconds else mtime_ns;
            const mtime_ms_i = st.mtime.toMilliseconds();
            const ctime_ms_i = st.ctime.toMilliseconds();
            const atime_ms_i = if (st.atime) |at| at.toMilliseconds() else mtime_ms_i;
            const mtime_ms: f64 = @floatFromInt(mtime_ms_i);
            const ctime_ms: f64 = @floatFromInt(ctime_ms_i);
            const atime_ms: f64 = @floatFromInt(atime_ms_i);
            const blocks: u64 = if (st.kind == .file and st.size > 0) (st.size + 511) / 512 else 0;
            const zero = BigIntBuiltin.fromU64V(0);
            defer zero.drop();
            const mtime_ms_bi = BigIntBuiltin.fromI64V(mtime_ms_i);
            const atime_ms_bi = if (atime_ms_i == mtime_ms_i) mtime_ms_bi.read() else BigIntBuiltin.fromI64V(atime_ms_i);
            const ctime_ms_bi = if (ctime_ms_i == mtime_ms_i) mtime_ms_bi.read() else BigIntBuiltin.fromI64V(ctime_ms_i);
            const mtime_ns_bi = BigIntBuiltin.make(BigIntObj.fromI128(mtime_ns));
            const atime_ns_bi = if (atime_ns == mtime_ns) mtime_ns_bi.read() else BigIntBuiltin.make(BigIntObj.fromI128(atime_ns));
            const ctime_ns_bi = if (ctime_ns == mtime_ns) mtime_ns_bi.read() else BigIntBuiltin.make(BigIntObj.fromI128(ctime_ns));
            const mtime_d = makeStatDate(mtime_ms);
            const atime_d = if (atime_ms == mtime_ms) mtime_d.read() else makeStatDate(atime_ms);
            const ctime_d = if (ctime_ms == mtime_ms) mtime_d.read() else makeStatDate(ctime_ms);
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
                str("blocks"),            if (blocks == 0) zero.read() else BigIntBuiltin.fromU64V(blocks),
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
    fn buildStats(st: std.Io.File.Stat, want_bigint: bool) V {
        return if (want_bigint) buildBigIntStats(st) else buildNormalStats(st);
    }
    fn statPath(args: []const V, comptime follow: bool, comptime op: []const u8) V {
        defer Builtins.release(args);
        const path = requirePath(args, 0) orelse return .undef;
        const opts = parseStatOpts(Builtins.arg(args, 1)) orelse return .undef;
        const st = std.Io.Dir.cwd().statFile(global_io, path, .{ .follow_symlinks = follow }) catch |err| {
            if (!opts.throw_if_no_entry and (err == error.FileNotFound or err == error.NotDir)) return .undef;
            return throwFsError(err, op, path);
        };
        return buildStats(st, opts.want_bigint);
    }
    fn statSync(args: []const V) V {
        return statPath(args, true, "stat");
    }
    fn lstatSync(args: []const V) V {
        return statPath(args, false, "lstat");
    }
    fn readdirSync(args: []const V) V {
        defer Builtins.release(args);
        const path = requirePath(args, 0) orelse return .undef;
        const with_types = optBool(Builtins.arg(args, 1), "withFileTypes");
        var dir = std.Io.Dir.cwd().openDir(global_io, path, .{ .iterate = true }) catch |err|
            return throwFsError(err, "scandir", path);
        defer dir.close(global_io);
        var pack: Pack = .{};
        defer pack.free();
        var it = dir.iterate();
        while (it.next(global_io) catch |err| {
            Builtins.release(pack.values.items);
            return throwFsError(err, "scandir", path);
        }) |item| {
            const name_v = String.adopt(allocator.dupe(u8, item.name) catch @panic("out of memory"));
            if (!with_types) {
                pack.add(name_v);
            } else {
                const m = makeKindMethods(item.kind);
                pack.add(Collection.make(false, &.{
                    str("\x00tag"),           str("FsDirent"),
                    str("name"),              name_v,
                    str("isFile"),            m.is_file,
                    str("isDirectory"),       m.is_dir,
                    str("isSymbolicLink"),    m.is_link,
                    str("isBlockDevice"),     boolMethod(item.kind == .block_device),
                    str("isCharacterDevice"), boolMethod(item.kind == .character_device),
                    str("isFIFO"),            boolMethod(item.kind == .named_pipe),
                    str("isSocket"),          boolMethod(item.kind == .unix_domain_socket),
                }));
            }
        }
        return Collection.make(true, pack.values.items);
    }
    fn mkdirSync(args: []const V) V {
        defer Builtins.release(args);
        const path = requirePath(args, 0) orelse return .undef;
        const rec = optBool(Builtins.arg(args, 1), "recursive");
        if (rec) {
            std.Io.Dir.cwd().createDirPath(global_io, path) catch |err|
                return throwFsError(err, "mkdir", path);
        } else {
            std.Io.Dir.cwd().createDir(global_io, path, .default_dir) catch |err|
                return throwFsError(err, "mkdir", path);
        }
        return .undef;
    }
    fn unlinkSync(args: []const V) V {
        defer Builtins.release(args);
        const path = requirePath(args, 0) orelse return .undef;
        std.Io.Dir.cwd().deleteFile(global_io, path) catch |err|
            return throwFsError(err, "unlink", path);
        return .undef;
    }
    fn rmdirSync(args: []const V) V {
        defer Builtins.release(args);
        const path = requirePath(args, 0) orelse return .undef;
        const rec = optBool(Builtins.arg(args, 1), "recursive");
        if (rec) {
            std.Io.Dir.cwd().deleteTree(global_io, path) catch |err|
                return throwFsError(err, "rmdir", path);
        } else {
            std.Io.Dir.cwd().deleteDir(global_io, path) catch |err|
                return throwFsError(err, "rmdir", path);
        }
        return .undef;
    }
    fn rmSync(args: []const V) V {
        defer Builtins.release(args);
        const path = requirePath(args, 0) orelse return .undef;
        const opt = Builtins.arg(args, 1);
        const rec = optBool(opt, "recursive");
        const force = optBool(opt, "force");
        const st = std.Io.Dir.cwd().statFile(global_io, path, .{}) catch |err| {
            if (force and err == error.FileNotFound) return .undef;
            return throwFsError(err, "rm", path);
        };
        if (st.kind == .directory) {
            if (!rec) {
                const msg = std.fmt.allocPrint(allocator, "Path is a directory: rm returned EISDIR (is a directory) {s}", .{path}) catch @panic("out of memory");
                const value = Collection.make(false, &.{
                    str("name"),    str("Error"),
                    str("message"), String.adopt(msg),
                    str("code"),    str("ERR_FS_EISDIR"),
                    str("path"),    String.adopt(allocator.dupe(u8, path) catch @panic("out of memory")),
                });
                value.asCol().is_error = true;
                pending = value;
                return .undef;
            }
            std.Io.Dir.cwd().deleteTree(global_io, path) catch |err|
                return throwFsError(err, "rm", path);
        } else {
            std.Io.Dir.cwd().deleteFile(global_io, path) catch |err|
                return throwFsError(err, "rm", path);
        }
        return .undef;
    }
    fn renameSync(args: []const V) V {
        defer Builtins.release(args);
        const old_p = requirePath(args, 0) orelse return .undef;
        const new_p = requirePath(args, 1) orelse return .undef;
        const d = std.Io.Dir.cwd();
        d.rename(old_p, d, new_p, global_io) catch |err|
            return throwFsError(err, "rename", old_p);
        return .undef;
    }
    fn copyFileSync(args: []const V) V {
        defer Builtins.release(args);
        const src = requirePath(args, 0) orelse return .undef;
        const dst = requirePath(args, 1) orelse return .undef;
        const d = std.Io.Dir.cwd();
        d.copyFile(src, d, dst, global_io, .{}) catch |err|
            return throwFsError(err, "copyfile", src);
        return .undef;
    }
    fn realpathSync(args: []const V) V {
        defer Builtins.release(args);
        const path = requirePath(args, 0) orelse return .undef;
        var buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
        const n = std.Io.Dir.cwd().realPathFile(global_io, path, &buf) catch |err|
            return throwFsError(err, "realpath", path);
        return String.adopt(allocator.dupe(u8, buf[0..n]) catch @panic("out of memory"));
    }
    fn wrapAsync(result: V) V {
        if (!use_arc) {
            result.drop();
            fail("Promise and async require ARC");
        }
        const p = Collection.makePromise();
        if (pending != null) {
            result.drop();
            PromiseBuiltin.rejectPromise(p.asCol(), Flow.caught());
        } else {
            PromiseBuiltin.resolvePromise(p.asCol(), result);
        }
        return p;
    }
};
