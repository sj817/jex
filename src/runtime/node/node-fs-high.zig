// High-level native node:fs operations: cpSync, globSync, linkSync, and statfsSync.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const Builtins = _zls.Builtins;
const Callable = _zls.Callable;
const Collection = _zls.Collection;
const NodeFs = _zls.NodeFs;
const NodeFsHighGlob = _zls.NodeFsHighGlob;
const NodePath = _zls.NodePath;
const RtHelpers = _zls.RtHelpers;
const V = _zls.V;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var global_io: std.Io = undefined;
var pending: ?V = null;
// @jex-zls:end

pub const NodeFsHigh = struct {
    const builtin = @import("builtin");

    const eq = std.mem.eql;

    const WinFsHigh = if (builtin.os.tag == .windows) struct {
        extern "kernel32" fn GetLastError() callconv(.winapi) u32;
        extern "kernel32" fn CreateHardLinkW(
            lpFileName: [*:0]const u16,
            lpExistingFileName: [*:0]const u16,
            lpSecurityAttributes: ?*anyopaque,
        ) callconv(.winapi) i32;
        extern "kernel32" fn GetDiskFreeSpaceExW(
            lpDirectoryName: [*:0]const u16,
            lpFreeBytesAvailableToCaller: *u64,
            lpTotalNumberOfBytes: *u64,
            lpTotalNumberOfFreeBytes: *u64,
        ) callconv(.winapi) i32;
        extern "kernel32" fn GetDiskFreeSpaceW(
            lpRootPathName: [*:0]const u16,
            lpSectorsPerCluster: *u32,
            lpBytesPerSector: *u32,
            lpNumberOfFreeClusters: *u32,
            lpTotalNumberOfClusters: *u32,
        ) callconv(.winapi) i32;

        fn mapWinErr(code: u32) anyerror {
            return switch (code) {
                2, 3 => error.FileNotFound,
                5, 1314 => error.AccessDenied,
                80, 183 => error.PathAlreadyExists,
                else => error.Unexpected,
            };
        }
    } else struct {};

    const CpOpts = struct {
        recursive: bool = false,
        force: bool = true,
        error_on_exist: bool = false,
        filter: ?Callable = null,
    };

    const GlobExclude = union(enum) {
        none,
        func: Callable,
        globs: [][]u8,
    };

    fn parseCpOpts(opt: V) ?CpOpts {
        var res: CpOpts = .{};

        if (opt.isUndef() or opt.isNil()) return res;

        if (!opt.isCol() or opt.asCol().kind != .object) {
            _ = RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"options\" argument must be of type object",
            );

            return null;
        }

        const obj = opt.asCol();
        if (obj.lookup("recursive")) |s| {
            if (!s.*.isUndef()) {
                res.recursive = s.truthy();
            }
        }
        if (obj.lookup("force")) |s| {
            if (!s.*.isUndef()) {
                res.force = s.truthy();
            }
        }
        if (obj.lookup("errorOnExist")) |s| {
            if (!s.*.isUndef()) {
                res.error_on_exist = s.truthy();
            }
        }
        if (obj.lookup("filter")) |s| {
            if (!s.*.isUndef() and !s.*.isNil()) {
                if (!s.*.isCall()) {
                    _ = RtHelpers.throwCodeError(
                        "TypeError",
                        "ERR_INVALID_ARG_TYPE",
                        "The \"options.filter\" property must be of type function",
                    );
                    return null;
                }
                res.filter = s.asCall();
            }
        }
        return res;
    }

    fn joinChildPath(base: []const u8, child: []const u8, sep: u8) []u8 {
        if (base.len == 0 or eq(u8, base, ".")) {
            return allocator.dupe(u8, child) catch @panic("out of memory");
        }
        const last = base[base.len - 1];
        if (last == '/' or (sep == '\\' and last == '\\')) {
            return std.mem.concat(allocator, u8, &.{ base, child }) catch @panic("out of memory");
        }
        const sep_s = [1]u8{sep};
        return std.mem.concat(allocator, u8, &.{ base, &sep_s, child }) catch @panic("out of memory");
    }

    fn isSubPathOf(src: []const u8, dest: []const u8) bool {
        const rs = NodePath.resolveSlice(&.{src}, NodePath.native_win);
        defer allocator.free(rs);
        const rd = NodePath.resolveSlice(&.{dest}, NodePath.native_win);
        defer allocator.free(rd);
        if (NodePath.segEql(rs, rd, NodePath.native_win)) return true;
        if (rd.len > rs.len and NodePath.segEql(rd[0..rs.len], rs, NodePath.native_win)) {
            return NodePath.isSep(rd[rs.len], NodePath.native_win) or NodePath.isSep(
                rs[rs.len - 1],
                NodePath.native_win,
            );
        }
        return false;
    }

    fn cpRecursive(src: []const u8, dest: []const u8, opts: CpOpts) bool {
        if (opts.filter) |cb| {
            const sv = RtHelpers.makeStr(src);
            defer sv.drop();
            const dv = RtHelpers.makeStr(dest);
            defer dv.drop();
            const res = cb.callback(&.{ sv, dv });
            if (pending != null) {
                res.drop();
                return false;
            }
            if (!res.truth()) return true;
        }
        const st = std.Io.Dir.cwd().statFile(global_io, src, .{}) catch |err| {
            _ = NodeFs.throwFsError(err, "stat", src);
            return false;
        };
        if (st.kind == .directory) return cpDirectory(src, dest, opts);
        return cpFile(src, dest, opts);
    }

    fn cpDirectory(src: []const u8, dest: []const u8, opts: CpOpts) bool {
        if (std.Io.Dir.cwd().statFile(global_io, dest, .{})) |dst_st| {
            if (dst_st.kind != .directory) {
                if (!opts.force) {
                    if (opts.error_on_exist) {
                        _ = RtHelpers.throwCodeError(
                            "Error",
                            "ERR_FS_CP_EEXIST",
                            "Destination already exists",
                        );
                        return false;
                    }
                    return true;
                }
                std.Io.Dir.cwd().deleteFile(global_io, dest) catch |err| {
                    _ = NodeFs.throwFsError(err, "unlink", dest);
                    return false;
                };
            }
        } else |_| {}
        std.Io.Dir.cwd().createDirPath(global_io, dest) catch |err| {
            _ = NodeFs.throwFsError(err, "mkdir", dest);
            return false;
        };
        var names: std.ArrayList([]u8) = .empty;

        defer {
            for (names.items) |nm| allocator.free(nm);
            names.deinit(allocator);
        }
        {
            var dir = std.Io.Dir.cwd().openDir(global_io, src, .{ .iterate = true }) catch |err| {
                _ = NodeFs.throwFsError(err, "scandir", src);
                return false;
            };
            defer dir.close(global_io);
            var it = dir.iterate();
            while (it.next(global_io) catch |err| {
                _ = NodeFs.throwFsError(err, "scandir", src);
                return false;
            }) |item| {
                names.append(
                    allocator,
                    allocator.dupe(u8, item.name) catch @panic("out of memory"),
                ) catch @panic("out of memory");
            }
        }
        const sep: u8 = if (NodePath.native_win) '\\' else '/';

        for (names.items) |nm| {
            const csrc = joinChildPath(src, nm, sep);
            defer allocator.free(csrc);
            const cdst = joinChildPath(dest, nm, sep);
            defer allocator.free(cdst);
            if (!cpRecursive(csrc, cdst, opts)) return false;
        }
        return true;
    }

    fn cpFile(src: []const u8, dest: []const u8, opts: CpOpts) bool {
        if (std.Io.Dir.cwd().statFile(global_io, dest, .{})) |dst_st| {
            if (dst_st.kind == .directory) {
                _ = NodeFs.throwFsError(error.IsDir, "cp", dest);
                return false;
            }
            if (!opts.force) {
                if (opts.error_on_exist) {
                    _ = RtHelpers.throwCodeError("Error", "ERR_FS_CP_EEXIST", "Destination already exists");
                    return false;
                }
                return true;
            }
        } else |_| {}
        const parent = NodePath.parseParts(dest, NodePath.native_win).dir;
        if (parent.len > 0) std.Io.Dir.cwd().createDirPath(global_io, parent) catch {};
        const d = std.Io.Dir.cwd();
        d.copyFile(src, d, dest, global_io, .{}) catch |err| {
            _ = NodeFs.throwFsError(err, "copyfile", src);
            return false;
        };
        return true;
    }

    fn cpSync(args: []const V) V {
        defer Builtins.release(args);
        const src = NodeFs.requirePath(args, 0) orelse return .undef;
        const dest = NodeFs.requirePath(args, 1) orelse return .undef;
        const opts = parseCpOpts(Builtins.arg(args, 2)) orelse return .undef;
        const st = std.Io.Dir.cwd().statFile(global_io, src, .{}) catch |err|
            return NodeFs.throwFsError(err, "stat", src);
        if (st.kind == .directory) {
            if (!opts.recursive) {
                return RtHelpers.throwCodeError(
                    "Error",
                    "ERR_FS_EISDIR",
                    "Cannot copy directory without recursive option",
                );
            }
            if (isSubPathOf(src, dest)) {
                return RtHelpers.throwCodeError(
                    "Error",
                    "ERR_FS_CP_EINVAL",
                    "Cannot copy a directory into itself",
                );
            }
        }
        _ = cpRecursive(src, dest, opts);
        return .undef;
    }

    const globSync = NodeFsHighGlob.globSync;

    fn linkSync(args: []const V) V {
        defer Builtins.release(args);
        const existing_path = NodeFs.requirePath(args, 0) orelse return .undef;
        const new_path = NodeFs.requirePath(args, 1) orelse return .undef;
        if (builtin.os.tag == .windows) {
            const wnew = std.unicode.wtf8ToWtf16LeAllocZ(allocator, new_path) catch
                return NodeFs.throwFsError(error.BadPathName, "link", new_path);
            defer allocator.free(wnew);
            const wexist = std.unicode.wtf8ToWtf16LeAllocZ(allocator, existing_path) catch
                return NodeFs.throwFsError(error.BadPathName, "link", existing_path);
            defer allocator.free(wexist);
            if (WinFsHigh.CreateHardLinkW(wnew.ptr, wexist.ptr, null) == 0) {
                return NodeFs.throwFsError(
                    WinFsHigh.mapWinErr(WinFsHigh.GetLastError()),
                    "link",
                    existing_path,
                );
            }
            return .undef;
        }
        const d = std.Io.Dir.cwd();
        d.hardLink(existing_path, d, new_path, global_io, .{}) catch |err|
            return NodeFs.throwFsError(err, "link", existing_path);
        return .undef;
    }

    fn statfsWin(path: []const u8, is_dir: bool) V {
        const resolved = NodePath.resolveSlice(&.{path}, true);
        defer allocator.free(resolved);
        const parts = NodePath.parseParts(resolved, true);
        const dir_slice: []const u8 = if (is_dir)
            resolved
        else if (parts.dir.len > 0) parts.dir else parts.root;
        const wdir = std.unicode.wtf8ToWtf16LeAllocZ(allocator, dir_slice) catch
            return NodeFs.throwFsError(error.BadPathName, "statfs", path);
        defer allocator.free(wdir);
        var free_avail: u64 = 0;
        var total_bytes: u64 = 0;
        var total_free: u64 = 0;

        if (WinFsHigh.GetDiskFreeSpaceExW(wdir.ptr, &free_avail, &total_bytes, &total_free) == 0) {
            return NodeFs.throwFsError(WinFsHigh.mapWinErr(WinFsHigh.GetLastError()), "statfs", path);
        }
        var bsize: u64 = 4096;
        if (parts.root.len > 0) {
            const root_with_sep = if (parts.root[parts.root.len - 1] == '\\')
                allocator.dupe(u8, parts.root) catch @panic("out of memory")
            else
                std.mem.concat(allocator, u8, &.{ parts.root, "\\" }) catch @panic("out of memory");
            defer allocator.free(root_with_sep);
            if (std.unicode.wtf8ToWtf16LeAllocZ(allocator, root_with_sep)) |wroot| {
                defer allocator.free(wroot);
                var spc: u32 = 0;
                var bps: u32 = 0;
                var fc: u32 = 0;
                var tc: u32 = 0;
                if (WinFsHigh.GetDiskFreeSpaceW(wroot.ptr, &spc, &bps, &fc, &tc) != 0) {
                    const cluster: u64 = @as(u64, spc) * @as(u64, bps);
                    if (cluster > 0) bsize = cluster;
                }
            } else |_| {}
        }
        const blocks = total_bytes / bsize;
        const bfree = total_free / bsize;
        const bavail = free_avail / bsize;

        return makeStatfs(0, bsize, bsize, blocks, bfree, bavail, 0, 0);
    }

    fn makeStatfs(ty: u64, bs: u64, fr: u64, bl: u64, bf: u64, ba: u64, fi: u64, ff: u64) V {
        return Collection.make(false, &.{
            str("type"),   num(@floatFromInt(ty)), str("bsize"),  num(@floatFromInt(bs)),
            str("frsize"), num(@floatFromInt(fr)), str("blocks"), num(@floatFromInt(bl)),
            str("bfree"),  num(@floatFromInt(bf)), str("bavail"), num(@floatFromInt(ba)),
            str("files"),  num(@floatFromInt(fi)), str("ffree"),  num(@floatFromInt(ff)),
        });
    }

    fn statfsSync(args: []const V) V {
        defer Builtins.release(args);
        const path = NodeFs.requirePath(args, 0) orelse return .undef;
        const st = std.Io.Dir.cwd().statFile(
            global_io,
            path,
            .{},
        ) catch |err| return NodeFs.throwFsError(err, "statfs", path);
        if (builtin.os.tag == .windows) return statfsWin(path, st.kind == .directory);
        if (comptime builtin.os.tag == .linux) {
            const S = extern struct {
                f: [11]u64,
                ty: u32,
                r: [5]i32,
                extern "c" fn statvfs(p: [*:0]const u8, b: *@This()) c_int;
            };
            const zp = allocator.dupeZ(u8, path) catch @panic("out of memory");
            defer allocator.free(zp);
            var sv: S = std.mem.zeroes(S);
            if (S.statvfs(zp.ptr, &sv) == 0) {
                return makeStatfs(sv.ty, sv.f[0], sv.f[1], sv.f[2], sv.f[3], sv.f[4], sv.f[5], sv.f[6]);
            }
            return NodeFs.throwFsError(error.Unexpected, "statfs", path);
        }
        return makeStatfs(0, 4096, 4096, 0, 0, 0, 0, 0);
    }
};
