// Native node:fs and node:fs/promises built-in implementation.
const NodeFs = struct {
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
        const msg = std.fmt.allocPrint(allocator, "{s}: {s} '{s}'", .{ code, op, path }) catch @panic("out of memory");
        const value = Collection.make(false, &.{
            str("name"),    str("Error"),
            str("message"), String.adopt(msg),
            str("code"),    str(code),
            str("path"),    String.adopt(allocator.dupe(u8, path) catch @panic("out of memory")),
        });
        value.collection.is_error = true;
        pending = value;
        return .undef;
    }

    fn requirePath(args: []const V, idx: usize) ?[]const u8 {
        const v = Builtins.arg(args, idx);
        if (v != .str) {
            _ = Flow.throwError("TypeError", "The \"path\" argument must be of type string");
            return null;
        }
        return v.str.bytes;
    }

    fn optEncoding(opt: V) ?BufferEncoding {
        if (opt == .undef or opt == .nil) return null;
        if (opt == .str) return BufferBuiltin.parseEncoding(opt);
        if (opt == .collection and opt.collection.kind == .object) {
            if (opt.collection.lookup("encoding")) |slot| {
                if (slot.* != .undef and slot.* != .nil) return BufferBuiltin.parseEncoding(slot.*);
            }
        }
        return null;
    }

    fn optBool(opt: V, key: []const u8) bool {
        if (opt != .collection or opt.collection.kind != .object) return false;
        const slot = opt.collection.lookup(key) orelse return false;
        return slot.truthy();
    }

    fn boolThunk(frame: Frame) V {
        defer frame.releaseExtra(0);
        return frame.env[0].read();
    }

    fn makeKindMethods(kind: std.Io.File.Kind) struct { is_file: V, is_dir: V, is_link: V } {
        return .{
            .is_file = Callable.make(boolThunk, 0, 0, &.{boolean(kind == .file)}),
            .is_dir = Callable.make(boolThunk, 0, 0, &.{boolean(kind == .directory)}),
            .is_link = Callable.make(boolThunk, 0, 0, &.{boolean(kind == .sym_link)}),
        };
    }

    fn encodeInput(data: V, opt: V) ?struct { bytes: []const u8, owned: ?[]u8 } {
        if (data == .collection and data.collection.kind == .bytes) {
            return .{ .bytes = data.collection.bytes.?.slice(), .owned = null };
        }
        if (data == .str) {
            const enc = optEncoding(opt) orelse .utf8;
            if (enc == .utf8) return .{ .bytes = data.str.bytes, .owned = null };
            const raw = BufferBuiltin.encodeString(data.str.bytes, enc);
            return .{ .bytes = raw, .owned = raw };
        }
        _ = Flow.throwError("TypeError", "The \"data\" argument must be a string, Buffer, or Uint8Array");
        return null;
    }

    fn readFileSync(args: []const V) V {
        defer Builtins.release(args);
        const path = requirePath(args, 0) orelse return .undef;
        const opt = Builtins.arg(args, 1);
        const has_enc_opt = opt == .str or (opt == .collection and opt.collection.kind == .object and blk: {
            const slot = opt.collection.lookup("encoding") orelse break :blk false;
            break :blk slot.* != .undef and slot.* != .nil;
        });
        const enc = optEncoding(opt);
        if (has_enc_opt and enc == null) return Flow.throwError("TypeError", "Unknown encoding");
        const bytes = std.Io.Dir.cwd().readFileAlloc(global_io, path, allocator, .limited(max_file_bytes)) catch |err|
            return throwFsError(err, "open", path);
        if (enc) |e| {
            defer allocator.free(bytes);
            return BufferBuiltin.decodeBytes(bytes, e);
        }
        return BufferBuiltin.makeFromRaw(bytes, true);
    }

    fn writeFileSync(args: []const V) V {
        defer Builtins.release(args);
        const path = requirePath(args, 0) orelse return .undef;
        const enc_in = encodeInput(Builtins.arg(args, 1), Builtins.arg(args, 2)) orelse return .undef;
        defer if (enc_in.owned) |o| allocator.free(o);
        std.Io.Dir.cwd().writeFile(global_io, .{ .sub_path = path, .data = enc_in.bytes }) catch |err|
            return throwFsError(err, "open", path);
        return .undef;
    }

    fn appendFileSync(args: []const V) V {
        defer Builtins.release(args);
        const path = requirePath(args, 0) orelse return .undef;
        const enc_in = encodeInput(Builtins.arg(args, 1), Builtins.arg(args, 2)) orelse return .undef;
        defer if (enc_in.owned) |o| allocator.free(o);
        const file = std.Io.Dir.cwd().createFile(global_io, path, .{ .read = true, .truncate = false }) catch |err|
            return throwFsError(err, "open", path);
        defer file.close(global_io);
        const len = file.length(global_io) catch |err| return throwFsError(err, "stat", path);
        file.writePositionalAll(global_io, enc_in.bytes, len) catch |err|
            return throwFsError(err, "write", path);
        return .undef;
    }

    fn existsSync(args: []const V) V {
        defer Builtins.release(args);
        const v = Builtins.arg(args, 0);
        if (v != .str) return boolean(false);
        std.Io.Dir.cwd().access(global_io, v.str.bytes, .{}) catch return boolean(false);
        return boolean(true);
    }

    fn accessSync(args: []const V) V {
        defer Builtins.release(args);
        const path = requirePath(args, 0) orelse return .undef;
        std.Io.Dir.cwd().access(global_io, path, .{}) catch |err|
            return throwFsError(err, "access", path);
        return .undef;
    }

    fn statSync(args: []const V) V {
        defer Builtins.release(args);
        const path = requirePath(args, 0) orelse return .undef;
        const st = std.Io.Dir.cwd().statFile(global_io, path, .{}) catch |err|
            return throwFsError(err, "stat", path);
        const m = makeKindMethods(st.kind);
        const mtime_ms: f64 = @floatFromInt(st.mtime.toMilliseconds());
        const ctime_ms: f64 = @floatFromInt(st.ctime.toMilliseconds());
        const atime_ms: f64 = if (st.atime) |at| @floatFromInt(at.toMilliseconds()) else mtime_ms;
        return Collection.make(false, &.{
            str("\x00tag"),        str("FsStats"),
            str("size"),           num(@floatFromInt(st.size)),
            str("mtimeMs"),        num(mtime_ms),
            str("atimeMs"),        num(atime_ms),
            str("ctimeMs"),        num(ctime_ms),
            str("isFile"),         m.is_file,
            str("isDirectory"),    m.is_dir,
            str("isSymbolicLink"), m.is_link,
        });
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
                    str("\x00tag"),        str("FsDirent"),
                    str("name"),           name_v,
                    str("isFile"),         m.is_file,
                    str("isDirectory"),    m.is_dir,
                    str("isSymbolicLink"), m.is_link,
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
                value.collection.is_error = true;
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
            PromiseBuiltin.rejectPromise(p.collection, Flow.caught());
        } else {
            PromiseBuiltin.resolvePromise(p.collection, result);
        }
        return p;
    }
};
