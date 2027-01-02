// Native node:fs and node:fs/promises built-in implementation.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const BufferBuiltin = _zls.BufferBuiltin;
const BufferEncoding = _zls.BufferEncoding;
const Builtins = _zls.Builtins;
const Collection = _zls.Collection;
const EmbedVfs = _zls.EmbedVfs;
const Flow = _zls.Flow;
const Frame = _zls.Frame;
const NodeFsOps = _zls.NodeFsOps;
const NodePath = _zls.NodePath;
const RtHelpers = _zls.RtHelpers;
const String = _zls.String;
const V = _zls.V;
const boolean = _zls.boolean;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var global_io: std.Io = undefined;
var pending: ?V = null;
// @jex-zls:end

pub const NodeFs = struct {
    pub const builtin = @import("builtin");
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

    pub fn throwFsError(err: anyerror, op: []const u8, path: []const u8) V {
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
        const resolved: ?[]u8 = if (comptime builtin.os.tag == .windows and
            @hasDecl(NodePath, "isAbsSlice") and @hasDecl(NodePath, "resolveSlice"))
        blk: {
            if (path.len > 0 and !NodePath.isAbsSlice(path, true)) {
                break :blk NodePath.resolveSlice(&.{path}, true);
            }
            break :blk null;
        } else null;

        defer if (resolved) |res| allocator.free(res);
        const display_path = resolved orelse path;
        const msg = std.fmt.allocPrint(
            allocator,
            "{s}: {s}{s} '{s}'",
            .{ code, desc, op, display_path },
        ) catch @panic("out of memory");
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

    pub fn requirePath(args: []const V, idx: usize) ?[]const u8 {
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
                if (!slot.*.isUndef() and !slot.*.isNil()) {
                    return BufferBuiltin.parseEncoding(slot.*);
                }
            }
        }
        return null;
    }

    pub fn optBool(opt: V, key: []const u8) bool {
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

    pub fn boolMethod(v: bool) V {
        const code: *const fn (Frame) V = if (v) retTrue else retFalse;
        return V.makeCall(.{ .code = code, .arity = 0, .named = 0, .env = null });
    }

    fn boolThunk(frame: Frame) V {
        defer frame.releaseExtra(0);
        return frame.env[0].read();
    }

    pub fn makeKindMethods(kind: std.Io.File.Kind) struct { is_file: V, is_dir: V, is_link: V } {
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

    pub fn parseStatOpts(opt: V) ?StatOpts {
        var res: StatOpts = .{};
        if (opt.isUndef() or opt.isNil()) return res;
        if (!opt.isCol() or opt.asCol().kind != .object) {
            _ = RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"options\" argument must be of type object",
            );
            return null;
        }
        if (opt.asCol().lookup("throwIfNoEntry")) |sl| {
            if (!sl.*.isUndef()) {
                res.throw_if_no_entry = sl.truthy();
            }
        }
        if (opt.asCol().lookup("bigint")) |sl| {
            if (!sl.*.isUndef()) {
                res.want_bigint = sl.truthy();
            }
        }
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
        if (EmbedVfs.lookupFile(path)) |embedded| {
            return str(embedded);
        }
        if (comptime use_arc) {
            const file = std.Io.Dir.cwd().openFile(
                global_io,
                path,
                .{},
            ) catch |err| return throwFsError(err, "open", path);
            defer file.close(global_io);
            const st = file.stat(global_io) catch |err| return throwFsError(err, "fstat", path);
            if (st.kind == .directory) return throwFsError(error.IsDir, "read", path);
            if (st.kind == .file and st.size > 0 and st.size <= max_file_bytes) {
                const size: usize = @intCast(st.size);
                const mem = String.allocInline(size);
                const n = file.readPositionalAll(global_io, mem.dst, 0) catch |err| {
                    String.dropInline(mem);
                    return throwFsError(err, "read", path);
                };
                if (n == size) {
                    if (Builtins.isAscii(mem.dst)) return String.finishInline(mem, size, 1);
                    if (std.unicode.utf8ValidateSlice(mem.dst)) {
                        return String.finishInline(mem, size, 2);
                    }
                }
                const out = BufferBuiltin.decodeBytes(mem.dst[0..n], .utf8);
                String.dropInline(mem);
                return out;
            }
        }
        const bytes = std.Io.Dir.cwd().readFileAlloc(
            global_io,
            path,
            allocator,
            .limited(max_file_bytes),
        ) catch |err| return throwFsError(err, "open", path);

        defer allocator.free(bytes);
        if (bytes.len == 0) {
            return str("");
        }
        return BufferBuiltin.decodeBytes(bytes, .utf8);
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
        if (has_enc_opt and enc == null) {
            return Flow.throwError("TypeError", "Unknown encoding");
        }
        if (enc) |e| {
            if (e == .utf8) return readFileUtf8Fast(path);
            if (EmbedVfs.lookupFile(path)) |embedded| {
                return BufferBuiltin.decodeBytes(embedded, e);
            }
            const bytes = std.Io.Dir.cwd().readFileAlloc(
                global_io,
                path,
                allocator,
                .limited(max_file_bytes),
            ) catch |err| return throwFsError(err, "open", path);
            defer allocator.free(bytes);
            return BufferBuiltin.decodeBytes(bytes, e);
        }
        if (EmbedVfs.lookupFile(path)) |embedded| {
            const owned = allocator.dupe(u8, embedded) catch @panic("out of memory");
            return BufferBuiltin.makeFromRaw(owned, true);
        }
        const bytes = std.Io.Dir.cwd().readFileAlloc(
            global_io,
            path,
            allocator,
            .limited(max_file_bytes),
        ) catch |err| return throwFsError(err, "open", path);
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
        if (excl_w or eq(u8, flag, "ax") or eq(u8, flag, "ax+") or
            eq(u8, flag, "xa") or eq(u8, flag, "xa+"))
        {
            const file = std.Io.Dir.cwd().createFile(
                global_io,
                path,
                .{ .exclusive = true, .truncate = excl_w },
            ) catch |err| return throwFsError(err, "open", path);
            defer file.close(global_io);
            file.writePositionalAll(
                global_io,
                enc_in.bytes,
                0,
            ) catch |err| return throwFsError(err, "write", path);
            return .undef;
        }
        if (eq(u8, flag, "a") or eq(u8, flag, "a+")) return appendBytes(path, enc_in.bytes);
        std.Io.Dir.cwd().writeFile(
            global_io,
            .{ .sub_path = path, .data = enc_in.bytes },
        ) catch |err| return throwFsError(err, "open", path);
        return .undef;
    }

    fn appendBytes(path: []const u8, data: []const u8) V {
        const file = std.Io.Dir.cwd().createFile(
            global_io,
            path,
            .{ .read = true, .truncate = false },
        ) catch |err| return throwFsError(err, "open", path);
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
        if (EmbedVfs.exists(v.asStr().bytes)) return boolean(true);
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

    const statDateMs = NodeFsOps.statDateMs;
    const statDateNumThunk = NodeFsOps.statDateNumThunk;
    const decomposeUtcMs = NodeFsOps.decomposeUtcMs;
    const statDateUtcThunk = NodeFsOps.statDateUtcThunk;
    const statDateIsoThunk = NodeFsOps.statDateIsoThunk;
    const makeStatDate = NodeFsOps.makeStatDate;
    const computeMode = NodeFsOps.computeMode;
    const buildNormalStats = NodeFsOps.buildNormalStats;
    const buildBigIntStats = NodeFsOps.buildBigIntStats;
    const buildStats = NodeFsOps.buildStats;
    const statPath = NodeFsOps.statPath;
    const statSync = NodeFsOps.statSync;
    const lstatSync = NodeFsOps.lstatSync;
    const readdirSync = NodeFsOps.readdirSync;
    const mkdirSync = NodeFsOps.mkdirSync;
    const unlinkSync = NodeFsOps.unlinkSync;
    const rmdirSync = NodeFsOps.rmdirSync;
    const rmSync = NodeFsOps.rmSync;
    const renameSync = NodeFsOps.renameSync;
    const copyFileSync = NodeFsOps.copyFileSync;
    const realpathSync = NodeFsOps.realpathSync;
    const wrapAsync = NodeFsOps.wrapAsync;
};
