// Native node:path module with full POSIX and Win32 semantics.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const Builtins = _zls.Builtins;
const Collection = _zls.Collection;
const String = _zls.String;
const V = _zls.V;
const ascii_chars = _zls.ascii_chars;
const boolean = _zls.boolean;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var global_io: std.Io = undefined;
var pending: ?V = null;
// @jex-zls:end
pub const NodePath = struct {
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
        if (!win) return @intFromBool(p[0] == '/');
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
        return @intFromBool(isSep(p[0], true));
    }
    fn isAbsSlice(p: []const u8, win: bool) bool {
        return p.len > 0 and (if (!win) p[0] == '/' else isSep(p[0], true) or (isDrive(p) and p.len >= 3 and isSep(p[2], true)));
    }
    fn throwArgType(msg: []const u8) V {
        const v = Collection.make(false, &.{ str("name"), str("TypeError"), str("message"), str(msg), str("code"), str("ERR_INVALID_ARG_TYPE") });
        v.asCol().is_error = true;
        pending = v;
        return .undef;
    }
    fn requireStr(args: []const V, i: usize) ?[]const u8 {
        const v = Builtins.arg(args, i);
        if (!v.isStr()) {
            _ = throwArgType("The \"path\" argument must be of type string");
            return null;
        }
        return v.asStr().bytes;
    }
    const sbo_cap: usize = 512;
    fn finishStr(s: []const u8) V {
        if (s.len == 0) return str("");
        if (s.len == 1 and s[0] < 128) return str(ascii_chars[s[0]..][0..1]);
        if (comptime use_arc) {
            const mem = String.allocInline(s.len);
            @memcpy(mem.dst, s);
            const flag: usize = if (Builtins.isAscii(s)) 1 else 2;
            @as(*String.Header, @ptrFromInt(mem.owner & ~@as(usize, 1))).alloc_len = s.len | (flag << String.len_shift);
            return V.makeStr(.{ .bytes = mem.dst, .owner = mem.owner });
        }
        return String.adopt(allocator.dupe(u8, s) catch @panic("out of memory"));
    }
    fn normalizeCore(p: []const u8, win: bool, out: []u8, seg_stack: []usize) ?usize {
        if (p.len == 0) return if (out.len == 0) null else blk: {
            out[0] = '.';
            break :blk 1;
        };
        const rlen = rootLen(p, win);
        if (rlen > out.len) return null;
        const abs = isAbsSlice(p, win);
        const trailing = isSep(p[p.len - 1], win);
        const sc = sepChar(win);
        for (p[0..rlen], 0..) |c, idx| out[idx] = if (win and c == '/') '\\' else c;
        var pos: usize = rlen;
        var top: usize = 0;
        var i: usize = rlen;
        while (i < p.len) {
            while (i < p.len and isSep(p[i], win)) i += 1;
            const st_i = i;
            while (i < p.len and !isSep(p[i], win)) i += 1;
            const seg = p[st_i..i];
            if (seg.len == 0 or (seg.len == 1 and seg[0] == '.')) continue;
            if (seg.len == 2 and seg[0] == '.' and seg[1] == '.') {
                if (top > 0) {
                    const s0 = seg_stack[top - 1];
                    if (!(pos - s0 == 2 and out[s0] == '.' and out[s0 + 1] == '.')) {
                        top -= 1;
                        pos = if (top == 0) rlen else s0 - 1;
                        continue;
                    }
                }
                if (abs) continue;
            }
            if (top >= seg_stack.len or pos + @intFromBool(top > 0) + seg.len > out.len) return null;
            if (top > 0) {
                out[pos] = sc;
                pos += 1;
            }
            seg_stack[top] = pos;
            top += 1;
            @memcpy(out[pos..][0..seg.len], seg);
            pos += seg.len;
        }
        if (pos == 0) {
            if (out.len == 0) return null;
            out[0] = '.';
            pos = 1;
        }
        const tail: ?u8 = if (win and rlen == 2 and pos == 2 and !trailing) '.' else if (trailing and !isSep(out[pos - 1], win) and !(rlen == 2 and pos == 2)) sc else null;
        if (tail) |tc| {
            if (pos >= out.len) return null;
            out[pos] = tc;
            pos += 1;
        }
        return pos;
    }
    fn normalizeIntoBuf(p: []const u8, win: bool, out: []u8) ?usize {
        var segs: [64]usize = undefined;
        return normalizeCore(p, win, out, &segs);
    }
    fn normalizeSlice(p: []const u8, win: bool) []u8 {
        var max_segs: usize = 1;
        for (p) |c| {
            max_segs += @intFromBool(isSep(c, win));
        }
        const segs = allocator.alloc(usize, max_segs) catch @panic("out of memory");
        defer allocator.free(segs);
        const buf = allocator.alloc(u8, p.len + 2) catch @panic("out of memory");
        const n = normalizeCore(p, win, buf, segs).?;
        if (n == buf.len) return buf;
        defer allocator.free(buf);
        return allocator.dupe(u8, buf[0..n]) catch @panic("out of memory");
    }
    fn isAbsolute(args: []const V, comptime win: bool) V {
        defer Builtins.release(args);
        const p = requireStr(args, 0) orelse return .undef;
        return boolean(isAbsSlice(p, win));
    }
    fn normalize(args: []const V, comptime win: bool) V {
        defer Builtins.release(args);
        const p = requireStr(args, 0) orelse return .undef;
        var buf: [sbo_cap]u8 = undefined;
        if (normalizeIntoBuf(p, win, &buf)) |n| return finishStr(buf[0..n]);
        return String.adopt(normalizeSlice(p, win));
    }
    fn join(args: []const V, comptime win: bool) V {
        defer Builtins.release(args);
        if (args.len == 0) return str(".");
        const sc = sepChar(win);
        var raw: [sbo_cap]u8 = undefined;
        var norm: [sbo_cap]u8 = undefined;
        var rpos: usize = 0;
        var fits = true;
        for (args) |arg| {
            if (!arg.isStr()) return throwArgType("The \"path\" argument must be of type string");
            const b_s = arg.asStr().bytes;
            if (b_s.len == 0) continue;
            if (fits and rpos + @intFromBool(rpos > 0) + b_s.len <= sbo_cap) {
                if (rpos > 0) {
                    raw[rpos] = sc;
                    rpos += 1;
                }
                @memcpy(raw[rpos..][0..b_s.len], b_s);
                rpos += b_s.len;
            } else fits = false;
        }
        if (fits) return if (rpos == 0) str(".") else if (normalizeIntoBuf(raw[0..rpos], win, &norm)) |n| finishStr(norm[0..n]) else String.adopt(normalizeSlice(raw[0..rpos], win));
        var jn: std.ArrayList(u8) = .empty;
        defer jn.deinit(allocator);
        for (args) |arg| if (arg.asStr().bytes.len > 0) {
            if (jn.items.len > 0) jn.append(allocator, sc) catch @panic("out of memory");
            jn.appendSlice(allocator, arg.asStr().bytes) catch @panic("out of memory");
        };
        return if (jn.items.len == 0) str(".") else String.adopt(normalizeSlice(jn.items, win));
    }
    fn pickWinDrive(parts: []const []const u8, drive: [2]u8, cbuf: *[std.Io.Dir.max_path_bytes]u8) [2]u8 {
        if (drive[0] != 0) return drive;
        var k: usize = parts.len;
        while (k > 0) {
            k -= 1;
            if (isDrive(parts[k])) return .{ parts[k][0], ':' };
        }
        if (native_win) {
            const n = std.process.currentPath(global_io, cbuf) catch 0;
            if (n >= 2 and isDrive(cbuf[0..n])) return .{ cbuf[0], ':' };
        }
        return .{ 'C', ':' };
    }
    fn collectResolveParts(parts: []const []const u8, win: bool, keep: [][]const u8) ?struct { count: usize, abs: bool, drive: [2]u8 } {
        var kcount: usize = 0;
        var abs = false;
        var drive: [2]u8 = .{ 0, 0 };
        var i: usize = parts.len;
        while (i > 0 and !abs) {
            i -= 1;
            const pt = parts[i];
            if (pt.len == 0) continue;
            if (win and isDrive(pt)) {
                if (drive[0] == 0) drive = .{ pt[0], ':' } else if (std.ascii.toLower(drive[0]) != std.ascii.toLower(pt[0])) continue;
            }
            if (kcount >= keep.len) return null;
            keep[kcount] = pt;
            kcount += 1;
            abs = isAbsSlice(pt, win);
        }
        return .{ .count = kcount, .abs = abs, .drive = drive };
    }
    fn resolveAssemble(parts: []const []const u8, win: bool, keep: []const []const u8, abs: bool, drive: [2]u8, raw: []u8) ?usize {
        const sc = sepChar(win);
        var rpos: usize = 0;
        var cbuf: [std.Io.Dir.max_path_bytes]u8 = undefined;
        if (!abs) {
            const cwd_bytes: []const u8 = if (win == native_win) cbuf[0..(std.process.currentPath(global_io, &cbuf) catch 0)] else if (win) "C:\\" else "/";
            if (cwd_bytes.len > raw.len) return null;
            @memcpy(raw[0..cwd_bytes.len], cwd_bytes);
            rpos = cwd_bytes.len;
        } else if (win and keep.len > 0 and isSep(keep[keep.len - 1][0], true) and !(keep[keep.len - 1].len >= 2 and isSep(keep[keep.len - 1][1], true))) {
            const drv = pickWinDrive(parts, drive, &cbuf);
            if (raw.len < 2) return null;
            raw[0] = drv[0];
            raw[1] = drv[1];
            rpos = 2;
        }
        var j: usize = keep.len;
        while (j > 0) {
            j -= 1;
            const add_sep = rpos > 0 and !(win and rpos == 2 and isDrive(raw[0..2]) and j == keep.len - 1);
            if (rpos + @intFromBool(add_sep) + keep[j].len > raw.len) return null;
            if (add_sep) {
                raw[rpos] = sc;
                rpos += 1;
            }
            @memcpy(raw[rpos..][0..keep[j].len], keep[j]);
            rpos += keep[j].len;
        }
        return rpos;
    }
    fn resolveSlice(parts: []const []const u8, win: bool) []u8 {
        const keep_buf = allocator.alloc([]const u8, parts.len) catch @panic("out of memory");
        defer allocator.free(keep_buf);
        const info = collectResolveParts(parts, win, keep_buf).?;
        const keep = keep_buf[0..info.count];
        var cap: usize = std.Io.Dir.max_path_bytes + 4;
        for (keep) |k| cap += k.len + 1;
        const raw_buf = allocator.alloc(u8, cap) catch @panic("out of memory");
        defer allocator.free(raw_buf);
        const out = normalizeSlice(raw_buf[0..resolveAssemble(parts, win, keep, info.abs, info.drive, raw_buf).?], win);
        const rlen = rootLen(out, win);
        if (out.len <= rlen or !isSep(out[out.len - 1], win)) return out;
        defer allocator.free(out);
        return allocator.dupe(u8, out[0 .. out.len - 1]) catch @panic("out of memory");
    }
    fn resolve(args: []const V, comptime win: bool) V {
        defer Builtins.release(args);
        var sp: [32][]const u8 = undefined;
        const hp: ?[][]const u8 = if (args.len > sp.len) allocator.alloc([]const u8, args.len) catch @panic("out of memory") else null;
        defer if (hp) |x| allocator.free(x);
        const parts = hp orelse sp[0..args.len];
        for (args, 0..) |arg, i| {
            if (!arg.isStr()) return throwArgType("The \"path\" argument must be of type string");
            parts[i] = arg.asStr().bytes;
        }
        var keep_buf: [32][]const u8 = undefined;
        var raw: [sbo_cap]u8 = undefined;
        var norm: [sbo_cap]u8 = undefined;
        if (collectResolveParts(parts, win, &keep_buf)) |info| if (resolveAssemble(parts, win, keep_buf[0..info.count], info.abs, info.drive, &raw)) |rn| if (normalizeIntoBuf(raw[0..rn], win, &norm)) |n| {
            const rlen = rootLen(norm[0..n], win);
            return finishStr(norm[0..(if (n > rlen and isSep(norm[n - 1], win)) n - 1 else n)]);
        };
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
        const raw_dot = std.mem.lastIndexOfScalar(u8, base, '.');
        const dot = if (raw_dot != null and raw_dot.? > 0 and !std.mem.eql(u8, base, "..")) raw_dot else null;
        return .{ .root = root, .dir = dir, .base = base, .ext = if (dot) |d| base[d..] else "", .name = if (dot) |d| base[0..d] else base };
    }
    fn dirname(args: []const V, comptime win: bool) V {
        defer Builtins.release(args);
        const dir = parseParts(requireStr(args, 0) orelse return .undef, win).dir;
        return if (dir.len == 0) str(".") else finishStr(dir);
    }
    fn basename(args: []const V, comptime win: bool) V {
        defer Builtins.release(args);
        var base = parseParts(requireStr(args, 0) orelse return .undef, win).base;
        const suf_v = Builtins.arg(args, 1);
        if (!suf_v.isUndef()) {
            if (!suf_v.isStr()) return throwArgType("The \"suffix\" argument must be of type string");
            const suf = suf_v.asStr().bytes;
            if (suf.len > 0 and suf.len <= base.len and std.mem.endsWith(u8, base, suf)) base = base[0 .. base.len - suf.len];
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
        return Collection.make(false, &.{ str("root"), finishStr(info.root), str("dir"), finishStr(info.dir), str("base"), finishStr(info.base), str("ext"), finishStr(info.ext), str("name"), finishStr(info.name) });
    }
    fn fieldStr(obj: V, key: []const u8) []const u8 {
        const slot = obj.asCol().lookup(key) orelse return "";
        return if (slot.isStr()) slot.asStr().bytes else "";
    }
    fn format(args: []const V, comptime win: bool) V {
        defer Builtins.release(args);
        const obj = Builtins.arg(args, 0);
        if (!obj.isCol() or obj.asCol().kind != .object) return throwArgType("The \"pathObject\" argument must be of type object");
        const dir = fieldStr(obj, "dir");
        const root = fieldStr(obj, "root");
        const base = fieldStr(obj, "base");
        const prefix = if (dir.len > 0) dir else root;
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(allocator);
        out.appendSlice(allocator, prefix) catch @panic("out of memory");
        if (prefix.len > 0 and !std.mem.eql(u8, prefix, root) and !isSep(prefix[prefix.len - 1], win)) out.append(allocator, sepChar(win)) catch @panic("out of memory");
        if (base.len > 0) {
            out.appendSlice(allocator, base) catch @panic("out of memory");
        } else {
            const ext = fieldStr(obj, "ext");
            out.appendSlice(allocator, fieldStr(obj, "name")) catch @panic("out of memory");
            if (ext.len > 0 and ext[0] != '.') out.append(allocator, '.') catch @panic("out of memory");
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
        return if (!win) std.mem.eql(u8, a, b) else std.ascii.eqlIgnoreCase(a, b);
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
        while (common < fsegs.len and common < tsegs.len and segEql(fsegs[common], tsegs[common], win)) : (common += 1) {}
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
        if (!pat_v.isStr()) return throwArgType("The \"pattern\" argument must be of type string");
        if (!win) return boolean(globMatchBraces(raw_p, pat_v.asStr().bytes, false, 0));
        const np = normalizeSlashes(raw_p);
        defer allocator.free(np);
        const ng = normalizeSlashes(pat_v.asStr().bytes);
        defer allocator.free(ng);
        return boolean(globMatchBraces(np, ng, true, 0));
    }
};
