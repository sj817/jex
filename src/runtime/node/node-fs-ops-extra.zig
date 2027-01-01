// Native node:fs directory/mutation/realpath/async operations (NodeFsOpsExtra).
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const Builtins = _zls.Builtins;
const Collection = _zls.Collection;
const Flow = _zls.Flow;
const NodeFs = _zls.NodeFs;
const Pack = _zls.Pack;
const PromiseBuiltin = _zls.PromiseBuiltin;
const String = _zls.String;
const V = _zls.V;
const fail = _zls.fail;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var global_io: std.Io = undefined;
var pending: ?V = null;
// @jex-zls:end

pub const NodeFsOpsExtra = struct {
    const boolMethod = NodeFs.boolMethod;
    const makeKindMethods = NodeFs.makeKindMethods;
    const optBool = NodeFs.optBool;
    const requirePath = NodeFs.requirePath;
    const throwFsError = NodeFs.throwFsError;

    pub fn readdirSync(args: []const V) V {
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

    pub fn mkdirSync(args: []const V) V {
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

    pub fn unlinkSync(args: []const V) V {
        defer Builtins.release(args);
        const path = requirePath(args, 0) orelse return .undef;
        std.Io.Dir.cwd().deleteFile(global_io, path) catch |err|
            return throwFsError(err, "unlink", path);
        return .undef;
    }

    pub fn rmdirSync(args: []const V) V {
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

    pub fn rmSync(args: []const V) V {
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
                const msg = std.fmt.allocPrint(
                    allocator,
                    "Path is a directory: rm returned EISDIR (is a directory) {s}",
                    .{path},
                ) catch @panic("out of memory");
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

    pub fn renameSync(args: []const V) V {
        defer Builtins.release(args);
        const old_p = requirePath(args, 0) orelse return .undef;
        const new_p = requirePath(args, 1) orelse return .undef;
        const d = std.Io.Dir.cwd();
        d.rename(old_p, d, new_p, global_io) catch |err|
            return throwFsError(err, "rename", old_p);
        return .undef;
    }

    pub fn copyFileSync(args: []const V) V {
        defer Builtins.release(args);
        const src = requirePath(args, 0) orelse return .undef;
        const dst = requirePath(args, 1) orelse return .undef;
        const d = std.Io.Dir.cwd();
        d.copyFile(src, d, dst, global_io, .{}) catch |err|
            return throwFsError(err, "copyfile", src);
        return .undef;
    }

    pub fn realpathSync(args: []const V) V {
        defer Builtins.release(args);
        const path = requirePath(args, 0) orelse return .undef;
        var buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
        const n = std.Io.Dir.cwd().realPathFile(global_io, path, &buf) catch |err|
            return throwFsError(err, "realpath", path);
        return String.adopt(allocator.dupe(u8, buf[0..n]) catch @panic("out of memory"));
    }

    pub fn wrapAsync(result: V) V {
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
