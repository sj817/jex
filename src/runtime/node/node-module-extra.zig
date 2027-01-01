// Native node:module path helpers, package.json lookup, wrap, and compile cache.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const feat = _zls.feat;
const Builtins = _zls.Builtins;
const Collection = _zls.Collection;
const NodeModuleExtraTs = _zls.NodeModuleExtraTs;
const NodeModuleHooksReq = _zls.NodeModuleHooksReq;
const NodePath = _zls.NodePath;
const Pack = _zls.Pack;
const RtHelpers = _zls.RtHelpers;
const String = _zls.String;
const UrlBuiltin = _zls.UrlBuiltin;
const V = _zls.V;
const boolean = _zls.boolean;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var global_io: std.Io = undefined;
var pending: ?V = null;
// @jex-zls:end

pub const NodeModuleExtra = struct {
    const builtin = @import("builtin");
    const native_win = builtin.os.tag == .windows;
    const sep_char: u8 = if (native_win) '\\' else '/';
    const eq = std.mem.eql;
    const throwErr = RtHelpers.throwCodeError;
    const wrapper_head = "(function (exports, require, module, __filename, __dirname) { ";
    const wrapper_tail = "\n});";

    var wrapper_arr: V = .undef;
    var compile_cache_enabled: bool = false;
    var compile_cache_dir: ?[]u8 = null;

    fn cleanup() void {
        wrapper_arr.drop();
        wrapper_arr = .undef;
        if (compile_cache_dir) |d| allocator.free(d);
        compile_cache_dir = null;
        compile_cache_enabled = false;
    }

    fn noopUndef(args: []const V) V {
        defer Builtins.release(args);
        return .undef;
    }

    fn isSep(c: u8) bool {
        return NodePath.isSep(c, native_win);
    }

    fn isAbsPath(p: []const u8) bool {
        return NodePath.isAbsSlice(p, native_win);
    }

    fn dirnameSlice(p: []const u8) []const u8 {
        const d = NodePath.parseParts(p, native_win).dir;
        if (d.len == 0) {
            return ".";
        }
        return d;
    }

    fn normalizeAbsPath(p: []const u8) []u8 {
        return NodePath.resolveSlice(&.{p}, native_win);
    }

    fn currentCwd() []u8 {
        return NodePath.resolveSlice(&.{}, native_win);
    }

    fn resolveAgainst(base_dir: []const u8, p: []const u8) []u8 {
        return NodePath.resolveSlice(&.{ base_dir, p }, native_win);
    }

    fn isFileUrlStr(s: []const u8) bool {
        return s.len >= 5 and std.ascii.eqlIgnoreCase(s[0..5], "file:");
    }

    fn urlHrefAlloc(v: V) ?[]u8 {
        if ((comptime feat.url) and v.isCol() and v.asCol().kind == .url) {
            return v.asCol().data.url.?.formatHref();
        }
        return null;
    }

    fn statKind(p: []const u8) ?std.Io.File.Kind {
        return (std.Io.Dir.cwd().statFile(global_io, p, .{}) catch return null).kind;
    }

    fn isRelSpecifier(s: []const u8) bool {
        return eq(u8, s, ".") or eq(u8, s, "..") or std.mem.startsWith(u8, s, "./") or
            std.mem.startsWith(u8, s, "../") or
            (native_win and (std.mem.startsWith(u8, s, ".\\") or std.mem.startsWith(u8, s, "..\\")));
    }

    fn refersToDir(s: []const u8) bool {
        return s.len > 0 and
            (isSep(s[s.len - 1]) or eq(u8, s, ".") or eq(u8, s, "..") or
                std.mem.endsWith(u8, s, "/.") or std.mem.endsWith(u8, s, "/..") or
                (native_win and (std.mem.endsWith(u8, s, "\\.") or std.mem.endsWith(u8, s, "\\.."))));
    }

    fn hasUrlScheme(s: []const u8) bool {
        if (s.len < 3 or !std.ascii.isAlphabetic(s[0])) return false;
        for (s[1..], 1..) |c, i| {
            if (c == ':') return i >= 2;
            if (!std.ascii.isAlphanumeric(c) and c != '+' and c != '-' and c != '.') {
                return false;
            }
        }
        return false;
    }

    fn isNmEnd(cur: []const u8) bool {
        return cur.len >= 12 and eq(u8, cur[cur.len - 12 ..], "node_modules") and
            (cur.len == 12 or isSep(cur[cur.len - 13]));
    }

    fn joinParts(parts: []const []const u8) []u8 {
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(allocator);
        for (parts) |part| {
            if (part.len == 0) continue;
            if (out.items.len > 0 and !isSep(out.items[out.items.len - 1]) and !isSep(part[0])) {
                out.append(allocator, sep_char) catch @panic("out of memory");
            }
            out.appendSlice(allocator, part) catch @panic("out of memory");
        }
        return out.toOwnedSlice(allocator) catch @panic("out of memory");
    }

    fn parseFileUrl(raw: []const u8) ?[]u8 {
        if (!isFileUrlStr(raw)) {
            _ = throwErr("TypeError", "ERR_INVALID_URL_SCHEME", "The URL must be of scheme file");
            return null;
        }
        const res = UrlBuiltin.fileURLToPath(&.{RtHelpers.makeStr(raw)});
        defer res.drop();
        if (pending != null or !res.isStr()) {
            return null;
        }
        return allocator.dupe(u8, res.asStr().bytes) catch @panic("out of memory");
    }

    fn pathToFileUrlAlloc(abs_path: []const u8, as_dir: bool) []u8 {
        const arg =
            if (as_dir and (abs_path.len == 0 or
                !isSep(abs_path[abs_path.len - 1])))
                String.concat(abs_path, "/")
            else
                RtHelpers.makeStr(abs_path);
        const uv = UrlBuiltin.pathToFileURL(&.{arg});
        defer uv.drop();
        if (uv.isCol() and uv.asCol().kind == .url) {
            return uv.asCol().data.url.?.formatHref();
        }
        return allocator.dupe(u8, abs_path) catch @panic("out of memory");
    }

    fn dirOfNormalized(abs: []u8, trailing: bool) []u8 {
        if (trailing or statKind(abs) == .directory) return abs;
        const out = allocator.dupe(u8, dirnameSlice(abs)) catch @panic("out of memory");
        allocator.free(abs);
        return out;
    }

    fn dirOfFileUrl(raw_url: []const u8) ?[]u8 {
        const rp = parseFileUrl(raw_url) orelse return null;
        defer allocator.free(rp);
        return dirOfNormalized(normalizeAbsPath(rp), rp.len > 0 and isSep(rp[rp.len - 1]));
    }

    fn extractPkgRoot(spec: []const u8) ?[]const u8 {
        if (spec.len == 0) return null;
        const s1 = std.mem.indexOfScalar(u8, spec, '/') orelse spec.len;
        const p0 = spec[0..s1];
        if (spec[0] != '@') {
            if (s1 == 0 or eq(u8, p0, ".") or eq(u8, p0, "..")) return null;
            return p0;
        }
        if (s1 <= 1 or s1 + 1 >= spec.len or eq(u8, p0, "@.") or eq(u8, p0, "@..")) {
            return null;
        }
        const rest = spec[s1 + 1 ..];
        const s2 = std.mem.indexOfScalar(u8, rest, '/') orelse rest.len;
        if (s2 == 0 or eq(u8, rest[0..s2], ".") or eq(u8, rest[0..s2], "..")) {
            return null;
        }
        return spec[0 .. s1 + 1 + s2];
    }

    fn walkUp(start_dir: []const u8, pkg_root: ?[]const u8) V {
        const pkg_nat: ?[]u8 = if (pkg_root) |pr| blk: {
            const d = allocator.dupe(u8, pr) catch @panic("out of memory");
            if (native_win) for (d) |*ch| {
                ch.* = if (ch.* == '/') '\\' else ch.*;
            };
            break :blk d;
        } else null;
        defer if (pkg_nat) |pn| allocator.free(pn);
        var cur = start_dir;
        while (true) {
            if (pkg_nat == null or !isNmEnd(cur)) {
                const cand = if (pkg_nat) |pn| joinParts(&.{
                    cur,
                    "node_modules",
                    pn,
                    "package.json",
                }) else joinParts(&.{ cur, "package.json" });
                if (std.Io.Dir.cwd().access(
                    global_io,
                    cand,
                    .{},
                )) |_| return String.adopt(cand) else |_| allocator.free(cand);
            }
            const parent = dirnameSlice(cur);
            if (eq(u8, parent, cur)) return .undef;
            cur = parent;
        }
    }

    fn resolveBaseDir(base_v: V) ?[]u8 {
        if (base_v.isUndef()) return currentCwd();
        if (urlHrefAlloc(base_v)) |href| {
            defer allocator.free(href);
            return dirOfFileUrl(href);
        }
        if (!base_v.isStr()) {
            _ = throwErr(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"base\" argument must be of type string or an instance of URL",
            );
            return null;
        }
        const raw = base_v.asStr().bytes;
        if (isFileUrlStr(raw)) return dirOfFileUrl(raw);
        if (hasUrlScheme(raw)) {
            _ = throwErr("TypeError", "ERR_INVALID_URL_SCHEME", "The URL must be of scheme file");
            return null;
        }
        return dirOfNormalized(normalizeAbsPath(raw), refersToDir(raw));
    }

    fn findPackageJSON(args: []const V) V {
        defer Builtins.release(args);
        const spec_v = Builtins.arg(args, 0);
        const base_v = Builtins.arg(args, 1);
        const spec_url = urlHrefAlloc(spec_v);
        defer if (spec_url) |u| allocator.free(u);
        const fu: ?[]const u8 = blk: {
            if (spec_url) |u| {
                break :blk u;
            } else if (spec_v.isStr() and isFileUrlStr(spec_v.asStr().bytes)) {
                break :blk spec_v.asStr().bytes;
            } else {
                break :blk null;
            }
        };
        if (fu) |furl| {
            const is_u = base_v.isCol() and base_v.asCol().kind == .url;
            if (!base_v.isUndef() and !base_v.isStr() and !is_u) {
                return throwErr(
                    "TypeError",
                    "ERR_INVALID_ARG_TYPE",
                    "The \"base\" argument must be of type string or an instance of URL",
                );
            }
            const sd = dirOfFileUrl(furl) orelse return .undef;
            defer allocator.free(sd);
            return walkUp(sd, null);
        }

        if (!spec_v.isStr()) {
            return throwErr(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"specifier\" argument must be of type string or an instance of URL",
            );
        }
        const spec = spec_v.asStr().bytes;
        if (spec.len == 0) return .undef;
        if (hasUrlScheme(spec)) {
            return throwErr("TypeError", "ERR_INVALID_URL_SCHEME", "The URL must be of scheme file");
        }
        const base_dir = resolveBaseDir(base_v) orelse return .undef;

        defer allocator.free(base_dir);
        if (isRelSpecifier(spec) or isAbsPath(spec)) {
            const target = resolveAgainst(base_dir, spec);
            defer allocator.free(target);
            return walkUp(
                dir_blk: {
                    if (refersToDir(spec) or statKind(target) == .directory) break :dir_blk target;
                    break :dir_blk dirnameSlice(target);
                },
                null,
            );
        }
        const found =
            walkUp(
                base_dir,
                extractPkgRoot(spec) orelse return throwErr(
                    "Error",
                    "ERR_MODULE_NOT_FOUND",
                    "Cannot find package",
                ),
            );
        if (found.isUndef()) {
            return throwErr("Error", "ERR_MODULE_NOT_FOUND", "Cannot find package");
        }
        return found;
    }

    fn makeModuleObj(id_v: V, path_v: V, filename_v: V, parent_v: V, paths_v: V) V {
        return Collection.make(
            false,
            &.{
                str("\x00tag"),
                str("NodeModule"),
                str("id"),
                id_v,
                str("path"),
                path_v,
                str("exports"),
                Collection.make(false, &.{}),
                str("parent"),
                parent_v,
                str("filename"),
                filename_v,
                str("loaded"),
                boolean(false),
                str("children"),
                Collection.make(true, &.{}),
                str("paths"),
                paths_v,
            },
        );
    }

    fn newModule(args: []const V) V {
        defer Builtins.release(args);
        const id_arg = Builtins.arg(args, 0);
        if (!id_arg.isUndef() and !id_arg.isStr()) {
            return throwErr(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"id\" argument must be of type string",
            );
        }
        const dir = dirnameSlice(if (id_arg.isStr()) id_arg.asStr().bytes else "");
        const p_arg = Builtins.arg(args, 1);
        return makeModuleObj(
            if (id_arg.isStr()) id_arg.read() else str(""),
            if (eq(u8, dir, ".")) str(".") else RtHelpers.makeStr(dir),
            .nil,
            if (p_arg.isUndef() or p_arg.isNil()) .nil else p_arg.read(),
            Collection.make(true, &.{}),
        );
    }

    fn wrapper(args: []const V) V {
        defer Builtins.release(args);
        if (!use_arc) return Collection.make(true, &.{ str(wrapper_head), str(wrapper_tail) });
        if (wrapper_arr.isUndef()) {
            wrapper_arr = Collection.make(true, &.{ str(wrapper_head), str(wrapper_tail) });
        }
        return wrapper_arr.read();
    }

    fn wrap(args: []const V) V {
        defer Builtins.release(args);
        var b0: [64]u8 = undefined;
        var b1: [64]u8 = undefined;
        var bs: [64]u8 = undefined;
        const ok = use_arc and wrapper_arr.isCol() and wrapper_arr.asCol().kind == .array;
        const s0 =
            if (ok) Builtins.asText(
                w0_blk: {
                    if (wrapper_arr.asCol().items.len > 0) break :w0_blk wrapper_arr.asCol().items[0];
                    break :w0_blk V.undef;
                },
                &b0,
            ) else wrapper_head;
        const s1 =
            if (ok) Builtins.asText(
                w1_blk: {
                    if (wrapper_arr.asCol().items.len > 1) break :w1_blk wrapper_arr.asCol().items[1];
                    break :w1_blk V.undef;
                },
                &b1,
            ) else wrapper_tail;
        return String.adopt(std.mem.concat(
            allocator,
            u8,
            &.{ s0, Builtins.asText(Builtins.arg(args, 0), &bs), s1 },
        ) catch @panic("out of memory"));
    }

    fn nodeModulePathsVec(from: []const u8) std.ArrayList([]u8) {
        const norm = normalizeAbsPath(from);
        defer allocator.free(norm);
        var out: std.ArrayList([]u8) = .empty;
        var cur: []const u8 = norm;
        while (true) {
            if (!isNmEnd(cur)) {
                out.append(allocator, joinParts(&.{ cur, "node_modules" })) catch @panic("out of memory");
            }
            const parent = dirnameSlice(cur);
            if (eq(u8, parent, cur)) break;
            cur = parent;
        }
        return out;
    }

    fn nodeModulePathsFrom(from: []const u8) V {
        var list = nodeModulePathsVec(from);
        defer list.deinit(allocator);
        var pack: Pack = .{};
        defer pack.free();
        for (list.items) |p| pack.add(String.adopt(p));
        return Collection.make(true, pack.values.items);
    }

    fn nodeModulePaths(args: []const V) V {
        defer Builtins.release(args);
        const from_v = Builtins.arg(args, 0);
        if (!from_v.isStr()) {
            return throwErr(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"from\" argument must be of type string",
            );
        }
        return nodeModulePathsFrom(from_v.asStr().bytes);
    }

    fn constants(args: []const V) V {
        defer Builtins.release(args);
        return Collection.make(
            false,
            &.{
                str("compileCacheStatus"),
                Collection.make(false, &.{
                    str("FAILED"),
                    num(0),
                    str("ENABLED"),
                    num(1),
                    str("ALREADY_ENABLED"),
                    num(2),
                    str("DISABLED"),
                    num(3),
                }),
            },
        );
    }

    const enableCompileCache = NodeModuleHooksReq.enableCompileCache;
    const getCompileCacheDir = NodeModuleHooksReq.getCompileCacheDir;

    const isId = NodeModuleExtraTs.isId;
    const kwAt = NodeModuleExtraTs.kwAt;
    const blankRange = NodeModuleExtraTs.blankRange;
    const skipTrivia = NodeModuleExtraTs.skipTrivia;
    const skipWs = NodeModuleExtraTs.skipWs;
    const skipBal = NodeModuleExtraTs.skipBal;
    const scanType = NodeModuleExtraTs.scanType;
    const stripParams = NodeModuleExtraTs.stripParams;
    const stripTsDecl = NodeModuleExtraTs.stripTsDecl;
    const scanStmtEnd = NodeModuleExtraTs.scanStmtEnd;
    const stripImportExport = NodeModuleExtraTs.stripImportExport;
    const stripTsKw = NodeModuleExtraTs.stripTsKw;
    const stripTypeScriptTypes = NodeModuleExtraTs.stripTypeScriptTypes;
};
