// Native node:module extensions: findPackageJSON and Module class helpers.
const NodeModuleExtra = struct {
    const builtin = @import("builtin");
    const native_win = builtin.os.tag == .windows;
    const sep_char: u8 = if (native_win) '\\' else '/';
    const eq = std.mem.eql;
    const throwErr = RtHelpers.throwCodeError;

    fn isSep(c: u8) bool {
        return c == '/' or (native_win and c == '\\');
    }
    fn isDrive(p: []const u8) bool {
        return p.len >= 2 and std.ascii.isAlphabetic(p[0]) and p[1] == ':';
    }
    fn isFileUrlStr(s: []const u8) bool {
        return s.len >= 5 and std.ascii.eqlIgnoreCase(s[0..5], "file:");
    }
    fn urlHrefAlloc(v: V) ?[]u8 {
        if (comptime !feat.url) return null;
        return if (v == .collection and v.collection.kind == .url) v.collection.url.?.formatHref() else null;
    }
    fn hexVal(c: u8) ?u8 {
        if (c >= '0' and c <= '9') return c - '0';
        if (c >= 'a' and c <= 'f') return c - 'a' + 10;
        if (c >= 'A' and c <= 'F') return c - 'A' + 10;
        return null;
    }
    fn rootLen(p: []const u8) usize {
        if (p.len == 0) return 0;
        if (!native_win) return if (p[0] == '/') 1 else 0;
        if (isDrive(p)) return if (p.len >= 3 and isSep(p[2])) 3 else 2;
        if (p.len >= 2 and isSep(p[0]) and isSep(p[1])) {
            var i: usize = 2;
            while (i < p.len and !isSep(p[i])) i += 1;
            if (i == p.len) return p.len;
            i += 1;
            while (i < p.len and !isSep(p[i])) i += 1;
            return if (i < p.len) i + 1 else i;
        }
        return if (isSep(p[0])) 1 else 0;
    }
    fn isAbsPath(p: []const u8) bool {
        if (p.len == 0) return false;
        return if (!native_win) p[0] == '/' else isSep(p[0]) or (isDrive(p) and p.len >= 3 and isSep(p[2]));
    }
    fn isRelSpecifier(s: []const u8) bool {
        if (eq(u8, s, ".") or eq(u8, s, "..") or std.mem.startsWith(u8, s, "./") or std.mem.startsWith(u8, s, "../")) return true;
        return native_win and (std.mem.startsWith(u8, s, ".\\") or std.mem.startsWith(u8, s, "..\\"));
    }
    fn refersToDir(s: []const u8) bool {
        if (s.len == 0) return false;
        if (isSep(s[s.len - 1]) or eq(u8, s, ".") or eq(u8, s, "..")) return true;
        if (std.mem.endsWith(u8, s, "/.") or std.mem.endsWith(u8, s, "/..")) return true;
        return native_win and (std.mem.endsWith(u8, s, "\\.") or std.mem.endsWith(u8, s, "\\.."));
    }
    fn hasUrlScheme(s: []const u8) bool {
        if (s.len < 3 or !std.ascii.isAlphabetic(s[0])) return false;
        for (s[1..], 1..) |c, i| {
            if (c == ':') return i >= 2;
            if (!std.ascii.isAlphabetic(c) and (c < '0' or c > '9') and c != '+' and c != '-' and c != '.') return false;
        }
        return false;
    }
    fn dirnameSlice(p: []const u8) []const u8 {
        if (p.len == 0) return ".";
        const rlen = rootLen(p);
        var end = p.len;
        while (end > rlen and isSep(p[end - 1])) end -= 1;
        if (end == rlen) return if (rlen > 0) p[0..rlen] else ".";
        var slash = end;
        while (slash > rlen and !isSep(p[slash - 1])) slash -= 1;
        var dir_end = slash;
        while (dir_end > rlen and isSep(p[dir_end - 1])) dir_end -= 1;
        return if (dir_end == 0) "." else p[0..dir_end];
    }
    fn normalizeAbsPath(p: []const u8) []u8 {
        const rlen = rootLen(p);
        var segs: std.ArrayList([]const u8) = .empty;
        defer segs.deinit(allocator);
        var i: usize = rlen;
        while (i < p.len) {
            while (i < p.len and isSep(p[i])) i += 1;
            const start = i;
            while (i < p.len and !isSep(p[i])) i += 1;
            const seg = p[start..i];
            if (seg.len == 0 or eq(u8, seg, ".")) continue;
            if (eq(u8, seg, "..")) {
                if (segs.items.len > 0) {
                    _ = segs.pop();
                }
            } else segs.append(allocator, seg) catch @panic("out of memory");
        }
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(allocator);
        for (p[0..rlen]) |c| out.append(allocator, if (native_win and c == '/') '\\' else c) catch @panic("out of memory");
        if (native_win and rlen == 2 and isDrive(p)) out.append(allocator, '\\') catch @panic("out of memory");
        for (segs.items, 0..) |seg, idx| {
            if (idx > 0 or (out.items.len > 0 and !isSep(out.items[out.items.len - 1]))) {
                out.append(allocator, sep_char) catch @panic("out of memory");
            }
            out.appendSlice(allocator, seg) catch @panic("out of memory");
        }
        return out.toOwnedSlice(allocator) catch @panic("out of memory");
    }
    fn currentCwd() []u8 {
        var cbuf: [std.Io.Dir.max_path_bytes]u8 = undefined;
        const n = std.process.currentPath(global_io, &cbuf) catch 0;
        if (n > 0) return normalizeAbsPath(cbuf[0..n]);
        return allocator.dupe(u8, if (native_win) "C:\\" else "/") catch @panic("out of memory");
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
    fn resolveAgainst(base_dir: []const u8, p: []const u8) []u8 {
        if (isAbsPath(p)) {
            if (native_win and isSep(p[0]) and !(p.len >= 2 and isSep(p[1]))) {
                const drv: [2]u8 = if (isDrive(base_dir)) .{ base_dir[0], ':' } else .{ 'C', ':' };
                const comb = std.mem.concat(allocator, u8, &.{ &drv, p }) catch @panic("out of memory");
                defer allocator.free(comb);
                return normalizeAbsPath(comb);
            }
            return normalizeAbsPath(p);
        }
        const joined = joinParts(&.{ base_dir, p });
        defer allocator.free(joined);
        return normalizeAbsPath(joined);
    }
    fn decodeFilePath(raw_path: []const u8) ?[]u8 {
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(allocator);
        var i: usize = 0;
        while (i < raw_path.len) {
            if (raw_path[i] == '%' and i + 2 < raw_path.len) {
                if (hexVal(raw_path[i + 1])) |hi| if (hexVal(raw_path[i + 2])) |lo| {
                    const ch: u8 = (hi << 4) | lo;
                    if (ch == '/' or (native_win and ch == '\\')) {
                        _ = throwErr("TypeError", "ERR_INVALID_FILE_URL_PATH", "File URL path must not include encoded separators");
                        return null;
                    }
                    out.append(allocator, ch) catch @panic("out of memory");
                    i += 3;
                    continue;
                };
            }
            out.append(allocator, raw_path[i]) catch @panic("out of memory");
            i += 1;
        }
        return out.toOwnedSlice(allocator) catch @panic("out of memory");
    }
    fn parseFileUrl(raw: []const u8) ?[]u8 {
        if (!isFileUrlStr(raw)) {
            _ = throwErr("TypeError", "ERR_INVALID_URL_SCHEME", "The URL must be of scheme file");
            return null;
        }
        const after = raw[5..];
        const body_end = std.mem.indexOfAny(u8, after, "?#") orelse after.len;
        const body = after[0..body_end];
        var host: []const u8 = "";
        var raw_path: []const u8 = body;
        if (std.mem.startsWith(u8, body, "//")) {
            const rest = body[2..];
            const slash = std.mem.indexOfScalar(u8, rest, '/') orelse rest.len;
            host = rest[0..slash];
            raw_path = if (slash < rest.len) rest[slash..] else "/";
        }
        if (std.ascii.eqlIgnoreCase(host, "localhost")) host = "";
        const decoded = decodeFilePath(raw_path) orelse return null;
        defer allocator.free(decoded);
        if (!native_win) {
            if (host.len > 0) {
                _ = throwErr("TypeError", "ERR_INVALID_FILE_URL_HOST", "File URL host must be \"localhost\" or empty on POSIX");
                return null;
            }
            return allocator.dupe(u8, if (decoded.len > 0) decoded else "/") catch @panic("out of memory");
        }
        for (decoded) |*c| if (c.* == '/') {
            c.* = '\\';
        };
        if (host.len > 0) return std.mem.concat(allocator, u8, &.{ "\\\\", host, decoded }) catch @panic("out of memory");
        if (decoded.len < 3 or decoded[0] != '\\' or !std.ascii.isAlphabetic(decoded[1]) or decoded[2] != ':' or (decoded.len > 3 and decoded[3] != '\\')) {
            _ = throwErr("TypeError", "ERR_INVALID_FILE_URL_PATH", "File URL path must be absolute");
            return null;
        }
        if (decoded.len == 3) return std.mem.concat(allocator, u8, &.{ decoded[1..], "\\" }) catch @panic("out of memory");
        return allocator.dupe(u8, decoded[1..]) catch @panic("out of memory");
    }
    fn isAccessible(p: []const u8) bool {
        std.Io.Dir.cwd().access(global_io, p, .{}) catch return false;
        return true;
    }
    fn isExistingDir(p: []const u8) bool {
        const st = std.Io.Dir.cwd().statFile(global_io, p, .{}) catch return false;
        return st.kind == .directory;
    }
    fn dirOfNormalized(abs: []u8, trailing: bool) []u8 {
        if (trailing or isExistingDir(abs)) return abs;
        const out = allocator.dupe(u8, dirnameSlice(abs)) catch @panic("out of memory");
        allocator.free(abs);
        return out;
    }
    fn dirOfFileUrl(raw_url: []const u8) ?[]u8 {
        const raw_path = parseFileUrl(raw_url) orelse return null;
        defer allocator.free(raw_path);
        return dirOfNormalized(normalizeAbsPath(raw_path), raw_path.len > 0 and isSep(raw_path[raw_path.len - 1]));
    }
    fn extractPkgRoot(spec: []const u8) ?[]const u8 {
        if (spec.len == 0) return null;
        const s1 = std.mem.indexOfScalar(u8, spec, '/') orelse spec.len;
        const p0 = spec[0..s1];
        if (spec[0] != '@') return if (s1 == 0 or eq(u8, p0, ".") or eq(u8, p0, "..")) null else p0;
        if (s1 <= 1 or s1 + 1 >= spec.len or eq(u8, p0, "@.") or eq(u8, p0, "@..")) return null;
        const rest = spec[s1 + 1 ..];
        const s2 = std.mem.indexOfScalar(u8, rest, '/') orelse rest.len;
        const p1 = rest[0..s2];
        return if (s2 == 0 or eq(u8, p1, ".") or eq(u8, p1, "..")) null else spec[0 .. s1 + 1 + s2];
    }
    fn walkUp(start_dir: []const u8, pkg_root: ?[]const u8) V {
        const pkg_native: ?[]u8 = if (pkg_root) |pr| blk: {
            const dup = allocator.dupe(u8, pr) catch @panic("out of memory");
            if (native_win) for (dup) |*ch| if (ch.* == '/') {
                ch.* = '\\';
            };
            break :blk dup;
        } else null;
        defer if (pkg_native) |pn| allocator.free(pn);
        const nm = "node_modules";
        var cur = start_dir;
        while (true) {
            const at_nm = cur.len >= nm.len and eq(u8, cur[cur.len - nm.len ..], nm) and
                (cur.len == nm.len or isSep(cur[cur.len - nm.len - 1]));
            if (pkg_native == null or !at_nm) {
                const cand = if (pkg_native) |pn| joinParts(&.{ cur, nm, pn, "package.json" }) else joinParts(&.{ cur, "package.json" });
                if (isAccessible(cand)) return String.adopt(cand);
                allocator.free(cand);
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
        const cwd = currentCwd();
        defer allocator.free(cwd);
        return dirOfNormalized(resolveAgainst(cwd, raw), refersToDir(raw));
    }
    fn findFromFileUrl(raw_url: []const u8, base_v: V) V {
        const base_is_url = if (comptime feat.url) base_v == .collection and base_v.collection.kind == .url else false;
        if (base_v != .undef and base_v != .str and !base_is_url) {
            return throwErr("TypeError", "ERR_INVALID_ARG_TYPE", "The \"base\" argument must be of type string or an instance of URL");
        }
        const start_dir = dirOfFileUrl(raw_url) orelse return .undef;
        defer allocator.free(start_dir);
        return walkUp(start_dir, null);
    }

    fn findPackageJSON(args: []const V) V {
        defer Builtins.release(args);
        const spec_v = Builtins.arg(args, 0);
        const base_v = Builtins.arg(args, 1);
        if (urlHrefAlloc(spec_v)) |href| {
            defer allocator.free(href);
            return findFromFileUrl(href, base_v);
        }
        if (spec_v != .str) {
            return throwErr("TypeError", "ERR_INVALID_ARG_TYPE", "The \"specifier\" argument must be of type string or an instance of URL");
        }
        const spec = spec_v.str.bytes;
        if (spec.len == 0) return .undef;
        if (isFileUrlStr(spec)) return findFromFileUrl(spec, base_v);
        if (hasUrlScheme(spec)) return throwErr("TypeError", "ERR_INVALID_URL_SCHEME", "The URL must be of scheme file");
        const base_dir = resolveBaseDir(base_v) orelse return .undef;
        defer allocator.free(base_dir);
        if (isRelSpecifier(spec) or isAbsPath(spec)) {
            const target = resolveAgainst(base_dir, spec);
            defer allocator.free(target);
            const start_dir = if (refersToDir(spec) or isExistingDir(target)) target else dirnameSlice(target);
            return walkUp(start_dir, null);
        }
        const pkg_root = extractPkgRoot(spec) orelse return throwErr("Error", "ERR_MODULE_NOT_FOUND", "Cannot find package");
        const found = walkUp(base_dir, pkg_root);
        if (found == .undef) return throwErr("Error", "ERR_MODULE_NOT_FOUND", "Cannot find package");
        return found;
    }

    fn newModule(args: []const V) V {
        defer Builtins.release(args);
        const id_arg = Builtins.arg(args, 0);
        if (id_arg != .undef and id_arg != .str) {
            return throwErr("TypeError", "ERR_INVALID_ARG_TYPE", "The \"id\" argument must be of type string");
        }
        const id_bytes: []const u8 = if (id_arg == .str) id_arg.str.bytes else "";
        const id_v: V = if (id_arg == .str) id_arg.read() else str("");
        const dir = dirnameSlice(id_bytes);
        const path_v: V = if (eq(u8, dir, ".")) str(".") else RtHelpers.makeStr(dir);
        const parent_arg = Builtins.arg(args, 1);
        const parent_v: V = if (parent_arg == .undef or parent_arg == .nil) .nil else parent_arg.read();
        return Collection.make(false, &.{
            str("\x00tag"),  str("NodeModule"),
            str("id"),       id_v,
            str("path"),     path_v,
            str("exports"),  Collection.make(false, &.{}),
            str("parent"),   parent_v,
            str("filename"), .nil,
            str("loaded"),   boolean(false),
            str("children"), Collection.make(true, &.{}),
            str("paths"),    Collection.make(true, &.{}),
        });
    }

    fn builtinModules(args: []const V) V {
        return NodeHttpsMod.builtinModules(args);
    }
    fn isBuiltin(args: []const V) V {
        return NodeHttpsMod.isBuiltin(args);
    }
    fn moduleClassStatic(comptime prop: []const u8, args: []const V) V {
        if (comptime eq(u8, prop, "builtinModules")) return NodeHttpsMod.builtinModules(args);
        if (comptime eq(u8, prop, "isBuiltin")) return NodeHttpsMod.isBuiltin(args);
        if (comptime eq(u8, prop, "findPackageJSON")) return findPackageJSON(args);
        Builtins.release(args);
        return .undef;
    }
};
