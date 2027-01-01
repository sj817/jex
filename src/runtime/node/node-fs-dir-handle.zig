// Native node:fs Dir and FileHandle wrappers (FsDirHandleMod).
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const feat = _zls.feat;
const BufferBuiltin = _zls.BufferBuiltin;
const Builtins = _zls.Builtins;
const Collection = _zls.Collection;
const Flow = _zls.Flow;
const FsFdTable = _zls.FsFdTable;
const FsHandleExtra = _zls.FsHandleExtra;
const NodeFs = _zls.NodeFs;
const NodeFs39 = _zls.NodeFs39;
const RtHelpers = _zls.RtHelpers;
const String = _zls.String;
const V = _zls.V;
const fail = _zls.fail;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var global_io: std.Io = undefined;
// @jex-zls:end

pub const FsDirHandleMod = struct {
    pub const FsDirObjImpl = struct {
        const eq = std.mem.eql;

        path: []u8,
        names: std.ArrayList([]u8) = .empty,
        kinds: std.ArrayList(std.Io.File.Kind) = .empty,
        cursor: usize = 0,
        closed: bool = false,

        fn deinit(self: *FsDirObjImpl) void {
            RtHelpers.freeBytes(allocator, self.path);

            for (self.names.items) |nm| allocator.free(nm);
            self.names.deinit(allocator);
            self.kinds.deinit(allocator);
            allocator.destroy(self);
        }

        fn opendirSync(args: []const V) V {
            defer Builtins.release(args);

            const path = NodeFs.requirePath(args, 0) orelse return .undef;
            var dir = std.Io.Dir.cwd().openDir(global_io, path, .{ .iterate = true }) catch |err|
                return NodeFs.throwFsError(err, "opendir", path);
            defer dir.close(global_io);
            const obj = allocator.create(FsDirObjImpl) catch @panic("out of memory");
            obj.* = .{ .path = RtHelpers.dupeBytes(allocator, path) };
            var it = dir.iterate();
            while (it.next(global_io) catch |err| {
                obj.deinit();
                return NodeFs.throwFsError(err, "scandir", path);
            }) |item| {
                obj.names.append(
                    allocator,
                    allocator.dupe(u8, item.name) catch @panic("out of memory"),
                ) catch @panic("out of memory");
                obj.kinds.append(allocator, item.kind) catch @panic("out of memory");
            }
            const col_v = Collection.makePtr(.fs_dir, "fs_dir", obj);
            if (comptime feat.symbol) FsHandleExtra.attachDirSymbols(col_v.asCol());
            return col_v;
        }

        fn fspOpendir(args: []const V) V {
            if (comptime !feat.async_rt) fail("Promise and async require async runtime");
            return NodeFs.wrapAsync(opendirSync(args));
        }

        fn getProperty(self: *FsDirObjImpl, name: []const u8) V {
            if (eq(u8, name, "path")) return RtHelpers.makeStr(self.path);
            const methods = [_][]const u8{ "readSync", "read", "closeSync", "close" };
            for (methods) |m| {
                if (eq(u8, name, m)) fail("fs.Dir methods require direct calls");
            }
            return .undef;
        }

        fn readSyncImpl(self: *FsDirObjImpl) V {
            if (self.closed) {
                return RtHelpers.throwCodeError("Error", "ERR_DIR_CLOSED", "Directory handle was closed");
            }
            if (self.cursor >= self.names.items.len) return V.nil;
            const idx = self.cursor;
            self.cursor += 1;
            const kind = self.kinds.items[idx];
            const m = NodeFs.makeKindMethods(kind);
            return Collection.make(
                false,
                &.{
                    str("\x00tag"),
                    str("FsDirent"),
                    str("name"),
                    RtHelpers.makeStr(self.names.items[idx]),
                    str("parentPath"),
                    RtHelpers.makeStr(self.path),
                    str("path"),
                    RtHelpers.makeStr(self.path),
                    str("isFile"),
                    m.is_file,
                    str("isDirectory"),
                    m.is_dir,
                    str("isSymbolicLink"),
                    m.is_link,
                    str("isBlockDevice"),
                    NodeFs.boolMethod(kind == .block_device),
                    str("isCharacterDevice"),
                    NodeFs.boolMethod(kind == .character_device),
                    str("isFIFO"),
                    NodeFs.boolMethod(kind == .named_pipe),
                    str("isSocket"),
                    NodeFs.boolMethod(kind == .unix_domain_socket),
                },
            );
        }

        fn method(comptime name: []const u8, base: V, args: []const V) V {
            _ = args;
            const self = base.asCol().data.fs_dir.?;
            if (comptime eq(u8, name, "readSync")) return readSyncImpl(self);
            if (comptime eq(u8, name, "closeSync")) {
                self.closed = true;
                return .undef;
            }
            if (comptime eq(u8, name, "read") or eq(u8, name, "close")) {
                if (comptime !feat.async_rt) fail("Promise and async require async runtime");
                if (comptime eq(u8, name, "read")) return NodeFs.wrapAsync(readSyncImpl(self));
                self.closed = true;
                return NodeFs.wrapAsync(.undef);
            }
            fail("unsupported fs.Dir method");
        }
    };

    pub const FsFileHandleObjImpl = struct {
        const eq = std.mem.eql;

        fd: i32,
        closed: bool = false,

        fn closeHandle(self: *FsFileHandleObjImpl) void {
            if (!self.closed) {
                _ = FsFdTable.closeFd(self.fd);
                self.closed = true;
            }
        }

        fn deinit(self: *FsFileHandleObjImpl) void {
            self.closeHandle();
            allocator.destroy(self);
        }

        fn fspOpen(args: []const V) V {
            if (comptime !feat.async_rt) fail("Promise and async require async runtime");
            defer Builtins.release(args);
            const path = NodeFs.requirePath(args, 0) orelse return NodeFs.wrapAsync(.undef);
            const fd = FsFdTable.openInternal(
                path,
                Builtins.arg(args, 1),
            ) orelse return NodeFs.wrapAsync(.undef);
            const obj = allocator.create(FsFileHandleObjImpl) catch @panic("out of memory");
            obj.* = .{ .fd = fd };
            const col_v = Collection.makePtr(.fs_handle, "fs_handle", obj);
            if (comptime feat.symbol) FsHandleExtra.attachHandleSymbols(col_v.asCol());
            return NodeFs.wrapAsync(col_v);
        }

        fn getProperty(self: *FsFileHandleObjImpl, name: []const u8) V {
            if (eq(u8, name, "fd")) {
                return num(@floatFromInt(if (self.closed) -1 else self.fd));
            }
            if (FsHandleExtra.isHandleMethodName(name)) {
                fail("FileHandle methods require direct calls");
            }
            return .undef;
        }

        fn readHandle(self: *FsFileHandleObjImpl, args: []const V) V {
            if (self.closed) return FsFdTable.throwEbadf("read");
            const a0 = Builtins.arg(args, 0);
            var owned_buf: ?V = null;
            defer if (owned_buf) |b| b.drop();
            var buf_v = a0;
            var a2 = Builtins.arg(args, 1);
            var a3 = Builtins.arg(args, 2);
            var a4 = Builtins.arg(args, 3);

            if (a0.isUndef() or (a0.isCol() and a0.asCol().kind == .object)) {
                if (a0.isCol()) {
                    buf_v = if (a0.asCol().lookup("buffer")) |s| s.* else .undef;
                    a2 = a0;
                    a3 = .undef;
                    a4 = .undef;
                }
                if (buf_v.isUndef()) {
                    if (comptime !feat.binary) {
                        return Flow.throwError("TypeError", "Buffer required");
                    }
                    const raw = allocator.alloc(u8, 16384) catch @panic("out of memory");
                    @memset(raw, 0);
                    owned_buf = BufferBuiltin.makeFromRaw(raw, true);
                    buf_v = owned_buf.?;
                }
            }
            const n = FsFdTable.readFd(self.fd, buf_v, a2, a3, a4) orelse return .undef;

            return Collection.make(
                false,
                &.{ str("bytesRead"), num(@floatFromInt(n)), str("buffer"), buf_v.read() },
            );
        }

        fn writeHandle(self: *FsFileHandleObjImpl, args: []const V) V {
            if (self.closed) return FsFdTable.throwEbadf("write");
            const data_v = Builtins.arg(args, 0);
            const n = FsFdTable.writeFd(
                self.fd,
                data_v,
                Builtins.arg(args, 1),
                Builtins.arg(args, 2),
                Builtins.arg(args, 3),
            ) orelse return .undef;
            return Collection.make(
                false,
                &.{ str("bytesWritten"), num(@floatFromInt(n)), str("buffer"), data_v.read() },
            );
        }

        fn readFileHandle(self: *FsFileHandleObjImpl, args: []const V) V {
            if (self.closed) return FsFdTable.throwEbadf("read");
            const ent = FsFdTable.getEntry(self.fd, "read", true, false) orelse return .undef;
            var enc_ok = true;
            const enc = FsFdTable.parseOptEnc(Builtins.arg(args, 0), &enc_ok);
            if (!enc_ok) return .undef;
            var out: std.ArrayList(u8) = .empty;
            defer out.deinit(allocator);
            var chunk: [8192]u8 = undefined;
            while (out.items.len < NodeFs.max_file_bytes) {
                const want = @min(chunk.len, NodeFs.max_file_bytes - out.items.len);
                const n = ent.file.readPositionalAll(
                    global_io,
                    chunk[0..want],
                    ent.pos,
                ) catch |err| return NodeFs.throwFsError(err, "read", "");
                if (n == 0) break;
                ent.pos += @as(u64, @intCast(n));
                out.appendSlice(allocator, chunk[0..n]) catch @panic("out of memory");
            }
            const bytes = out.toOwnedSlice(allocator) catch @panic("out of memory");
            if (comptime feat.binary) {
                if (enc) |e| {
                    defer allocator.free(bytes);
                    return BufferBuiltin.decodeBytes(bytes, e);
                }
                return BufferBuiltin.makeFromRaw(bytes, true);
            }
            return String.adopt(bytes);
        }

        fn writeFileHandle(self: *FsFileHandleObjImpl, args: []const V) V {
            if (self.closed) return FsFdTable.throwEbadf("write");
            const ent = FsFdTable.getEntry(self.fd, "write", false, true) orelse return .undef;
            const data_v = Builtins.arg(args, 0);
            if (FsFdTable.extractWritableBytes(data_v)) |raw| {
                _ = FsFdTable.writeBytesAt(ent, raw, null);
                return .undef;
            }
            if (data_v.isStr()) {
                _ = FsFdTable.writeStringAt(ent, data_v.asStr().bytes, Builtins.arg(args, 1), null);
                return .undef;
            }
            return Flow.throwError(
                "TypeError",
                "The \"data\" argument must be a string, Buffer, TypedArray, or DataView",
            );
        }

        fn method(comptime name: []const u8, base: V, args: []const V) V {
            if (comptime !feat.async_rt) fail("Promise and async require async runtime");
            const self = base.asCol().data.fs_handle.?;
            if (comptime eq(u8, name, "read")) return NodeFs.wrapAsync(readHandle(self, args));
            if (comptime eq(u8, name, "write")) return NodeFs.wrapAsync(writeHandle(self, args));
            if (comptime eq(u8, name, "readFile")) {
                return NodeFs.wrapAsync(readFileHandle(self, args));
            }
            if (comptime eq(u8, name, "writeFile")) {
                return NodeFs.wrapAsync(writeFileHandle(self, args));
            }
            if (comptime eq(u8, name, "stat")) {
                return NodeFs.wrapAsync(
                    if (self.closed)
                        FsFdTable.throwEbadf("fstat")
                    else
                        FsFdTable.fstatFd(
                            self.fd,
                            Builtins.arg(args, 0),
                        ),
                );
            }
            if (comptime eq(u8, name, "truncate")) {
                return NodeFs.wrapAsync(
                    if (self.closed)
                        FsFdTable.throwEbadf("ftruncate")
                    else
                        FsFdTable.ftruncateFd(
                            self.fd,
                            Builtins.arg(args, 0),
                        ),
                );
            }
            if (comptime eq(u8, name, "sync") or eq(u8, name, "datasync")) {
                return NodeFs.wrapAsync(
                    if (self.closed)
                        FsFdTable.throwEbadf("fsync")
                    else
                        FsFdTable.fsyncFd(self.fd),
                );
            }
            if (comptime eq(u8, name, "chmod")) {
                return NodeFs.wrapAsync(
                    if (self.closed)
                        FsFdTable.throwEbadf("fchmod")
                    else
                        NodeFs39.fchmodSync(&.{
                            num(@floatFromInt(self.fd)),
                            Builtins.arg(args, 0).read(),
                        }),
                );
            }
            if (comptime eq(u8, name, "chown")) {
                return NodeFs.wrapAsync(
                    if (self.closed)
                        FsFdTable.throwEbadf("fchown")
                    else
                        NodeFs39.fchownSync(&.{
                            num(@floatFromInt(self.fd)),
                            Builtins.arg(args, 0).read(),
                            Builtins.arg(args, 1).read(),
                        }),
                );
            }
            if (comptime eq(u8, name, "close")) {
                self.closeHandle();
                return NodeFs.wrapAsync(.undef);
            }
            return FsHandleExtra.handleMethod(name, base, self, args);
        }
    };
};
