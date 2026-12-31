// Native node:module extensions: path/URL helpers, findPackageJSON, Module statics, compile cache, and stripTypeScriptTypes.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const feat = _zls.feat;
const Builtins = _zls.Builtins;
const Collection = _zls.Collection;
const NodePath = _zls.NodePath;
const Pack = _zls.Pack;
const ProcessBuiltin = _zls.ProcessBuiltin;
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
        return if (d.len == 0) "." else d;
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
        return if ((comptime feat.url) and v == .collection and v.collection.kind == .url) v.collection.data.url.?.formatHref() else null;
    }
    fn statKind(p: []const u8) ?std.Io.File.Kind {
        return (std.Io.Dir.cwd().statFile(global_io, p, .{}) catch return null).kind;
    }
    fn isRelSpecifier(s: []const u8) bool {
        return eq(u8, s, ".") or eq(u8, s, "..") or std.mem.startsWith(u8, s, "./") or std.mem.startsWith(u8, s, "../") or (native_win and (std.mem.startsWith(u8, s, ".\\") or std.mem.startsWith(u8, s, "..\\")));
    }
    fn refersToDir(s: []const u8) bool {
        return s.len > 0 and (isSep(s[s.len - 1]) or eq(u8, s, ".") or eq(u8, s, "..") or std.mem.endsWith(u8, s, "/.") or std.mem.endsWith(u8, s, "/..") or (native_win and (std.mem.endsWith(u8, s, "\\.") or std.mem.endsWith(u8, s, "\\.."))));
    }
    fn hasUrlScheme(s: []const u8) bool {
        if (s.len < 3 or !std.ascii.isAlphabetic(s[0])) return false;
        for (s[1..], 1..) |c, i| {
            if (c == ':') return i >= 2;
            if (!std.ascii.isAlphanumeric(c) and c != '+' and c != '-' and c != '.') return false;
        }
        return false;
    }
    fn isNmEnd(cur: []const u8) bool {
        return cur.len >= 12 and eq(u8, cur[cur.len - 12 ..], "node_modules") and (cur.len == 12 or isSep(cur[cur.len - 13]));
    }
    fn joinParts(parts: []const []const u8) []u8 {
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(allocator);
        for (parts) |part| {
            if (part.len == 0) continue;
            if (out.items.len > 0 and !isSep(out.items[out.items.len - 1]) and !isSep(part[0])) out.append(allocator, sep_char) catch @panic("out of memory");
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
        return if (pending != null or res != .str) null else allocator.dupe(u8, res.str.bytes) catch @panic("out of memory");
    }
    fn pathToFileUrlAlloc(abs_path: []const u8, as_dir: bool) []u8 {
        const arg = if (as_dir and (abs_path.len == 0 or !isSep(abs_path[abs_path.len - 1]))) String.concat(abs_path, "/") else RtHelpers.makeStr(abs_path);
        const uv = UrlBuiltin.pathToFileURL(&.{arg});
        defer uv.drop();
        return if (uv == .collection and uv.collection.kind == .url) uv.collection.data.url.?.formatHref() else allocator.dupe(u8, abs_path) catch @panic("out of memory");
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
        if (spec[0] != '@') return if (s1 == 0 or eq(u8, p0, ".") or eq(u8, p0, "..")) null else p0;
        if (s1 <= 1 or s1 + 1 >= spec.len or eq(u8, p0, "@.") or eq(u8, p0, "@..")) return null;
        const rest = spec[s1 + 1 ..];
        const s2 = std.mem.indexOfScalar(u8, rest, '/') orelse rest.len;
        return if (s2 == 0 or eq(u8, rest[0..s2], ".") or eq(u8, rest[0..s2], "..")) null else spec[0 .. s1 + 1 + s2];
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
                const cand = if (pkg_nat) |pn| joinParts(&.{ cur, "node_modules", pn, "package.json" }) else joinParts(&.{ cur, "package.json" });
                if (std.Io.Dir.cwd().access(global_io, cand, .{})) |_| return String.adopt(cand) else |_| allocator.free(cand);
            }
            const parent = dirnameSlice(cur);
            if (eq(u8, parent, cur)) return .undef;
            cur = parent;
        }
    }
    fn resolveBaseDir(base_v: V) ?[]u8 {
        if (base_v == .undef) return currentCwd();
        if (urlHrefAlloc(base_v)) |href| {
            defer allocator.free(href);
            return dirOfFileUrl(href);
        }
        if (base_v != .str) {
            _ = throwErr("TypeError", "ERR_INVALID_ARG_TYPE", "The \"base\" argument must be of type string or an instance of URL");
            return null;
        }
        const raw = base_v.str.bytes;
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
        const fu: ?[]const u8 = if (spec_url) |u| u else if (spec_v == .str and isFileUrlStr(spec_v.str.bytes)) spec_v.str.bytes else null;
        if (fu) |furl| {
            const is_u = base_v == .collection and base_v.collection.kind == .url;
            if (base_v != .undef and base_v != .str and !is_u) return throwErr("TypeError", "ERR_INVALID_ARG_TYPE", "The \"base\" argument must be of type string or an instance of URL");
            const sd = dirOfFileUrl(furl) orelse return .undef;
            defer allocator.free(sd);
            return walkUp(sd, null);
        }
        if (spec_v != .str) return throwErr("TypeError", "ERR_INVALID_ARG_TYPE", "The \"specifier\" argument must be of type string or an instance of URL");
        const spec = spec_v.str.bytes;
        if (spec.len == 0) return .undef;
        if (hasUrlScheme(spec)) return throwErr("TypeError", "ERR_INVALID_URL_SCHEME", "The URL must be of scheme file");
        const base_dir = resolveBaseDir(base_v) orelse return .undef;
        defer allocator.free(base_dir);
        if (isRelSpecifier(spec) or isAbsPath(spec)) {
            const target = resolveAgainst(base_dir, spec);
            defer allocator.free(target);
            return walkUp(if (refersToDir(spec) or statKind(target) == .directory) target else dirnameSlice(target), null);
        }
        const found = walkUp(base_dir, extractPkgRoot(spec) orelse return throwErr("Error", "ERR_MODULE_NOT_FOUND", "Cannot find package"));
        return if (found == .undef) throwErr("Error", "ERR_MODULE_NOT_FOUND", "Cannot find package") else found;
    }

    fn makeModuleObj(id_v: V, path_v: V, filename_v: V, parent_v: V, paths_v: V) V {
        return Collection.make(false, &.{ str("\x00tag"), str("NodeModule"), str("id"), id_v, str("path"), path_v, str("exports"), Collection.make(false, &.{}), str("parent"), parent_v, str("filename"), filename_v, str("loaded"), boolean(false), str("children"), Collection.make(true, &.{}), str("paths"), paths_v });
    }
    fn newModule(args: []const V) V {
        defer Builtins.release(args);
        const id_arg = Builtins.arg(args, 0);
        if (id_arg != .undef and id_arg != .str) return throwErr("TypeError", "ERR_INVALID_ARG_TYPE", "The \"id\" argument must be of type string");
        const dir = dirnameSlice(if (id_arg == .str) id_arg.str.bytes else "");
        const p_arg = Builtins.arg(args, 1);
        return makeModuleObj(if (id_arg == .str) id_arg.read() else str(""), if (eq(u8, dir, ".")) str(".") else RtHelpers.makeStr(dir), .nil, if (p_arg == .undef or p_arg == .nil) .nil else p_arg.read(), Collection.make(true, &.{}));
    }
    fn wrapper(args: []const V) V {
        defer Builtins.release(args);
        if (!use_arc) return Collection.make(true, &.{ str(wrapper_head), str(wrapper_tail) });
        if (wrapper_arr == .undef) wrapper_arr = Collection.make(true, &.{ str(wrapper_head), str(wrapper_tail) });
        return wrapper_arr.read();
    }
    fn wrap(args: []const V) V {
        defer Builtins.release(args);
        var b0: [64]u8 = undefined;
        var b1: [64]u8 = undefined;
        var bs: [64]u8 = undefined;
        const ok = use_arc and wrapper_arr == .collection and wrapper_arr.collection.kind == .array;
        const s0 = if (ok) Builtins.asText(if (wrapper_arr.collection.items.len > 0) wrapper_arr.collection.items[0] else .undef, &b0) else wrapper_head;
        const s1 = if (ok) Builtins.asText(if (wrapper_arr.collection.items.len > 1) wrapper_arr.collection.items[1] else .undef, &b1) else wrapper_tail;
        return String.adopt(std.mem.concat(allocator, u8, &.{ s0, Builtins.asText(Builtins.arg(args, 0), &bs), s1 }) catch @panic("out of memory"));
    }
    fn nodeModulePathsVec(from: []const u8) std.ArrayList([]u8) {
        const norm = normalizeAbsPath(from);
        defer allocator.free(norm);
        var out: std.ArrayList([]u8) = .empty;
        var cur: []const u8 = norm;
        while (true) {
            if (!isNmEnd(cur)) out.append(allocator, joinParts(&.{ cur, "node_modules" })) catch @panic("out of memory");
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
        return if (from_v != .str) throwErr("TypeError", "ERR_INVALID_ARG_TYPE", "The \"from\" argument must be of type string") else nodeModulePathsFrom(from_v.str.bytes);
    }
    fn constants(args: []const V) V {
        defer Builtins.release(args);
        return Collection.make(false, &.{ str("compileCacheStatus"), Collection.make(false, &.{ str("FAILED"), num(0), str("ENABLED"), num(1), str("ALREADY_ENABLED"), num(2), str("DISABLED"), num(3) }) });
    }
    fn enableCompileCache(args: []const V) V {
        defer Builtins.release(args);
        const a0 = Builtins.arg(args, 0);
        var req_dir: ?[]const u8 = null;
        if (a0 == .str) {
            if (a0.str.bytes.len > 0) req_dir = a0.str.bytes;
        } else if (a0 == .collection and a0.collection.kind == .object) {
            if (a0.collection.lookup("directory")) |ds| if (ds.* != .undef) {
                if (ds.* != .str) return throwErr("TypeError", "ERR_INVALID_ARG_TYPE", "The \"options.directory\" property must be of type string");
                if (ds.str.bytes.len > 0) req_dir = ds.str.bytes;
            };
            if (a0.collection.lookup("portable")) |ps| if (ps.* != .undef and ps.* != .boolean) return throwErr("TypeError", "ERR_INVALID_ARG_TYPE", "The \"options.portable\" property must be of type boolean");
        } else if (a0 != .undef) return throwErr("TypeError", "ERR_INVALID_ARG_TYPE", "The \"cacheDir\" argument must be of type string or an instance of Object");
        if (compile_cache_enabled) return Collection.make(false, &.{ str("status"), num(2), str("directory"), RtHelpers.makeStr(compile_cache_dir orelse "") });
        const target = if (req_dir) |rd| normalizeAbsPath(rd) else joinParts(&.{ if (native_win) (ProcessBuiltin.envMap().get("TEMP") orelse ProcessBuiltin.envMap().get("TMP") orelse "C:\\Windows\\Temp") else (ProcessBuiltin.envMap().get("TMPDIR") orelse ProcessBuiltin.envMap().get("TMP") orelse ProcessBuiltin.envMap().get("TEMP") orelse "/tmp"), "jex-compile-cache" });
        std.Io.Dir.cwd().createDirPath(global_io, target) catch {
            allocator.free(target);
            return Collection.make(false, &.{ str("status"), num(0), str("message"), str("Failed to create compile cache directory") });
        };
        compile_cache_dir = target;
        compile_cache_enabled = true;
        return Collection.make(false, &.{ str("status"), num(1), str("directory"), RtHelpers.makeStr(target) });
    }
    fn getCompileCacheDir(args: []const V) V {
        defer Builtins.release(args);
        return if (compile_cache_enabled) (if (compile_cache_dir) |d| RtHelpers.makeStr(d) else .undef) else .undef;
    }

    fn isId(c: u8) bool {
        return std.ascii.isAlphanumeric(c) or c == '_' or c == '$';
    }
    fn kwAt(s: []const u8, pos: usize, kw: []const u8) bool {
        return std.mem.startsWith(u8, s[pos..], kw) and pos + kw.len < s.len and !isId(s[pos + kw.len]);
    }
    fn blankRange(out: []u8, start: usize, end: usize) void {
        for (out[start..@min(end, out.len)]) |*c| c.* = if (c.* == '\n' or c.* == '\r') c.* else ' ';
    }
    fn skipTrivia(s: []const u8, start: usize) ?usize {
        if (start >= s.len) return null;
        const c = s[start];
        if (c == '\'' or c == '"' or c == '`') {
            var i = start + 1;
            while (i < s.len) : (i += 1) if (s[i] == '\\') {
                i += 1;
            } else if (c == '`' and s[i] == '$' and i + 1 < s.len and s[i + 1] == '{') {
                i = skipBal(s, i + 1, '{', '}') - 1;
            } else if (s[i] == c) return i + 1;
            return s.len;
        }
        if (c == '/' and start + 1 < s.len and s[start + 1] == '/') return std.mem.indexOfScalarPos(u8, s, start + 2, '\n') orelse s.len;
        if (c == '/' and start + 1 < s.len and s[start + 1] == '*') return if (std.mem.indexOfPos(u8, s, start + 2, "*/")) |k| k + 2 else s.len;
        return null;
    }
    fn skipWs(s: []const u8, start: usize) usize {
        var i = start;
        while (i < s.len) {
            if (s[i] == ' ' or s[i] == '\t' or s[i] == '\r' or s[i] == '\n') i += 1 else if (s[i] == '/' and i + 1 < s.len and (s[i + 1] == '/' or s[i + 1] == '*')) i = skipTrivia(s, i).? else break;
        }
        return i;
    }
    fn skipBal(s: []const u8, start: usize, open: u8, close: u8) usize {
        if (start >= s.len or s[start] != open) return start;
        var d: usize = 0;
        var i = start;
        while (i < s.len) {
            if (skipTrivia(s, i)) |nx| {
                i = nx;
                continue;
            }
            if (s[i] == open) d += 1 else if (s[i] == close) {
                d -= 1;
                if (d == 0) return i + 1;
            }
            i += 1;
        }
        return s.len;
    }
    fn scanType(s: []const u8, start: usize, stops: []const u8, stop_arrow: bool) usize {
        var i = start;
        var d = [4]usize{ 0, 0, 0, 0 };
        while (i < s.len) {
            if (skipTrivia(s, i)) |nx| {
                i = nx;
                continue;
            }
            const c = s[i];
            if (c == '=' and i + 1 < s.len and s[i + 1] == '>') {
                if (stop_arrow and d[0] + d[1] + d[2] + d[3] == 0) return i;
                i += 2;
                continue;
            }
            if (d[0] + d[1] + d[2] + d[3] == 0 and (std.mem.indexOfScalar(u8, stops, c) != null or ((c == '&' or c == '|') and i + 1 < s.len and s[i + 1] == c))) return i;
            if (c == '(') d[0] += 1 else if (c == ')' and d[0] > 0) d[0] -= 1 else if (c == '[') d[1] += 1 else if (c == ']' and d[1] > 0) d[1] -= 1 else if (c == '{') d[2] += 1 else if (c == '}' and d[2] > 0) d[2] -= 1 else if (c == '<') d[3] += 1 else if (c == '>' and d[3] > 0) d[3] -= 1;
            i += 1;
        }
        return i;
    }
    fn stripParams(s: []const u8, out: []u8, open_p: usize, close_p: usize) void {
        var i = open_p + 1;
        var in_def = false;
        while (i < close_p) {
            if (skipTrivia(s, i)) |nx| {
                i = nx;
                continue;
            }
            const c = s[i];
            if (c == '(' or c == '[' or c == '{') {
                i = skipBal(s, i, c, if (c == '(') ')' else if (c == '[') ']' else '}');
                continue;
            }
            if (c == ',') in_def = false else if (c == '=' and !(i + 1 < close_p and s[i + 1] == '>')) in_def = true else if (!in_def and (c == ':' or c == '?')) {
                const nx = if (c == '?') skipWs(s, i + 1) else i;
                if (nx < close_p and s[nx] == ':') {
                    const te = @min(scanType(s, nx + 1, ",=)", false), close_p);
                    blankRange(out, i, te);
                    i = te;
                    continue;
                }
                if (c == '?' and (nx >= close_p or std.mem.indexOfScalar(u8, ",=)", s[nx]) != null)) blankRange(out, i, i + 1);
            }
            i += 1;
        }
    }
    fn stripTsDecl(s: []const u8, out: []u8, start: usize, kw_end: usize, is_iface: bool) ?usize {
        var j = skipWs(s, kw_end);
        if (j >= s.len or !isId(s[j]) or (s[j] >= '0' and s[j] <= '9')) return null;
        while (j < s.len and isId(s[j])) j += 1;
        j = skipWs(s, j);
        if (j < s.len and s[j] == '<') j = skipWs(s, skipBal(s, j, '<', '>'));
        const e = if (is_iface) blk: {
            while (j < s.len and s[j] != '{') j = if (skipTrivia(s, j)) |t| t else j + 1;
            break :blk if (j < s.len) skipBal(s, j, '{', '}') else return null;
        } else blk: {
            if (j >= s.len or s[j] != '=') return null;
            const te = scanType(s, j + 1, ";\n", false);
            break :blk if (te < s.len and s[te] == ';') te + 1 else te;
        };
        blankRange(out, start, e);
        return e;
    }
    fn scanStmtEnd(s: []const u8, from: usize, stop_brace: bool) usize {
        var e = from;
        while (e < s.len and s[e] != ';' and s[e] != '\n') {
            if (skipTrivia(s, e)) |t| e = t else if (s[e] == '{') {
                e = skipBal(s, e, '{', '}');
                if (stop_brace) return e;
            } else e += 1;
        }
        return if (e < s.len and s[e] == ';') e + 1 else e;
    }
    fn stripImportExport(s: []const u8, out: []u8, i: usize, w_end: usize, is_exp: bool, prev_ch: *u8) ?usize {
        const nx = skipWs(s, w_end);
        if (nx < s.len and s[nx] == '*') return scanStmtEnd(s, nx + 1, false);
        if (kwAt(s, nx, "type")) {
            const a = skipWs(s, nx + 4);
            if (is_exp and a < s.len and isId(s[a])) if (stripTsDecl(s, out, i, nx + 4, false)) |e| return e;
            if (std.mem.startsWith(u8, s[a..], "from")) return null;
            const e = scanStmtEnd(s, a, false);
            blankRange(out, i, e);
            return e;
        }
        if (is_exp and kwAt(s, nx, "interface")) return stripTsDecl(s, out, i, nx + 9, true);
        if (is_exp and kwAt(s, nx, "declare")) {
            const e = scanStmtEnd(s, skipWs(s, nx + 7), true);
            blankRange(out, i, e);
            return e;
        }
        if (nx >= s.len or s[nx] != '{') return null;
        const cb = skipBal(s, nx, '{', '}');
        var p = nx + 1;
        var prev_c: ?usize = null;
        while (p < cb) {
            p = skipWs(s, p);
            const st = p;
            if (p + 4 < cb and kwAt(s, p, "type")) {
                const af = skipWs(s, p + 4);
                if (af < cb and isId(s[af]) and !kwAt(s, af, "as")) {
                    var en = af;
                    while (en < cb and s[en] != ',' and s[en] != '}') en += 1;
                    const hc = en < cb and s[en] == ',';
                    blankRange(out, if (hc) st else (prev_c orelse st), if (hc) en + 1 else en);
                    p = if (hc) en + 1 else en;
                    continue;
                }
            }
            while (p < cb and s[p] != ',' and s[p] != '}') p += 1;
            if (p < cb and s[p] == ',') {
                prev_c = p;
                p += 1;
            } else break;
        }
        prev_ch.* = '}';
        return cb;
    }
    fn stripTsKw(s: []const u8, out: []u8, i: usize, w_end: usize, at_stmt: bool, prev_ch: *u8) ?usize {
        const w = s[i..w_end];
        if (at_stmt and (eq(u8, w, "import") or eq(u8, w, "export"))) return stripImportExport(s, out, i, w_end, eq(u8, w, "export"), prev_ch);
        if (at_stmt and (eq(u8, w, "type") or eq(u8, w, "interface"))) return stripTsDecl(s, out, i, w_end, eq(u8, w, "interface"));
        if (at_stmt and eq(u8, w, "declare")) {
            const e = scanStmtEnd(s, skipWs(s, w_end), true);
            blankRange(out, i, e);
            return e;
        }
        if (eq(u8, w, "const") or eq(u8, w, "let") or eq(u8, w, "var")) {
            var j = skipWs(s, w_end);
            if (j < s.len and (s[j] == '{' or s[j] == '[')) j = skipBal(s, j, s[j], if (s[j] == '{') '}' else ']') else while (j < s.len and isId(s[j])) j += 1;
            j = skipWs(s, j);
            if (j < s.len and (s[j] == ':' or (s[j] == '!' and j + 1 < s.len and s[j + 1] == ':'))) {
                const te = scanType(s, (if (s[j] == '!') j + 1 else j) + 1, "=;,\n", false);
                blankRange(out, j, te);
                return te;
            }
        } else if (eq(u8, w, "function") or eq(u8, w, "class")) {
            var j = skipWs(s, w_end);
            if (j < s.len and s[j] == '*') j = skipWs(s, j + 1);
            while (j < s.len and isId(s[j])) j += 1;
            j = skipWs(s, j);
            if (j < s.len and s[j] == '<') {
                const ge = skipBal(s, j, '<', '>');
                blankRange(out, j, ge);
                j = skipWs(s, ge);
                if (eq(u8, w, "function")) {
                    prev_ch.* = 'f';
                    return j;
                }
            }
            if (eq(u8, w, "class")) while (j < s.len and s[j] != '{') : (j += 1) if (s[j] == '<') {
                const ge = skipBal(s, j, '<', '>');
                blankRange(out, j, ge);
                j = ge - 1;
            } else if (kwAt(s, j, "implements") and !isId(s[j - 1])) {
                blankRange(out, j, std.mem.indexOfScalarPos(u8, s, j, '{') orelse s.len);
                break;
            };
        } else if (!at_stmt and (eq(u8, w, "as") or eq(u8, w, "satisfies"))) {
            const a = skipWs(s, w_end);
            if (a < s.len and std.mem.indexOfScalar(u8, ":,});=", s[a]) == null) {
                const te = scanType(s, a, ",;)]}\n?:+*/%", false);
                blankRange(out, i, te);
                return te;
            }
        }
        return null;
    }
    fn stripTypeScriptTypes(args: []const V) V {
        defer Builtins.release(args);
        const code_v = Builtins.arg(args, 0);
        if (code_v != .str) return throwErr("TypeError", "ERR_INVALID_ARG_TYPE", "The \"code\" argument must be of type string");
        var source_url: ?[]const u8 = null;
        const opt = Builtins.arg(args, 1);
        if (opt != .undef) {
            if (opt != .collection or opt.collection.kind != .object) return throwErr("TypeError", "ERR_INVALID_ARG_TYPE", "The \"options\" argument must be of type object");
            if (opt.collection.lookup("mode")) |ms| if (ms.* != .undef and (ms.* != .str or (!eq(u8, ms.str.bytes, "strip") and !eq(u8, ms.str.bytes, "transform")))) return throwErr("TypeError", "ERR_INVALID_ARG_VALUE", "The \"options.mode\" property must be 'strip' or 'transform'");
            if (opt.collection.lookup("sourceUrl")) |us| if (us.* != .undef) {
                if (us.* != .str) return throwErr("TypeError", "ERR_INVALID_ARG_TYPE", "The \"options.sourceUrl\" property must be of type string");
                source_url = us.str.bytes;
            };
        }
        const s = code_v.str.bytes;
        const out = allocator.dupe(u8, s) catch @panic("out of memory");
        var i: usize = 0;
        var at_stmt = true;
        var prev_ch: u8 = 0;
        var last_w: []const u8 = "";
        var tern: usize = 0;
        while (i < s.len) {
            if ((out[i] == ' ' and s[i] != ' ') or s[i] == ' ' or s[i] == '\t' or s[i] == '\r' or s[i] == '\n') {
                if (s[i] == '\n') at_stmt = true;
                i += 1;
                continue;
            }
            if (skipTrivia(s, i)) |nx| {
                i = nx;
                continue;
            }
            const c = s[i];
            if (isId(c) and (c < '0' or c > '9') and prev_ch != '.') {
                var we = i + 1;
                while (we < s.len and isId(s[we])) we += 1;
                last_w = s[i..we];
                if (stripTsKw(s, out, i, we, at_stmt, &prev_ch)) |nx| {
                    at_stmt = (nx > i and (s[nx - 1] == ';' or s[nx - 1] == '}'));
                    i = nx;
                    continue;
                }
                at_stmt = false;
                prev_ch = s[we - 1];
                i = we;
                continue;
            }
            if (c == '<' and !isId(prev_ch) and prev_ch != ')' and prev_ch != ']') {
                const ge = skipBal(s, i, '<', '>');
                const ag = skipWs(s, ge);
                if (ag < s.len and s[ag] == '(') {
                    const af = skipWs(s, skipBal(s, ag, '(', ')'));
                    const te = if (af < s.len and s[af] == ':') scanType(s, af + 1, "{;)\n", true) else af;
                    if (te + 1 < s.len and s[te] == '=' and s[te + 1] == '>') {
                        blankRange(out, i, ge);
                        i = ag;
                        continue;
                    }
                }
            }
            if (c == '(') {
                const cp = skipBal(s, i, '(', ')');
                const af = skipWs(s, cp);
                const ctrl = eq(u8, last_w, "if") or eq(u8, last_w, "while") or eq(u8, last_w, "for") or eq(u8, last_w, "switch") or eq(u8, last_w, "catch") or eq(u8, last_w, "with");
                if (af + 1 < s.len and s[af] == '=' and s[af + 1] == '>') stripParams(s, out, i, cp) else if (af < s.len and s[af] == ':') {
                    const te = scanType(s, af + 1, "{;)\n", true);
                    if (te < s.len and (s[te] == '{' or (te + 1 < s.len and s[te] == '=' and s[te + 1] == '>')) and (tern == 0 or (te + 1 < s.len and s[te] == '='))) {
                        stripParams(s, out, i, cp);
                        blankRange(out, af, te);
                    }
                } else if (af < s.len and s[af] == '{' and !ctrl and isId(prev_ch)) stripParams(s, out, i, cp);
                prev_ch = '(';
                at_stmt = false;
                i += 1;
                continue;
            }
            if (c == '?' and !(i + 1 < s.len and (s[i + 1] == '.' or s[i + 1] == '?'))) tern += 1 else if (c == ':' and tern > 0) tern -= 1;
            at_stmt = (c == ';' or c == '{' or c == '}');
            prev_ch = c;
            i += 1;
        }
        if (source_url) |su| {
            defer allocator.free(out);
            return String.adopt(std.mem.concat(allocator, u8, &.{ out, "\n//# sourceURL=", su }) catch @panic("out of memory"));
        }
        return String.adopt(out);
    }
};
