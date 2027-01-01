// Native node:fs globSync helpers (NodeFsHighGlob).
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const Builtins = _zls.Builtins;
const Collection = _zls.Collection;
const NodeFsHigh = _zls.NodeFsHigh;
const NodePath = _zls.NodePath;
const Pack = _zls.Pack;
const RtHelpers = _zls.RtHelpers;
const V = _zls.V;
var allocator: std.mem.Allocator = undefined;
var global_io: std.Io = undefined;
var pending: ?V = null;
// @jex-zls:end

pub const NodeFsHighGlob = struct {
    const GlobExclude = NodeFsHigh.GlobExclude;

    const joinChildPath = NodeFsHigh.joinChildPath;

    fn normalizeGlobPattern(raw: []const u8) []u8 {
        const slashed = NodePath.normalizeSlashes(raw);
        var trimmed: []const u8 = slashed;

        while (std.mem.startsWith(u8, trimmed, "./")) trimmed = trimmed[2..];
        if (trimmed.len == slashed.len) return slashed;
        const copy = allocator.dupe(u8, trimmed) catch @panic("out of memory");
        allocator.free(slashed);
        return copy;
    }

    fn parsePatternList(v: V, out: *std.ArrayList([]u8), err_msg: []const u8) bool {
        if (v.isStr()) {
            out.append(allocator, normalizeGlobPattern(v.asStr().bytes)) catch @panic("out of memory");
            return true;
        }
        if (!v.isCol() or v.asCol().kind != .array) {
            _ = RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", err_msg);
            return false;
        }
        for (v.asCol().items) |item| {
            if (!item.isStr()) {
                _ = RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", err_msg);
                return false;
            }
            out.append(allocator, normalizeGlobPattern(item.asStr().bytes)) catch @panic("out of memory");
        }
        return true;
    }

    fn parseGlobOpts(opt: V, cwd_out: *[]const u8, excl_out: *GlobExclude) bool {
        cwd_out.* = ".";
        excl_out.* = .none;
        if (opt.isUndef() or opt.isNil()) return true;
        if (!opt.isCol() or opt.asCol().kind != .object) {
            _ = RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"options\" argument must be of type object",
            );
            return false;
        }
        const obj = opt.asCol();

        if (obj.lookup("cwd")) |s| {
            if (!s.*.isUndef() and !s.*.isNil()) {
                if (!s.*.isStr()) {
                    _ = RtHelpers.throwCodeError(
                        "TypeError",
                        "ERR_INVALID_ARG_TYPE",
                        "The \"options.cwd\" property must be of type string",
                    );
                    return false;
                }
                cwd_out.* = if (s.asStr().bytes.len > 0) s.asStr().bytes else ".";
            }
        }
        if (obj.lookup("exclude")) |s| {
            if (!s.*.isUndef() and !s.*.isNil()) {
                if (s.*.isCall()) {
                    excl_out.* = .{ .func = s.asCall() };
                } else if (s.*.isCol() and s.asCol().kind == .array) {
                    var list: std.ArrayList([]u8) = .empty;
                    if (!parsePatternList(s.*, &list, "The \"options.exclude\" array must contain strings")) {
                        for (list.items) |p| allocator.free(p);
                        list.deinit(allocator);
                        return false;
                    }
                    excl_out.* = .{ .globs = list.toOwnedSlice(allocator) catch @panic("out of memory") };
                } else {
                    _ = RtHelpers.throwCodeError(
                        "TypeError",
                        "ERR_INVALID_ARG_TYPE",
                        "The \"options.exclude\" property must be a function or string array",
                    );
                    return false;
                }
            }
        }

        return true;
    }

    fn isExcluded(rel_path: []const u8, excl: GlobExclude) ?bool {
        switch (excl) {
            .none => return false,
            .func => |cb| {
                const pv = RtHelpers.makeStr(rel_path);
                defer pv.drop();
                const res = cb.callback(&.{pv});
                if (pending != null) {
                    res.drop();
                    return null;
                }
                return res.truth();
            },
            .globs => |pats| {
                for (pats) |pat| {
                    if (NodePath.globMatchBraces(rel_path, pat, NodePath.native_win, 0)) {
                        return true;
                    }
                }
                return false;
            },
        }
    }

    fn walkGlobDir(
        fs_dir: []const u8,
        rel_prefix: []const u8,
        patterns: []const []u8,
        excl: GlobExclude,
        seen: *std.StringHashMapUnmanaged(void),
        results: *std.ArrayList([]u8),
    ) bool {
        const EntryInfo = struct { name: []u8, is_dir: bool };
        var items: std.ArrayList(EntryInfo) = .empty;
        defer {
            for (items.items) |it_info| allocator.free(it_info.name);
            items.deinit(allocator);
        }
        {
            var dir = std.Io.Dir.cwd().openDir(global_io, fs_dir, .{ .iterate = true }) catch return true;
            defer dir.close(global_io);
            var it = dir.iterate();
            while (it.next(global_io) catch null) |item| {
                items.append(allocator, .{
                    .name = allocator.dupe(u8, item.name) catch @panic("out of memory"),
                    .is_dir = item.kind == .directory,
                }) catch @panic("out of memory");
            }
        }
        const fs_sep: u8 = if (NodePath.native_win) '\\' else '/';
        for (items.items) |info| {
            const rel = if (rel_prefix.len == 0)
                allocator.dupe(u8, info.name) catch @panic("out of memory")
            else
                std.mem.concat(
                    allocator,
                    u8,
                    &.{ rel_prefix, "/", info.name },
                ) catch @panic("out of memory");
            defer allocator.free(rel);
            const excluded = isExcluded(rel, excl) orelse return false;
            if (excluded) continue;
            for (patterns) |pat| {
                if (NodePath.globMatchBraces(rel, pat, NodePath.native_win, 0)) {
                    if (!seen.contains(rel)) {
                        const owned = allocator.dupe(u8, rel) catch @panic("out of memory");
                        results.append(allocator, owned) catch @panic("out of memory");
                        seen.put(allocator, owned, {}) catch @panic("out of memory");
                    }
                    break;
                }
            }
            if (info.is_dir) {
                const child_fs = joinChildPath(fs_dir, info.name, fs_sep);
                defer allocator.free(child_fs);
                if (!walkGlobDir(child_fs, rel, patterns, excl, seen, results)) return false;
            }
        }
        return true;
    }

    fn lessPath(_: void, a: []u8, b: []u8) bool {
        return std.mem.order(u8, a, b) == .lt;
    }

    fn globSync(args: []const V) V {
        defer Builtins.release(args);
        var patterns: std.ArrayList([]u8) = .empty;
        defer {
            for (patterns.items) |p| allocator.free(p);
            patterns.deinit(allocator);
        }
        const pat_msg = "The \"pattern\" argument must be a string or array of strings";
        if (!parsePatternList(Builtins.arg(args, 0), &patterns, pat_msg)) {
            return .undef;
        }
        var cwd_dir: []const u8 = ".";
        var excl: GlobExclude = .none;

        if (!parseGlobOpts(Builtins.arg(args, 1), &cwd_dir, &excl)) return .undef;
        defer switch (excl) {
            .globs => |pats| {
                for (pats) |p| allocator.free(p);
                allocator.free(pats);
            },
            else => {},
        };
        var results: std.ArrayList([]u8) = .empty;
        var seen: std.StringHashMapUnmanaged(void) = .empty;

        defer {
            seen.deinit(allocator);
            for (results.items) |r| allocator.free(r);
            results.deinit(allocator);
        }
        if (patterns.items.len > 0) {
            if (!walkGlobDir(cwd_dir, "", patterns.items, excl, &seen, &results)) {
                return .undef;
            }
        }
        std.mem.sort([]u8, results.items, {}, lessPath);
        var pack: Pack = .{};

        defer pack.free();
        for (results.items) |r| pack.add(RtHelpers.makeStr(r));
        return Collection.make(true, pack.values.items);
    }
};
