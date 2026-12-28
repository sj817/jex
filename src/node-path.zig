// Native node:path module with full POSIX and Win32 semantics.
const NodePath = struct {
    const builtin = @import("builtin");
    const native_win = builtin.os.tag == .windows;

    fn isSep(c: u8, win: bool) bool {
        return c == '/' or (win and c == '\\');
    }
    fn sepChar(win: bool) u8 {
        return if (win) '\\' else '/';
    }
    fn sepStr(win: bool) V {
        return str(if (win) "\\" else "/");
    }
    fn delimStr(win: bool) V {
        return str(if (win) ";" else ":");
    }
    fn isDrive(p: []const u8) bool {
        return p.len >= 2 and std.ascii.isAlphabetic(p[0]) and p[1] == ':';
    }
    fn rootLen(p: []const u8, win: bool) usize {
        if (p.len == 0) return 0;
        if (!win) return if (p[0] == '/') 1 else 0;
        if (isDrive(p)) return if (p.len >= 3 and isSep(p[2], true)) 3 else 2;
        if (p.len >= 2 and isSep(p[0], true) and isSep(p[1], true)) {
            var i: usize = 2;
            while (i < p.len and !isSep(p[i], true)) i += 1;
            if (i < p.len) {
                i += 1;
                while (i < p.len and !isSep(p[i], true)) i += 1;
                return if (i < p.len) i + 1 else i;
            }
            return p.len;
        }
        return if (isSep(p[0], true)) 1 else 0;
    }
    fn isAbsSlice(p: []const u8, win: bool) bool {
        if (p.len == 0) return false;
        if (!win) return p[0] == '/';
        return isSep(p[0], true) or (isDrive(p) and p.len >= 3 and isSep(p[2], true));
    }

    fn throwArgType(msg: []const u8) V {
        const value = Collection.make(false, &.{
            str("name"),    str("TypeError"),
            str("message"), str(msg),
            str("code"),    str("ERR_INVALID_ARG_TYPE"),
        });
        value.collection.is_error = true;
        pending = value;
        return .undef;
    }

    fn requireStr(args: []const V, i: usize) ?[]const u8 {
        const v = Builtins.arg(args, i);
        if (v != .str) {
            _ = throwArgType("The \"path\" argument must be of type string");
            return null;
        }
        return v.str.bytes;
    }

    fn normalizeBody(body: []const u8, allow_above_root: bool, win: bool) []u8 {
        var segs: std.ArrayList([]const u8) = .empty;
        defer segs.deinit(allocator);
        var i: usize = 0;
        while (i < body.len) {
            while (i < body.len and isSep(body[i], win)) i += 1;
            const start = i;
            while (i < body.len and !isSep(body[i], win)) i += 1;
            const seg = body[start..i];
            if (seg.len == 0 or std.mem.eql(u8, seg, ".")) continue;
            if (std.mem.eql(u8, seg, "..")) {
                if (segs.items.len > 0 and !std.mem.eql(u8, segs.items[segs.items.len - 1], "..")) {
                    _ = segs.pop();
                } else if (allow_above_root) {
                    segs.append(allocator, "..") catch @panic("out of memory");
                }
            } else segs.append(allocator, seg) catch @panic("out of memory");
        }
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(allocator);
        const sc = sepChar(win);
        for (segs.items, 0..) |s, idx| {
            if (idx > 0) out.append(allocator, sc) catch @panic("out of memory");
            out.appendSlice(allocator, s) catch @panic("out of memory");
        }
        return out.toOwnedSlice(allocator) catch @panic("out of memory");
    }

    fn normalizeSlice(p: []const u8, win: bool) []u8 {
        if (p.len == 0) return allocator.dupe(u8, ".") catch @panic("out of memory");
        const rlen = rootLen(p, win);
        const abs = isAbsSlice(p, win);
        const trailing = isSep(p[p.len - 1], win);
        const norm = normalizeBody(p[rlen..], !abs, win);
        defer allocator.free(norm);
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(allocator);
        for (p[0..rlen]) |c| out.append(allocator, if (win and c == '/') '\\' else c) catch @panic("out of memory");
        out.appendSlice(allocator, norm) catch @panic("out of memory");
        if (out.items.len == 0) {
            out.append(allocator, '.') catch @panic("out of memory");
        } else if (trailing and !isSep(out.items[out.items.len - 1], win) and !(rlen == 2 and out.items.len == 2)) {
            out.append(allocator, sepChar(win)) catch @panic("out of memory");
        }
        return out.toOwnedSlice(allocator) catch @panic("out of memory");
    }

    fn isAbsolute(args: []const V, comptime win: bool) V {
        defer Builtins.release(args);
        const p = requireStr(args, 0) orelse return .undef;
        return boolean(isAbsSlice(p, win));
    }

    fn normalize(args: []const V, comptime win: bool) V {
        defer Builtins.release(args);
        const p = requireStr(args, 0) orelse return .undef;
        return String.adopt(normalizeSlice(p, win));
    }

    fn join(args: []const V, comptime win: bool) V {
        defer Builtins.release(args);
        if (args.len == 0) return str(".");
        var joined: std.ArrayList(u8) = .empty;
        defer joined.deinit(allocator);
        const sc = sepChar(win);
        for (args) |arg| {
            if (arg != .str) return throwArgType("The \"path\" argument must be of type string");
            if (arg.str.bytes.len == 0) continue;
            if (joined.items.len > 0) joined.append(allocator, sc) catch @panic("out of memory");
            joined.appendSlice(allocator, arg.str.bytes) catch @panic("out of memory");
        }
        if (joined.items.len == 0) return str(".");
        return String.adopt(normalizeSlice(joined.items, win));
    }

    fn resolveSlice(parts: []const []const u8, win: bool) []u8 {
        var resolved: std.ArrayList(u8) = .empty;
        defer resolved.deinit(allocator);
        var abs = false;
        var drive: [2]u8 = .{ 0, 0 };
        var i: usize = parts.len;
        while (i > 0 and !abs) {
            i -= 1;
            const p = parts[i];
            if (p.len == 0) continue;
            if (win and isDrive(p)) {
                if (drive[0] == 0) {
                    drive = .{ p[0], ':' };
                } else if (std.ascii.toLower(drive[0]) != std.ascii.toLower(p[0])) continue;
            }
            const sc = sepChar(win);
            if (resolved.items.len > 0) {
                const prev = resolved.toOwnedSlice(allocator) catch @panic("out of memory");
                defer allocator.free(prev);
                resolved.appendSlice(allocator, p) catch @panic("out of memory");
                resolved.append(allocator, sc) catch @panic("out of memory");
                resolved.appendSlice(allocator, prev) catch @panic("out of memory");
            } else resolved.appendSlice(allocator, p) catch @panic("out of memory");
            abs = isAbsSlice(p, win);
        }
        if (!abs) {
            var cbuf: [std.Io.Dir.max_path_bytes]u8 = undefined;
            const cwd_bytes: []const u8 = if (win == native_win) blk: {
                const n = std.process.currentPath(global_io, &cbuf) catch 0;
                break :blk cbuf[0..n];
            } else if (win) "C:\\" else "/";
            const prev = resolved.toOwnedSlice(allocator) catch @panic("out of memory");
            defer allocator.free(prev);
            resolved.appendSlice(allocator, cwd_bytes) catch @panic("out of memory");
            if (prev.len > 0) {
                resolved.append(allocator, sepChar(win)) catch @panic("out of memory");
                resolved.appendSlice(allocator, prev) catch @panic("out of memory");
            }
        } else if (win and resolved.items.len > 0 and isSep(resolved.items[0], true) and !(resolved.items.len >= 2 and isSep(resolved.items[1], true))) {
            var cbuf: [std.Io.Dir.max_path_bytes]u8 = undefined;
            var drv: [2]u8 = .{ 'C', ':' };
            if (drive[0] != 0) {
                drv = drive;
            } else {
                var k: usize = parts.len;
                while (k > 0) {
                    k -= 1;
                    if (isDrive(parts[k])) {
                        drv = .{ parts[k][0], ':' };
                        break;
                    }
                } else if (native_win) {
                    const n = std.process.currentPath(global_io, &cbuf) catch 0;
                    if (n >= 2 and isDrive(cbuf[0..n])) drv = .{ cbuf[0], ':' };
                }
            }
            const prev = resolved.toOwnedSlice(allocator) catch @panic("out of memory");
            defer allocator.free(prev);
            resolved.appendSlice(allocator, &drv) catch @panic("out of memory");
            resolved.appendSlice(allocator, prev) catch @panic("out of memory");
        }
        const raw = normalizeSlice(resolved.items, win);
        const rlen = rootLen(raw, win);
        if (raw.len > rlen and isSep(raw[raw.len - 1], win)) {
            const trimmed = allocator.dupe(u8, raw[0 .. raw.len - 1]) catch @panic("out of memory");
            allocator.free(raw);
            return trimmed;
        }
        return raw;
    }

    fn resolve(args: []const V, comptime win: bool) V {
        defer Builtins.release(args);
        var parts = allocator.alloc([]const u8, args.len) catch @panic("out of memory");
        defer allocator.free(parts);
        for (args, 0..) |arg, i| {
            if (arg != .str) return throwArgType("The \"path\" argument must be of type string");
            parts[i] = arg.str.bytes;
        }
        return String.adopt(resolveSlice(parts, win));
    }

    const Parsed = struct { root: []const u8, dir: []const u8, base: []const u8, ext: []const u8, name: []const u8 };

    fn parseParts(p: []const u8, win: bool) Parsed {
        if (p.len == 0) return .{ .root = "", .dir = "", .base = "", .ext = "", .name = "" };
        const rlen = rootLen(p, win);
        const root = p[0..rlen];
        var end = p.len;
        while (end > rlen and isSep(p[end - 1], win)) end -= 1;
        if (end == rlen) return .{ .root = root, .dir = root, .base = "", .ext = "", .name = "" };
        var slash = end;
        while (slash > rlen and !isSep(p[slash - 1], win)) slash -= 1;
        const base = p[slash..end];
        var dir_end = slash;
        while (dir_end > rlen and isSep(p[dir_end - 1], win)) dir_end -= 1;
        const dir = p[0..dir_end];
        var dot: ?usize = null;
        if (!std.mem.eql(u8, base, ".") and !std.mem.eql(u8, base, "..")) {
            var k: usize = base.len;
            while (k > 0) {
                k -= 1;
                if (base[k] == '.') {
                    if (k > 0) dot = k;
                    break;
                }
            }
        }
        const ext = if (dot) |d| base[d..] else "";
        const name = if (dot) |d| base[0..d] else base;
        return .{ .root = root, .dir = dir, .base = base, .ext = ext, .name = name };
    }

    fn dirname(args: []const V, comptime win: bool) V {
        defer Builtins.release(args);
        const p = requireStr(args, 0) orelse return .undef;
        const info = parseParts(p, win);
        if (info.dir.len == 0) return str(".");
        return String.adopt(allocator.dupe(u8, info.dir) catch @panic("out of memory"));
    }

    fn basename(args: []const V, comptime win: bool) V {
        defer Builtins.release(args);
        const p = requireStr(args, 0) orelse return .undef;
        var base = parseParts(p, win).base;
        const suf_v = Builtins.arg(args, 1);
        if (suf_v != .undef) {
            if (suf_v != .str) return throwArgType("The \"suffix\" argument must be of type string");
            const suf = suf_v.str.bytes;
            if (suf.len > 0 and suf.len <= base.len and std.mem.endsWith(u8, base, suf)) {
                base = base[0 .. base.len - suf.len];
            }
        }
        return String.adopt(allocator.dupe(u8, base) catch @panic("out of memory"));
    }

    fn extname(args: []const V, comptime win: bool) V {
        defer Builtins.release(args);
        const p = requireStr(args, 0) orelse return .undef;
        return String.adopt(allocator.dupe(u8, parseParts(p, win).ext) catch @panic("out of memory"));
    }

    fn parse(args: []const V, comptime win: bool) V {
        defer Builtins.release(args);
        const p = requireStr(args, 0) orelse return .undef;
        const info = parseParts(p, win);
        return Collection.make(false, &.{
            str("root"), String.adopt(allocator.dupe(u8, info.root) catch @panic("out of memory")),
            str("dir"),  String.adopt(allocator.dupe(u8, info.dir) catch @panic("out of memory")),
            str("base"), String.adopt(allocator.dupe(u8, info.base) catch @panic("out of memory")),
            str("ext"),  String.adopt(allocator.dupe(u8, info.ext) catch @panic("out of memory")),
            str("name"), String.adopt(allocator.dupe(u8, info.name) catch @panic("out of memory")),
        });
    }

    fn fieldStr(obj: V, key: []const u8) []const u8 {
        const slot = obj.collection.lookup(key) orelse return "";
        return if (slot.* == .str) slot.str.bytes else "";
    }

    fn format(args: []const V, comptime win: bool) V {
        defer Builtins.release(args);
        const obj = Builtins.arg(args, 0);
        if (obj != .collection or obj.collection.kind != .object)
            return throwArgType("The \"pathObject\" argument must be of type object");
        const dir = fieldStr(obj, "dir");
        const root = fieldStr(obj, "root");
        const base = fieldStr(obj, "base");
        const name = fieldStr(obj, "name");
        const ext = fieldStr(obj, "ext");
        const prefix = if (dir.len > 0) dir else root;
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(allocator);
        out.appendSlice(allocator, prefix) catch @panic("out of memory");
        if (prefix.len > 0 and !std.mem.eql(u8, prefix, root) and !isSep(prefix[prefix.len - 1], win)) {
            out.append(allocator, sepChar(win)) catch @panic("out of memory");
        }
        if (base.len > 0) {
            out.appendSlice(allocator, base) catch @panic("out of memory");
        } else {
            out.appendSlice(allocator, name) catch @panic("out of memory");
            if (ext.len > 0 and ext[0] != '.') out.append(allocator, '.') catch @panic("out of memory");
            out.appendSlice(allocator, ext) catch @panic("out of memory");
        }
        return String.adopt(out.toOwnedSlice(allocator) catch @panic("out of memory"));
    }

    fn splitSegs(p: []const u8, win: bool) [][]const u8 {
        var list: std.ArrayList([]const u8) = .empty;
        var i: usize = 0;
        while (i < p.len) {
            while (i < p.len and isSep(p[i], win)) i += 1;
            const start = i;
            while (i < p.len and !isSep(p[i], win)) i += 1;
            if (i > start) list.append(allocator, p[start..i]) catch @panic("out of memory");
        }
        return list.toOwnedSlice(allocator) catch @panic("out of memory");
    }

    fn segEql(a: []const u8, b: []const u8, win: bool) bool {
        if (!win) return std.mem.eql(u8, a, b);
        return std.ascii.eqlIgnoreCase(a, b);
    }

    fn relative(args: []const V, comptime win: bool) V {
        defer Builtins.release(args);
        const from_raw = requireStr(args, 0) orelse return .undef;
        const to_raw = requireStr(args, 1) orelse return .undef;
        const from = resolveSlice(&.{from_raw}, win);
        defer allocator.free(from);
        const to = resolveSlice(&.{to_raw}, win);
        defer allocator.free(to);
        if (segEql(from, to, win)) return str("");
        const fr = rootLen(from, win);
        const tr = rootLen(to, win);
        if (!segEql(from[0..fr], to[0..tr], win))
            return String.adopt(allocator.dupe(u8, to) catch @panic("out of memory"));
        const fsegs = splitSegs(from[fr..], win);
        defer allocator.free(fsegs);
        const tsegs = splitSegs(to[tr..], win);
        defer allocator.free(tsegs);
        var common: usize = 0;
        while (common < fsegs.len and common < tsegs.len and segEql(fsegs[common], tsegs[common], win)) : (common += 1) {}
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(allocator);
        const sc = sepChar(win);
        for (common..fsegs.len) |_| {
            if (out.items.len > 0) out.append(allocator, sc) catch @panic("out of memory");
            out.appendSlice(allocator, "..") catch @panic("out of memory");
        }
        for (tsegs[common..]) |s| {
            if (out.items.len > 0) out.append(allocator, sc) catch @panic("out of memory");
            out.appendSlice(allocator, s) catch @panic("out of memory");
        }
        return String.adopt(out.toOwnedSlice(allocator) catch @panic("out of memory"));
    }

    fn toNamespacedPath(args: []const V, comptime win: bool) V {
        defer Builtins.release(args);
        const v = Builtins.arg(args, 0);
        if (v != .str) return v.read();
        const p = v.str.bytes;
        if (!win or p.len == 0) return v.read();
        const resolved = resolveSlice(&.{p}, true);
        if (resolved.len >= 4 and resolved[0] == '\\' and resolved[1] == '\\' and (resolved[2] == '?' or resolved[2] == '.') and resolved[3] == '\\')
            return String.adopt(resolved);
        defer allocator.free(resolved);
        if (resolved.len >= 3 and resolved[0] == '\\' and resolved[1] == '\\' and resolved[2] != '\\')
            return String.concat("\\\\?\\UNC\\", resolved[2..]);
        if (resolved.len >= 3 and isDrive(resolved) and resolved[2] == '\\')
            return String.concat("\\\\?\\", resolved);
        return String.adopt(allocator.dupe(u8, resolved) catch @panic("out of memory"));
    }

    fn normalizeSlashes(s: []const u8) []u8 {
        const out = allocator.dupe(u8, s) catch @panic("out of memory");
        for (out) |*c| if (c.* == '\\') {
            c.* = '/';
        };
        return out;
    }
    fn skipCharClass(g: []const u8, start: usize, win: bool) usize {
        var i = start + 1;
        if (i < g.len and (g[i] == '!' or g[i] == '^')) i += 1;
        if (i < g.len and g[i] == ']') i += 1;
        while (i < g.len) : (i += 1) {
            if (!win and g[i] == '\\' and i + 1 < g.len) {
                i += 1;
                continue;
            }
            if (g[i] == ']') return i + 1;
        }
        return start + 1;
    }
    fn readClassChar(pat: []const u8, pos: *usize, close: usize, win: bool) u8 {
        if (!win and pat[pos.*] == '\\' and pos.* + 1 < close) {
            const ch = pat[pos.* + 1];
            pos.* += 2;
            return ch;
        }
        const ch = pat[pos.*];
        pos.* += 1;
        return ch;
    }
    fn matchCharClass(c: u8, pat: []const u8, start: usize, win: bool) ?struct { matched: bool, next: usize } {
        const end = skipCharClass(pat, start, win);
        if (end == start + 1) return null;
        const close = end - 1;
        var j = start + 1;
        const neg = j < close and (pat[j] == '!' or pat[j] == '^');
        if (neg) j += 1;
        var hit = false;
        while (j < close) {
            const lo = readClassChar(pat, &j, close, win);
            if (j + 1 < close and pat[j] == '-') {
                j += 1;
                const hi = readClassChar(pat, &j, close, win);
                if (lo <= hi and c >= lo and c <= hi) hit = true;
            } else if (c == lo) hit = true;
        }
        return .{ .matched = hit != neg, .next = end };
    }
    fn matchSegAtom(c: u8, pat: []const u8, gi: usize, win: bool) ?usize {
        if (pat[gi] == '?') return gi + 1;
        if (pat[gi] == '[') {
            if (matchCharClass(c, pat, gi, win)) |cc| return if (cc.matched) cc.next else null;
            return if (c == '[') gi + 1 else null;
        }
        if (!win and pat[gi] == '\\' and gi + 1 < pat.len) return if (c == pat[gi + 1]) gi + 2 else null;
        return if (c == pat[gi]) gi + 1 else null;
    }
    fn globMatchOneSeg(s: []const u8, pat: []const u8, win: bool) bool {
        if (s.len == 0) return pat.len == 0;
        var si: usize = 0;
        var gi: usize = 0;
        var star_g: ?usize = null;
        var star_s: usize = 0;
        while (si < s.len) {
            if (gi < pat.len and pat[gi] == '*') {
                star_g = gi;
                star_s = si;
                gi += 1;
                continue;
            }
            if (gi < pat.len) if (matchSegAtom(s[si], pat, gi, win)) |ng| {
                gi = ng;
                si += 1;
                continue;
            };
            if (star_g) |sg| {
                star_s += 1;
                si = star_s;
                gi = sg + 1;
            } else return false;
        }
        while (gi < pat.len and pat[gi] == '*') gi += 1;
        return gi == pat.len;
    }
    fn splitSlashAll(s: []const u8) [][]const u8 {
        var list: std.ArrayList([]const u8) = .empty;
        var it = std.mem.splitScalar(u8, s, '/');
        while (it.next()) |seg| list.append(allocator, seg) catch @panic("out of memory");
        return list.toOwnedSlice(allocator) catch @panic("out of memory");
    }
    fn globMatchSegs(p: []const u8, g: []const u8, win: bool) bool {
        const p_segs = splitSlashAll(p);
        defer allocator.free(p_segs);
        const g_segs = splitSlashAll(g);
        defer allocator.free(g_segs);
        var pi: usize = 0;
        var gi: usize = 0;
        var star_g: ?usize = null;
        var star_p: usize = 0;
        while (pi < p_segs.len) {
            if (gi < g_segs.len and std.mem.eql(u8, g_segs[gi], "**")) {
                if (gi + 1 == g_segs.len) return true;
                star_g = gi;
                star_p = pi;
                gi += 1;
            } else if (gi < g_segs.len and globMatchOneSeg(p_segs[pi], g_segs[gi], win)) {
                pi += 1;
                gi += 1;
            } else if (star_g) |sg| {
                star_p += 1;
                pi = star_p;
                gi = sg + 1;
            } else return false;
        }
        return gi == g_segs.len;
    }
    fn skipGlobSpecial(g: []const u8, i: usize, limit: usize, win: bool) ?usize {
        if (!win and g[i] == '\\' and i + 1 < limit) return i + 2;
        if (g[i] == '[') return @min(skipCharClass(g, i, win), limit);
        return null;
    }
    fn expandBraceGroup(p: []const u8, g: []const u8, open: usize, close: usize, win: bool, depth: usize) bool {
        const prefix = g[0..open];
        const suffix = g[close + 1 ..];
        var seg_start = open + 1;
        var k = open + 1;
        var lvl: usize = 0;
        while (k <= close) {
            if (k < close) if (skipGlobSpecial(g, k, close, win)) |nk| {
                k = nk;
                continue;
            };
            if (k < close and g[k] == '{') lvl += 1 else if (k < close and g[k] == '}' and lvl > 0) lvl -= 1 else if (k == close or (g[k] == ',' and lvl == 0)) {
                const cand = std.mem.concat(allocator, u8, &.{ prefix, g[seg_start..k], suffix }) catch @panic("out of memory");
                const ok = globMatchBraces(p, cand, win, depth + 1);
                allocator.free(cand);
                if (ok) return true;
                seg_start = k + 1;
            }
            k += 1;
        }
        return false;
    }
    fn globMatchBraces(p: []const u8, g: []const u8, win: bool, depth: usize) bool {
        if (depth >= 16) return globMatchSegs(p, g, win);
        var i: usize = 0;
        while (i < g.len) {
            if (skipGlobSpecial(g, i, g.len, win)) |ni| {
                i = ni;
                continue;
            }
            if (g[i] == '{') {
                var j = i + 1;
                var lvl: usize = 1;
                var has_comma = false;
                while (j < g.len and lvl > 0) {
                    if (skipGlobSpecial(g, j, g.len, win)) |nj| {
                        j = nj;
                        continue;
                    }
                    if (g[j] == '{') lvl += 1 else if (g[j] == '}') {
                        lvl -= 1;
                        if (lvl == 0) break;
                    } else if (g[j] == ',' and lvl == 1) has_comma = true;
                    j += 1;
                }
                if (lvl == 0 and has_comma) return expandBraceGroup(p, g, i, j, win, depth);
            }
            i += 1;
        }
        return globMatchSegs(p, g, win);
    }
    fn matchesGlob(args: []const V, comptime win: bool) V {
        defer Builtins.release(args);
        const raw_p = requireStr(args, 0) orelse return .undef;
        const pat_v = Builtins.arg(args, 1);
        if (pat_v != .str) return throwArgType("The \"pattern\" argument must be of type string");
        const raw_g = pat_v.str.bytes;
        if (win) {
            const norm_p = normalizeSlashes(raw_p);
            defer allocator.free(norm_p);
            const norm_g = normalizeSlashes(raw_g);
            defer allocator.free(norm_g);
            return boolean(globMatchBraces(norm_p, norm_g, true, 0));
        }
        return boolean(globMatchBraces(raw_p, raw_g, false, 0));
    }
};
