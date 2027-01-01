// Extended node:path parse/format/relative/toNamespacedPath/matchesGlob helpers.
// @jex-rt:begin
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const Builtins = _zls.Builtins;
const Collection = _zls.Collection;
const NodePath = _zls.NodePath;
const String = _zls.String;
const V = _zls.V;
const boolean = _zls.boolean;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
// @jex-zls:end
pub const NodePathOps = struct {
    const isSep = NodePath.isSep;
    const isDrive = NodePath.isDrive;
    const sepChar = NodePath.sepChar;
    const rootLen = NodePath.rootLen;
    const isAbsSlice = NodePath.isAbsSlice;
    const throwArgType = NodePath.throwArgType;
    const requireStr = NodePath.requireStr;
    const finishStr = NodePath.finishStr;
    const resolveSlice = NodePath.resolveSlice;
    const Parsed = struct {
        root: []const u8,
        dir: []const u8,
        base: []const u8,
        ext: []const u8,
        name: []const u8,
    };

    fn parseParts(p: []const u8, win: bool) Parsed {
        if (p.len == 0) return .{ .root = "", .dir = "", .base = "", .ext = "", .name = "" };
        const rlen = rootLen(p, win);
        const root = p[0..rlen];
        var end = p.len;
        while (end > rlen and isSep(p[end - 1], win)) end -= 1;
        if (end == rlen) {
            return .{ .root = root, .dir = root, .base = "", .ext = "", .name = "" };
        }
        var slash = end;
        while (slash > rlen and !isSep(p[slash - 1], win)) slash -= 1;
        const base = p[slash..end];
        var dir_end = slash;
        while (dir_end > rlen and isSep(p[dir_end - 1], win)) dir_end -= 1;
        const dir = p[0..dir_end];
        const raw_dot = std.mem.lastIndexOfScalar(u8, base, '.');
        const dot = b49: {
            if (raw_dot != null and raw_dot.? > 0 and !std.mem.eql(u8, base, "..")) break :b49 raw_dot;
            break :b49 null;
        };

        return .{
            .root = root,
            .dir = dir,
            .base = base,
            .ext = if (dot) |d| base[d..] else "",
            .name = if (dot) |d| base[0..d] else base,
        };
    }

    fn dirname(args: []const V, comptime win: bool) V {
        defer Builtins.release(args);
        const dir = parseParts(requireStr(args, 0) orelse return .undef, win).dir;

        if (dir.len == 0) {
            return str(".");
        }
        return finishStr(dir);
    }

    fn basename(args: []const V, comptime win: bool) V {
        defer Builtins.release(args);
        var base = parseParts(requireStr(args, 0) orelse return .undef, win).base;
        const suf_v = Builtins.arg(args, 1);
        if (!suf_v.isUndef()) {
            if (!suf_v.isStr()) {
                return throwArgType("The \"suffix\" argument must be of type string");
            }
            const suf = suf_v.asStr().bytes;
            if (suf.len > 0 and suf.len <= base.len and std.mem.endsWith(u8, base, suf)) {
                base = base[0 .. base.len - suf.len];
            }
        }

        return finishStr(base);
    }

    fn extname(args: []const V, comptime win: bool) V {
        defer Builtins.release(args);

        return finishStr(parseParts(requireStr(args, 0) orelse return .undef, win).ext);
    }

    fn parse(args: []const V, comptime win: bool) V {
        defer Builtins.release(args);
        const info = parseParts(requireStr(args, 0) orelse return .undef, win);
        return Collection.make(false, &.{
            str("root"),
            finishStr(info.root),
            str("dir"),
            finishStr(info.dir),
            str("base"),
            finishStr(info.base),
            str("ext"),
            finishStr(info.ext),
            str("name"),
            finishStr(info.name),
        });
    }

    fn fieldStr(obj: V, key: []const u8) []const u8 {
        const slot = obj.asCol().lookup(key) orelse return "";
        if (slot.isStr()) {
            return slot.asStr().bytes;
        }
        return "";
    }

    fn format(args: []const V, comptime win: bool) V {
        defer Builtins.release(args);
        const obj = Builtins.arg(args, 0);
        if (!obj.isCol() or obj.asCol().kind != .object) {
            return throwArgType("The \"pathObject\" argument must be of type object");
        }
        const dir = fieldStr(obj, "dir");
        const root = fieldStr(obj, "root");
        const base = fieldStr(obj, "base");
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
            const ext = fieldStr(obj, "ext");
            out.appendSlice(allocator, fieldStr(obj, "name")) catch @panic("out of memory");
            if (ext.len > 0 and ext[0] != '.') {
                out.append(allocator, '.') catch @panic("out of memory");
            }
            out.appendSlice(allocator, ext) catch @panic("out of memory");
        }
        return finishStr(out.items);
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
        if (!win) {
            return std.mem.eql(u8, a, b);
        }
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
        if (!segEql(from[0..fr], to[0..tr], win)) return finishStr(to);
        const fsegs = splitSegs(from[fr..], win);
        defer allocator.free(fsegs);
        const tsegs = splitSegs(to[tr..], win);
        defer allocator.free(tsegs);
        var common: usize = 0;
        while (common < fsegs.len and common < tsegs.len and segEql(
            fsegs[common],
            tsegs[common],
            win,
        )) : (common += 1) {}
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(allocator);
        const sc = sepChar(win);
        for (common..fsegs.len) |_| {
            if (out.items.len > 0) out.append(allocator, sc) catch @panic("out of memory");
            out.appendSlice(allocator, "..") catch @panic("out of memory");
        }
        for (tsegs[common..]) |sg| {
            if (out.items.len > 0) out.append(allocator, sc) catch @panic("out of memory");
            out.appendSlice(allocator, sg) catch @panic("out of memory");
        }
        return finishStr(out.items);
    }

    fn toNamespacedPath(args: []const V, comptime win: bool) V {
        defer Builtins.release(args);
        const v = Builtins.arg(args, 0);
        if (!v.isStr()) return v.read();
        const p = v.asStr().bytes;
        if (!win or p.len == 0) return v.read();
        const resolved = resolveSlice(&.{p}, true);
        if (resolved.len >= 4 and
            resolved[0] == '\\' and
            resolved[1] == '\\' and
            (resolved[2] == '?' or resolved[2] == '.') and
            resolved[3] == '\\')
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

    fn matchCharClass(c: u8, pat: []const u8, start: usize, win: bool) ?struct {
        matched: bool,
        next: usize,
    } {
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
            if (matchCharClass(c, pat, gi, win)) |cc| {
                if (cc.matched) return cc.next;
                return null;
            }
            if (c == '[') {
                return gi + 1;
            }
            return null;
        }
        if (!win and pat[gi] == '\\' and gi + 1 < pat.len) {
            if (c == pat[gi + 1]) return gi + 2;
            return null;
        }
        if (c == pat[gi]) {
            return gi + 1;
        }
        return null;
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
            if (gi < pat.len) {
                if (matchSegAtom(s[si], pat, gi, win)) |ng| {
                    gi = ng;
                    si += 1;
                    continue;
                }
            }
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

    fn expandBraceGroup(
        p: []const u8,
        g: []const u8,
        open: usize,
        close: usize,
        win: bool,
        depth: usize,
    ) bool {
        const prefix = g[0..open];
        const suffix = g[close + 1 ..];
        var seg_start = open + 1;
        var k = open + 1;
        var lvl: usize = 0;
        while (k <= close) {
            if (k < close) {
                if (skipGlobSpecial(g, k, close, win)) |nk| {
                    k = nk;
                    continue;
                }
            }
            if (k < close and g[k] == '{') {
                lvl += 1;
            } else if (k < close and g[k] == '}' and lvl > 0) {
                lvl -= 1;
            } else if (k == close or (g[k] == ',' and lvl == 0)) {
                const cand = std.mem.concat(allocator, u8, &.{ prefix, g[seg_start..k], suffix }) catch
                    @panic("out of memory");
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
                    if (g[j] == '{') {
                        lvl += 1;
                    } else if (g[j] == '}') {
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
        if (!pat_v.isStr()) {
            return throwArgType("The \"pattern\" argument must be of type string");
        }
        if (!win) return boolean(globMatchBraces(raw_p, pat_v.asStr().bytes, false, 0));
        const np = normalizeSlashes(raw_p);
        defer allocator.free(np);
        const ng = normalizeSlashes(pat_v.asStr().bytes);
        defer allocator.free(ng);
        return boolean(globMatchBraces(np, ng, true, 0));
    }
};
// @jex-rt:end
